// SPDX-License-Identifier: AGPL-3.0-or-later
//! Desktop Concat services that its public API has not yet exposed.
//! Jobs produce cached files and reports. Applying those results to the
//! document remains an explicit, undoable edit by the caller.

use std::collections::{BTreeMap, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::JoinHandle;

use concat_api::{
    Api, ApiError, AppDirs, ErrorCode, JobState, JobStatus, Reply, Request, Response,
};
use concat_core::Halt;
use concat_doc::model::{BrushTool, Content, CutoutMode, MediaKind, Model, Stroke, Subject, VoiceKind};
use concat_host::cutout::{AnalyseRequest, Cutouts, Progress};
use concat_host::enhance::{EnhanceRequest, Enhancers, PreviewRequest};
use concat_host::stabilize::{StabilizeRequest, Stabilizers};
use concat_host::{Brushes, RegionRequest};
use concat_speech::tts::{Reference, SpeakRequest, Speech};
use concat_vision::models::ModelId;
use schemars::{JsonSchema, generate::SchemaSettings};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

type Events = Arc<Mutex<VecDeque<Value>>>;
type Result<T> = std::result::Result<T, ApiError>;
#[derive(Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase")]
enum CutoutQuality { Standard, Refined }
const METHODS: [&str; 11] = [
    "audio.isolate",
    "audio.separate",
    "audio.beats",
    "speech.clone",
    "video.enhance",
    "video.enhancePreview",
    "models.vision",
    "media.erase",
    "media.cutout",
    "media.quality",
    "project.prepare",
];

#[derive(Deserialize, JsonSchema)]
#[serde(tag = "method", rename_all_fields = "camelCase", deny_unknown_fields)]
enum ExtensionRequest {
    /// Internal native selection bridge for a normalized still image.
    #[serde(rename = "media.selectRegion")]
    #[schemars(skip)]
    SelectRegion { path: String, file: String, x: f64, y: f64, #[serde(default)] points: Option<Vec<[f64; 2]>> },
    /// Prepare the active timeline's cutout, smart brush, stabilization
    /// and voice caches before a preview or export. Uses a document
    /// snapshot and leaves the edit history intact. Required visual
    /// models download on first use. Returns a cancellable job.
    #[serde(rename = "project.prepare")]
    Prepare { path: String },
    /// Inspect a rendered file at evenly spaced times. Dark frames and
    /// expectation mismatches are warnings, not proof of a bad edit.
    #[serde(rename = "media.quality")]
    Quality {
        path: String,
        file: String,
        expected_width: Option<u32>,
        expected_height: Option<u32>,
        expect_audio: Option<bool>,
        samples: Option<u32>,
    },
    /// Isolate speech with the bundled DeepFilterNet 3 model. Returns a job
    /// whose result names voice.wav and rest.wav, ready for setClipVoice.
    #[serde(rename = "audio.isolate")]
    Isolate {
        path: String,
        file: String,
        stream: Option<u32>,
    },
    /// Separate singing and accompaniment with Spleeter. Downloads the two
    /// verified models on first use. The source file is kept intact.
    #[serde(rename = "audio.separate")]
    Separate {
        path: String,
        file: String,
        stream: Option<u32>,
    },
    /// Detect beats, downbeats and tempo with bundled Beat This! small0.
    /// Result times are seconds in the source file.
    #[serde(rename = "audio.beats")]
    Beats {
        path: String,
        file: String,
        stream: Option<u32>,
    },
    /// Generate narration in a reference recording's voice. First install
    /// a Chatterbox model using models.download, kind speech.
    #[serde(rename = "speech.clone")]
    CloneVoice {
        path: String,
        file: String,
        text: String,
        model: String,
        /// Seconds into the reference recording. Defaults to zero.
        start: Option<f64>,
        speed: Option<f32>,
    },
    /// Restore and upscale an image or video with Real-ESRGAN. The job
    /// returns the enhanced file for media.import or clips.replace.
    #[serde(rename = "video.enhance")]
    Enhance {
        path: String,
        file: String,
        still: Option<bool>,
        /// Enlargement factor, 1 through 4. Defaults to 2.
        scale: Option<f32>,
        /// Restoration blend, 0 through 1. Defaults to 0.75.
        strength: Option<f32>,
        /// Source start and duration must be supplied together.
        start: Option<f64>,
        duration: Option<f64>,
    },
    /// Enhance the centre of one frame before processing the full clip.
    /// The result contains before/after PNG paths and timing estimates.
    #[serde(rename = "video.enhancePreview")]
    EnhancePreview {
        path: String,
        file: String,
        time: Option<f64>,
        scale: Option<f32>,
    },
    /// List the exact visual model files, sizes, licences and readiness.
    #[serde(rename = "models.vision")]
    VisionModels,
    /// Repair a selected area with LaMa for still images when installed, or
    /// MI-GAN otherwise. Supply a white erase-mask image or brush strokes.
    /// Videos use a fixed mask on each
    /// frame, without temporal tracking. Results report sourceStart and
    /// duration for an explicit, undoable replacement of the target clip.
    #[serde(rename = "media.erase")]
    Erase {
        path: String,
        file: String,
        mask: Option<String>,
        strokes: Option<Vec<crate::erase::EraseStroke>>,
        clip_id: Option<String>,
        still: Option<bool>,
        start: Option<f64>,
        duration: Option<f64>,
    },
    /// Apply a grayscale selection mask to a still image and return a transparent PNG.
    #[serde(rename = "media.cutout")]
    Cutout {
        path: String,
        file: String,
        mask: String,
        clip_id: Option<String>,
        still: bool,
        quality: Option<CutoutQuality>,
        strokes: Option<Vec<crate::cutout::CutoutStroke>>,
    },
}

#[derive(Clone, Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct ExtensionJobStatus {
    #[serde(flatten)]
    status: JobStatus,
    method: String,
    /// The final report remains queryable after the event queue is drained.
    #[serde(skip_serializing_if = "Option::is_none")]
    result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    terminal_event: Option<Value>,
}

struct Job {
    status: Mutex<ExtensionJobStatus>,
    cancel: AtomicBool,
    lane: &'static str,
}

#[derive(Clone)]
struct Reporter {
    job: Arc<Job>,
    events: Events,
}

impl Reporter {
    fn progress(&self, stage: &str, fraction: f32) {
        let mut status = self.job.status.lock().unwrap_or_else(|e| e.into_inner());
        status.status.stage = Some(stage.to_owned());
        status.status.fraction = f64::from(fraction).clamp(0.0, 1.0);
        let event = json!({"event":format!("{}.progress",status.method),
            "job":status.status.job,"path":status.status.path,
            "stage":stage,"fraction":status.status.fraction});
        drop(status);
        let mut events = self.events.lock().unwrap_or_else(|e| e.into_inner());
        events.retain(|old| old["event"] != event["event"] || old["job"] != event["job"]);
        events.push_back(event);
    }

    fn cancelled(&self) -> bool {
        self.job.cancel.load(Ordering::Relaxed)
    }

    fn check_cancel(&self) -> std::result::Result<(), Halt> {
        if self.cancelled() {
            Err(Halt::Cancelled)
        } else {
            Ok(())
        }
    }

    fn finish(&self, result: std::result::Result<Value, Halt>) {
        let mut status = self.job.status.lock().unwrap_or_else(|e| e.into_inner());
        if status.status.stage.as_deref() == Some("queued") {
            status.status.stage = None;
        }
        let event = match result {
            Ok(result) if !self.cancelled() => {
                status.status.state = JobState::Done;
                status.status.fraction = 1.0;
                if let Some(file) = result.get("file").and_then(Value::as_str) {
                    status.status.output = file.to_owned();
                }
                status.result = Some(result.clone());
                json!({"event":format!("{}.done",status.method),"job":status.status.job,
                    "path":status.status.path,"result":result})
            }
            result => {
                let error = match result {
                    Err(Halt::Failed(message)) if !self.cancelled() => ApiError::failed(message),
                    _ => ApiError::new(ErrorCode::Cancelled, "The operation was cancelled"),
                };
                status.status.state = if error.code == ErrorCode::Cancelled {
                    JobState::Cancelled
                } else {
                    JobState::Failed
                };
                status.status.error = Some(error.clone());
                json!({"event":format!("{}.failed",status.method),"job":status.status.job,
                    "path":status.status.path,"error":error})
            }
        };
        status.terminal_event = Some(event.clone());
        drop(status);
        self.events
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .push_back(event);
    }
}

#[derive(Default)]
struct Lane {
    active: Option<Arc<Job>>,
    waiting: VecDeque<Arc<Job>>,
}

#[derive(Default)]
struct JobQueue {
    lanes: Mutex<BTreeMap<&'static str, Lane>>,
    changed: Condvar,
}

impl JobQueue {
    fn enqueue(&self, job: &Arc<Job>) {
        let mut lanes = self.lanes.lock().unwrap_or_else(|e| e.into_inner());
        let lane = lanes.entry(job.lane).or_default();
        if lane.active.is_some() || !lane.waiting.is_empty() {
            let mut status = job.status.lock().unwrap_or_else(|e| e.into_inner());
            status.status.stage = Some("queued".into());
        }
        lane.waiting.push_back(Arc::clone(job));
    }

    fn start(&self, job: &Arc<Job>) -> bool {
        let mut lanes = self.lanes.lock().unwrap_or_else(|e| e.into_inner());
        while !job.cancel.load(Ordering::Relaxed) {
            let lane = lanes.get_mut(job.lane).expect("registered job lane");
            if lane.active.is_none()
                && lane.waiting.front().is_some_and(|head| Arc::ptr_eq(head, job))
            {
                lane.active = lane.waiting.pop_front();
                let mut status = job.status.lock().unwrap_or_else(|e| e.into_inner());
                status.status.stage = None;
                return true;
            }
            lanes = self.changed.wait(lanes).unwrap_or_else(|e| e.into_inner());
        }
        false
    }

    fn finish(&self, report: &Reporter, result: std::result::Result<Value, Halt>) {
        let mut lanes = self.lanes.lock().unwrap_or_else(|e| e.into_inner());
        let lane = lanes.get_mut(report.job.lane).expect("registered job lane");
        report.finish(result);
        if lane.active.as_ref().is_some_and(|active| Arc::ptr_eq(active, &report.job)) {
            lane.active = None;
        } else {
            lane.waiting.retain(|waiting| !Arc::ptr_eq(waiting, &report.job));
        }
        self.changed.notify_all();
    }
}

pub(crate) struct Extensions {
    root: PathBuf,
    dirs: AppDirs,
    events: Events,
    jobs: Mutex<BTreeMap<String, Arc<Job>>>,
    queue: Arc<JobQueue>,
    threads: Mutex<Vec<(PathBuf, JoinHandle<()>)>>,
    next: AtomicU64,
    enhancer: Arc<Enhancers>,
    speech: Arc<Speech>,
    preparation: Arc<PreparationServices>,
}

impl Extensions {
    pub(crate) fn new(root: PathBuf, dirs: AppDirs, events: Events) -> Self {
        Self {
            enhancer: Arc::new(Enhancers::new(&dirs.data)),
            speech: Arc::new(Speech::new()),
            preparation: Arc::new(PreparationServices {
                cutouts: Cutouts::new(&dirs.data),
                brushes: Brushes::new(&dirs.data),
                stabilizers: Stabilizers::new(),
            }),
            root,
            dirs,
            events,
            jobs: Mutex::new(BTreeMap::new()),
            queue: Arc::new(JobQueue::default()),
            threads: Mutex::new(Vec::new()),
            next: AtomicU64::new(1),
        }
    }

    pub(crate) fn dispatch(&self, api: &mut Api, value: &Value) -> Option<Value> {
        let method = value["method"].as_str()?;
        if let Some(name) = value["job"].as_str() {
            let job = self
                .jobs
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .get(name)
                .cloned();
            if let Some(job) = job {
                if method == "export.status" {
                    let status = job.status.lock().unwrap_or_else(|e| e.into_inner());
                    return Some(json!({"result":*status}));
                }
                if matches!(method, "export.cancel" | "speech.cancel") {
                    self.cancel(&job);
                    return Some(json!({"result":{}}));
                }
            }
        }
        if !METHODS.contains(&method) && method != "media.selectRegion" {
            return None;
        }
        let request =
            serde_json::from_value(value.clone()).map_err(|e| ApiError::invalid(e.to_string()));
        Some(
            match request.and_then(|request| self.run(api, method, request)) {
                Ok(result) => json!({"result":result}),
                Err(error) => json!({"error":error}),
            },
        )
    }

    fn project(&self, api: &mut Api, path: &str) -> Result<PathBuf> {
        if let Response::Error(error) = api.dispatch(Request::ProjectGet {
            path: path.to_owned(),
        }) {
            return Err(error);
        }
        let project = Path::new(path)
            .canonicalize()
            .map_err(|e| ApiError::failed(e.to_string()))?;
        if !project.starts_with(&self.root) {
            return Err(ApiError::invalid(
                "The project must be inside this app's storage",
            ));
        }
        Ok(project)
    }

    fn source(file: &str) -> Result<String> {
        let path = Path::new(file)
            .canonicalize()
            .map_err(|e| ApiError::invalid(format!("Cannot read source file: {e}")))?;
        if !path.is_file() {
            return Err(ApiError::invalid("The source must be a file"));
        }
        Ok(path.to_string_lossy().into_owned())
    }

    fn run(&self, api: &mut Api, method: &str, request: ExtensionRequest) -> Result<Value> {
        match request {
            ExtensionRequest::SelectRegion { path, file, x, y, points } => {
                let project = self.project(api, &path)?;
                let source = Self::source(&file)?;
                let x = valid_number(x, 0.0, 1.0, "x")?;
                let y = valid_number(y, 0.0, 1.0, "y")?;
                let points = match points {
                    Some(points) if points.is_empty() || points.len() > 16 => {
                        return Err(ApiError::invalid("points must contain between 1 and 16 coordinates"));
                    }
                    Some(points) => points.into_iter().map(|[x, y]| {
                        Ok([valid_number(x, 0.0, 1.0, "point x")?, valid_number(y, 0.0, 1.0, "point y")?])
                    }).collect::<Result<Vec<_>>>()?,
                    None => vec![[x, y]],
                };
                let media = concat_host::media::probe(&source).map_err(ApiError::invalid)?;
                if !matches!(media.kind, concat_host::media::FileKind::Image) {
                    return Err(ApiError::invalid("Region selection supports still images only"));
                }
                let video = media.video.ok_or_else(|| ApiError::invalid("Image dimensions are unavailable"))?;
                if video.width == 0 || video.height == 0 {
                    return Err(ApiError::invalid("Image dimensions are unavailable"));
                }
                let request = RegionRequest {
                    project: project.clone(), media_path: source,
                    media_size: (video.width, video.height), still: true,
                    subject: Subject::Auto, ranges: Vec::new(),
                    stroke: Stroke { tool: BrushTool::SmartBrush, size: 0.01,
                        points, at: Some(concat_doc::Tick::ZERO) },
                };
                let services = Arc::clone(&self.preparation);
                let folder = project.join("cache");
                self.spawn(method, &project, Path::new(""), move |report| {
                    let output = services.brushes.read_still(&request, &mut |progress| {
                        if report.cancelled() { services.brushes.cancel(); }
                        prepare_progress(&report, "selecting", 0, 1, progress);
                    })?;
                    report.check_cancel()?;
                    if output.is_blank() {
                        return Err(Halt::Failed("No region was found at that point".into()));
                    }
                    report.check_cancel()?;
                    std::fs::create_dir_all(&folder).map_err(|e| Halt::Failed(e.to_string()))?;
                    let name = report.job.status.lock().unwrap_or_else(|e| e.into_inner()).status.job.clone();
                    let file = folder.join(format!("{name}-selection.png"));
                    std::fs::write(&file, output.to_png()).map_err(|e| Halt::Failed(e.to_string()))?;
                    if report.cancelled() {
                        let _ = std::fs::remove_file(&file);
                        return Err(Halt::Cancelled);
                    }
                    Ok(json!({"file":file,"width":video.width,"height":video.height}))
                })
            }
            ExtensionRequest::Quality { path, file, expected_width, expected_height, expect_audio, samples } => {
                let project = self.project(api, &path)?;
                let source = Self::source(&file)?;
                let samples = samples.unwrap_or(12);
                if !(1..=60).contains(&samples) || expected_width == Some(0) || expected_height == Some(0) {
                    return Err(ApiError::invalid("Invalid quality inspection options"));
                }
                let request = crate::quality::QualityRequest { source, expected_width, expected_height, expect_audio, samples };
                self.spawn(method, &project, Path::new(""), move |report| {
                    request.run(&report.job.cancel, |fraction| report.progress("inspecting", fraction))
                })
            }
            ExtensionRequest::Prepare { path } => {
                let project = self.project(api, &path)?;
                let document = match api.dispatch(Request::ProjectGet { path }) {
                    Response::Result(Reply::View(view)) => view.document().map_err(ApiError::failed)?,
                    Response::Error(error) => return Err(error),
                    _ => return Err(ApiError::failed("The project snapshot could not be read")),
                };
                let requests = Preparation::new(&document, &project)?;
                let services = Arc::clone(&self.preparation);
                let data = self.dirs.data.clone();
                self.spawn(method, &project, Path::new(""), move |report| {
                    services.run(requests, &data, &report)
                })
            }
            ExtensionRequest::VisionModels => Ok(Value::Array(concat_vision::models::MODELS.iter().map(|spec| {
                json!({"id":format!("{:?}",spec.id),"file":spec.file,"sizeBytes":spec.bytes,
                    "license":spec.licence,"downloaded":concat_vision::models::installed(&self.dirs.data,spec.id)})
            }).collect())),
            ExtensionRequest::Cutout { path, file, mask, clip_id, still, quality, strokes } => {
                if !still {
                    return Err(ApiError::invalid("Cutout currently supports still images only"));
                }
                let project = self.project(api, &path)?;
                let source = Self::source(&file)?;
                if !matches!(concat_host::media::probe(&source).map_err(ApiError::invalid)?.kind,
                    concat_host::media::FileKind::Image) {
                    return Err(ApiError::invalid("Cutout currently supports still images only"));
                }
                let mask = Self::source(&mask)?;
                let strokes = strokes.unwrap_or_default();
                crate::cutout::validate_strokes(&strokes).map_err(ApiError::invalid)?;
                let refine = matches!(quality, Some(CutoutQuality::Refined));
                let data = self.dirs.data.clone();
                let target_project = project.clone();
                self.spawn(method, &project, Path::new(""), move |report| {
                    let refine_model = if refine {
                        Some(concat_host::cutout::fetch_model(&data, ModelId::MatteRefine, &report.job.cancel,
                            &mut |received,total| report.progress("downloading", received as f32 / total.max(1) as f32))?)
                    } else { None };
                    let request = crate::cutout::CutoutRequest {project:target_project, source, mask, clip_id, refine_model, strokes};
                    request.run(&report.job.cancel, |stage, fraction| report.progress(stage, fraction))
                })
            }
            ExtensionRequest::Erase { path,file,mask,strokes,clip_id,still,start,duration } => {
                let project = self.project(api,&path)?;
                let source = Self::source(&file)?;
                let start = valid_number(start.unwrap_or(0.0),0.0,f64::MAX,"start")?;
                let duration = duration.map(|value| valid_number(value,f64::MIN_POSITIVE,f64::MAX,"duration")).transpose()?;
                let strokes = strokes.unwrap_or_default();
                if mask.is_some() && !strokes.is_empty() {
                    return Err(ApiError::invalid("Supply a mask image or brush strokes"));
                }
                let mask = match mask {
                    Some(file) => Some(Self::source(&file)?),
                    None => {
                        crate::erase::validate_strokes(&strokes).map_err(ApiError::invalid)?;
                        None
                    }
                };
                let still = match still {
                    Some(value) => value,
                    None => matches!(concat_host::media::probe(&source).map_err(ApiError::invalid)?.kind,
                        concat_host::media::FileKind::Image),
                };
                let lama_model = self.dirs.data.join("lama_fp32.onnx");
                let lama = still && lama_model.is_file()
                    && concat_host::media::probe(&source).is_ok_and(|media| matches!(media.kind, concat_host::media::FileKind::Image));
                let model = if lama { lama_model } else { self.dirs.data.join("migan_pipeline_v2.onnx") };
                if !model.is_file() {
                    return Err(ApiError::invalid("Install an inpainting model in the app's Models folder first"));
                }
                let request = crate::erase::EraseRequest {model,lama,project:project.clone(),source,mask,strokes,still,start,duration,clip_id};
                self.spawn(method,&project,Path::new(""),move |report| {
                    request.run(&report.job.cancel,|stage,fraction| report.progress(stage,fraction))
                })
            }
            ExtensionRequest::Isolate { path, file, stream } | ExtensionRequest::Separate { path, file, stream } => {
                let project = self.project(api, &path)?;
                let source = Self::source(&file)?;
                let vocals = method == "audio.separate";
                let kind = if vocals { VoiceKind::Vocals } else { VoiceKind::Speech };
                let target = concat_export::voice_stems_dir(&project, &source, stream, &kind);
                let data = self.dirs.data.clone();
                self.spawn(method, &project, &target.join("voice.wav"), move |report| {
                    let request = VoiceRequest { target, source, stream, kind };
                    let stems = request.run(&data,&report,&mut |stage,fraction| report.progress(stage,fraction))?;
                    Ok(json!({"file":stems.voice,"voice":stems.voice,"rest":stems.rest,
                        "kind":if vocals { "vocals" } else { "speech" }}))
                })
            }
            ExtensionRequest::Beats { path, file, stream } => {
                let project = self.project(api, &path)?;
                let source = Self::source(&file)?;
                self.spawn(method, &project, Path::new(""), move |report| {
                    let beats = concat_speech::beats::analyse_file(Path::new(&source),stream.map(|n| n as usize),
                        &report.job.cancel,|f| report.progress("analysing",f))?;
                    Ok(json!({"beats":beats.beats.iter().map(|beat| json!({"time":beat.time,
                        "confidence":beat.confidence,"downbeat":beat.downbeat})).collect::<Vec<_>>(),
                        "tempo":beats.tempo,"seconds":beats.seconds,"source":source}))
                })
            }
            ExtensionRequest::CloneVoice { path, file, text, model, start, speed } => {
                let project = self.project(api, &path)?;
                let source = Self::source(&file)?;
                let start = valid_number(start.unwrap_or(0.0),0.0,f64::MAX,"start")?;
                let speed = valid_number(f64::from(speed.unwrap_or(1.0)),0.1,10.0,"speed")? as f32;
                if text.trim().is_empty() { return Err(ApiError::invalid("There is no text to read")); }
                let status = Speech::status(&self.dirs).map_err(ApiError::failed)?;
                if !status.models.iter().any(|item| item.id == model && item.downloaded && item.family == concat_speech::tts::Family::Chatterbox) {
                    return Err(ApiError::invalid("Install the requested Chatterbox speech model with models.download first"));
                }
                let request = SpeakRequest { model_id:model, voice:concat_speech::tts::CHATTERBOX_CLONE,
                    reference:Some(Reference {path:source,start}),text,speed,project:project.to_string_lossy().into_owned() };
                let speech = Arc::clone(&self.speech);
                let dirs = self.dirs.clone();
                self.spawn(method,&project,Path::new(""),move |report| {
                    let progress = report.clone();
                    let cancel_service = Arc::clone(&speech);
                    let result = speech.speak(&dirs,&request,move |stage| {
                        if progress.cancelled() { cancel_service.cancel(); }
                        let (stage,fraction) = match stage {
                            concat_speech::JobStage::Reading => ("reading",0.0),
                            concat_speech::JobStage::Loading => ("loading",0.0),
                            concat_speech::JobStage::Working {done,..} => ("generating",done),
                        };
                        progress.progress(stage,fraction);
                    })?;
                    Ok(json!({"file":result.path,"duration":result.duration}))
                })
            }
            ExtensionRequest::Enhance { path,file,still,scale,strength,start,duration } => {
                let project = self.project(api,&path)?;
                let source = Self::source(&file)?;
                let scale = valid_number(f64::from(scale.unwrap_or(2.0)),1.0,4.0,"scale")? as f32;
                let strength = valid_number(f64::from(strength.unwrap_or(0.75)),0.0,1.0,"strength")? as f32;
                let span = match (start,duration) {
                    (None,None) => None,
                    (Some(start),Some(duration)) => Some((valid_number(start,0.0,f64::MAX,"start")?,
                        valid_number(duration,f64::MIN_POSITIVE,f64::MAX,"duration")?)),
                    _ => return Err(ApiError::invalid("start and duration must be supplied together")),
                };
                let still = still.unwrap_or(false);
                let target = concat_host::enhance::target_for(&project,&source,scale,strength,still,span)
                    .ok_or_else(|| ApiError::invalid("The source cannot be read"))?;
                let request = EnhanceRequest { media_path:source,still,scale,strength,target:target.clone(),span };
                let enhancer = Arc::clone(&self.enhancer);
                self.spawn(method,&project,&target,move |report| {
                    let output = enhancer.enhance(&request,&mut |step| enhance_progress(&report,&enhancer,step))?;
                    Ok(json!({"file":output,"scale":scale,"strength":strength}))
                })
            }
            ExtensionRequest::EnhancePreview { path,file,time,scale } => {
                let project = self.project(api,&path)?;
                let source = Self::source(&file)?;
                let seconds = valid_number(time.unwrap_or(0.0),0.0,f64::MAX,"time")?;
                let scale = valid_number(f64::from(scale.unwrap_or(2.0)),1.0,4.0,"scale")? as f32;
                let request = PreviewRequest { media_path:source,seconds,scale };
                let enhancer = Arc::clone(&self.enhancer);
                let folder = project.join("cache");
                self.spawn(method,&project,Path::new(""),move |report| {
                    let preview = enhancer.preview(&request,&mut |step| enhance_progress(&report,&enhancer,step))?;
                    if report.cancelled() { return Err(Halt::Cancelled); }
                    std::fs::create_dir_all(&folder).map_err(|e| Halt::Failed(e.to_string()))?;
                    let name = report.job.status.lock().unwrap_or_else(|e| e.into_inner()).status.job.clone();
                    let plain = folder.join(format!("{name}-before.png"));
                    let enhanced = folder.join(format!("{name}-after.png"));
                    write_png(&plain,&preview.plain)?;
                    write_png(&enhanced,&preview.enhanced)?;
                    Ok(json!({"before":plain,"after":enhanced,"width":preview.enhanced.width(),
                        "height":preview.enhanced.height(),"tileSeconds":preview.tile_seconds,"tilesPerFrame":preview.tiles_per_frame}))
                })
            }
        }
    }

    fn spawn(
        &self,
        method: &str,
        project: &Path,
        output: &Path,
        work: impl FnOnce(Reporter) -> std::result::Result<Value, Halt> + Send + 'static,
    ) -> Result<Value> {
        let mut jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
        while jobs.len() >= 64 {
            let oldest = jobs
                .iter()
                .find(|(_, job)| {
                    job.status
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .status
                        .state
                        != JobState::Running
                })
                .map(|(name, _)| name.clone());
            if let Some(oldest) = oldest {
                jobs.remove(&oldest);
            } else {
                break;
            }
        }
        let name = format!("nous-{}", self.next.fetch_add(1, Ordering::Relaxed));
        let started = json!({"job":name,"path":project,"output":output});
        let job = Arc::new(Job {
            status: Mutex::new(ExtensionJobStatus {
                status: JobStatus::running(
                    &name,
                    &project.to_string_lossy(),
                    &output.to_string_lossy(),
                ),
                method: method.to_owned(),
                result: None,
                terminal_event: None,
            }),
            cancel: AtomicBool::new(false),
            lane: lane_of(method),
        });
        self.queue.enqueue(&job);
        jobs.insert(name.clone(), Arc::clone(&job));
        drop(jobs);
        let report = Reporter {
            job,
            events: Arc::clone(&self.events),
        };
        let failure_report = report.clone();
        let queue = Arc::clone(&self.queue);
        let thread = std::thread::Builder::new()
            .name(name.clone())
            .spawn(move || {
                let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    if queue.start(&report.job) && !report.cancelled() {
                        work(report.clone())
                    } else {
                        Err(Halt::Cancelled)
                    }
                }))
                .unwrap_or_else(|_| {
                    Err(Halt::Failed(
                        "The operation stopped after an internal failure".into(),
                    ))
                });
                queue.finish(&report, result);
            });
        match thread {
            Ok(thread) => {
                let mut threads = self.threads.lock().unwrap_or_else(|e| e.into_inner());
                let mut pending = Vec::new();
                for (project, thread) in threads.drain(..) {
                    if thread.is_finished() {
                        let _ = thread.join();
                    } else {
                        pending.push((project, thread));
                    }
                }
                pending.push((project.to_owned(), thread));
                *threads = pending;
                Ok(started)
            }
            Err(error) => {
                self.queue.finish(&failure_report, Err(Halt::Failed(error.to_string())));
                Err(ApiError::failed(error.to_string()))
            }
        }
    }

    fn cancel(&self, job: &Job) {
        self.cancel_jobs(std::iter::once(job));
    }

    fn cancel_jobs<'a>(&self, jobs: impl IntoIterator<Item = &'a Job>) {
        // Hold lane ownership steady until the shared service is signalled.
        let lanes = self.queue.lanes.lock().unwrap_or_else(|e| e.into_inner());
        for job in jobs {
            let status = job.status.lock().unwrap_or_else(|e| e.into_inner());
            if status.status.state != JobState::Running {
                continue;
            }
            job.cancel.store(true, Ordering::Relaxed);
            let active = lanes.get(job.lane).and_then(|lane| lane.active.as_deref());
            if active.is_some_and(|active| std::ptr::eq(active, job)) {
                match job.lane {
                    "voice generation" => self.speech.cancel(),
                    "picture enhancement" => self.enhancer.cancel(),
                    "media preparation" => self.preparation.cancel(),
                    _ => {}
                }
            }
        }
        self.queue.changed.notify_all();
    }

    pub(crate) fn close_project(&self, project: &Path) {
        {
            let jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
            self.cancel_jobs(jobs.values().filter_map(|job| {
                let status = job.status.lock().unwrap_or_else(|e| e.into_inner());
                (Path::new(&status.status.path) == project).then_some(job.as_ref())
            }));
        }
        let closed: Vec<_> = self
            .threads
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .extract_if(.., |(thread_project, _)| thread_project == project)
            .collect();
        for (_, thread) in closed {
            let _ = thread.join();
        }
    }

    pub(crate) fn finish(&self) {
        {
            let jobs = self.jobs.lock().unwrap_or_else(|e| e.into_inner());
            self.cancel_jobs(jobs.values().map(Arc::as_ref));
        }
        let threads = std::mem::take(&mut *self.threads.lock().unwrap_or_else(|e| e.into_inner()));
        for (_, thread) in threads {
            let _ = thread.join();
        }
    }
}

fn lane_of(method: &str) -> &'static str {
    match method {
        "speech.clone" => "voice generation",
        "video.enhance" | "video.enhancePreview" => "picture enhancement",
        "audio.beats" => "beat analysis",
        "media.erase" => "content repair",
        "media.quality" => "quality inspection",
        _ => "media preparation",
    }
}

struct VoiceRequest {
    target: PathBuf,
    source: String,
    stream: Option<u32>,
    kind: VoiceKind,
}

impl VoiceRequest {
    fn run(
        &self,
        data: &Path,
        report: &Reporter,
        progress: &mut (dyn FnMut(&str, f32) + Send),
    ) -> std::result::Result<concat_speech::isolate::Stems, Halt> {
        report.check_cancel()?;
        std::fs::create_dir_all(&self.target).map_err(|e| Halt::Failed(e.to_string()))?;
        let stems = concat_speech::isolate::Stems {
            voice: self.target.join("voice.wav"),
            rest: self.target.join("rest.wav"),
        };
        if stems.voice.is_file() && stems.rest.is_file() {
            return Ok(stems);
        }
        let memory = concat_host::memory::total();
        if self.kind == VoiceKind::Vocals {
            let mut fetch = |id| {
                concat_host::cutout::fetch_model(data, id, &report.job.cancel, &mut |got, total| {
                    progress("voice.downloading", got as f32 / total.max(1) as f32)
                })
            };
            let networks = concat_speech::vocals::Networks {
                vocals: fetch(ModelId::SpleeterVocals)?,
                accompaniment: fetch(ModelId::SpleeterAccompaniment)?,
            };
            concat_speech::vocals::separate(
                Path::new(&self.source),
                self.stream.map(|n| n as usize),
                &networks,
                &stems,
                concat_speech::vocals::workers_for(memory),
                &report.job.cancel,
                &mut |f| progress("separating", f),
            )?;
        } else {
            concat_speech::isolate::isolate(
                Path::new(&self.source),
                self.stream.map(|n| n as usize),
                &stems,
                concat_speech::isolate::workers_for(memory),
                &report.job.cancel,
                &mut |f| progress("isolating", f),
            )?;
        }
        report.check_cancel()?;
        Ok(stems)
    }
}

/// Requests are copied from one document revision before the API lock is
/// released. The worker writes reusable source caches, never document state.
struct Preparation {
    cutouts: Vec<AnalyseRequest>,
    regions: Vec<RegionRequest>,
    stabilizers: Vec<StabilizeRequest>,
    voices: Vec<VoiceRequest>,
}

impl Preparation {
    fn new(model: &Model, project: &Path) -> Result<Self> {
        let mut requests = Self {
            cutouts: Cutouts::requests(model, project)
                .into_iter()
                .map(|(_, r)| r)
                .collect(),
            regions: Vec::new(),
            stabilizers: Stabilizers::requests(model, project)
                .into_iter()
                .map(|(_, r)| r)
                .collect(),
            voices: Vec::new(),
        };
        let Some(sequence) = model.view.showing else {
            return Ok(requests);
        };
        for clip in concat_export::flatten::clips(model, sequence, None) {
            let Some(cutout) = clip
                .cutout
                .as_ref()
                .filter(|c| c.mode == CutoutMode::Custom)
            else {
                continue;
            };
            if !matches!(
                clip.kind,
                concat_export::ClipKind::Video | concat_export::ClipKind::Image
            ) {
                continue;
            }
            for stroke in cutout
                .strokes
                .iter()
                .filter(|s| concat_vision::strokes::is_smart(s))
            {
                if stroke.at.is_none() {
                    return Err(ApiError::invalid(format!(
                        "Smart brush strokes require at in source seconds: {}",
                        clip.path
                    )));
                }
                let range = (
                    clip.source_start,
                    clip.source_start + clip.duration * clip.speed.max(0.0625),
                );
                let request = RegionRequest {
                    project: project.to_path_buf(),
                    media_path: clip.path.clone(),
                    media_size: (
                        clip.media_width.unwrap_or(0),
                        clip.media_height.unwrap_or(0),
                    ),
                    still: clip.kind == concat_export::ClipKind::Image,
                    subject: cutout.subject.clone(),
                    ranges: vec![range],
                    stroke: stroke.clone(),
                };
                if let Some(held) = requests
                    .regions
                    .iter_mut()
                    .find(|held| held.dir() == request.dir())
                {
                    held.ranges.push(range);
                } else {
                    requests.regions.push(request);
                }
            }
        }
        for (lane, _) in model.lanes.index().of(sequence) {
            for (id, _, _) in model.items.index().on_lane(lane) {
                let Some(item) = model.items.get(id) else {
                    continue;
                };
                let (Some(mix), Content::Media(cut)) = (item.sound.voice.as_ref(), &item.content)
                else {
                    continue;
                };
                if matches!(mix.kind, VoiceKind::Unknown(_)) {
                    continue;
                }
                let Some(original) = model.media.get(cut.media) else {
                    continue;
                };
                let file = original;
                if !file.has_sound || file.kind == MediaKind::Image {
                    continue;
                }
                let target =
                    concat_export::voice_stems_dir(project, &file.path, cut.stream, &mix.kind);
                if !requests.voices.iter().any(|held| held.target == target) {
                    requests.voices.push(VoiceRequest {
                        target,
                        source: file.path.clone(),
                        stream: cut.stream,
                        kind: mix.kind.clone(),
                    });
                }
            }
        }
        Ok(requests)
    }

    fn run(
        self,
        services: &PreparationServices,
        data: &Path,
        report: &Reporter,
    ) -> std::result::Result<Value, Halt> {
        let counts = json!({"ready":true,"cutouts":self.cutouts.len(),"smartStrokes":self.regions.len(),
            "stabilizers":self.stabilizers.len(),"voices":self.voices.len()});
        let total =
            (self.cutouts.len() + self.regions.len() + self.stabilizers.len() + self.voices.len())
                .max(1);
        let mut completed = 0;
        for request in self.cutouts {
            report.check_cancel()?;
            if Cutouts::outstanding(&request) > 0 {
                services.cutouts.analyse(&request, &mut |progress| {
                    prepare_progress(report, "cutout", completed, total, progress);
                })?;
            }
            completed += 1;
            report.progress("cutout", completed as f32 / total as f32);
        }
        for request in self.regions {
            report.check_cancel()?;
            if request.outstanding() {
                if request.tripped() {
                    return Err(Halt::Failed(format!(
                        "Smart brush stopped unexpectedly on its previous run. Repaint this stroke to retry: {}",
                        request.media_path
                    )));
                }
                services.brushes.read(&request, &mut |progress| {
                    prepare_progress(report, "smartBrush", completed, total, progress);
                })?;
            }
            completed += 1;
            report.progress("smartBrush", completed as f32 / total as f32);
        }
        for request in self.stabilizers {
            report.check_cancel()?;
            if !Stabilizers::outstanding(&request).is_empty() {
                services.stabilizers.analyse(&request, &mut |fraction| {
                    report.progress(
                        "stabilization",
                        (completed as f32 + fraction) / total as f32,
                    );
                })?;
            }
            completed += 1;
            report.progress("stabilization", completed as f32 / total as f32);
        }
        for request in self.voices {
            request.run(data, report, &mut |stage, fraction| {
                let progress = if stage.ends_with("downloading") {
                    0.0
                } else {
                    fraction
                };
                report.progress(stage, (completed as f32 + progress) / total as f32);
            })?;
            completed += 1;
            report.progress("voice", completed as f32 / total as f32);
        }
        report.check_cancel()?;
        Ok(counts)
    }
}

struct PreparationServices {
    cutouts: Cutouts,
    brushes: Brushes,
    stabilizers: Stabilizers,
}

impl PreparationServices {
    fn cancel(&self) {
        self.cutouts.cancel();
        self.brushes.cancel();
        self.stabilizers.cancel();
    }

    fn run(
        &self,
        requests: Preparation,
        data: &Path,
        report: &Reporter,
    ) -> std::result::Result<Value, Halt> {
        // A service starts its own cancellation flag after entering its
        // gate. Re-send cancellation until it stops, including a cancel
        // that arrived between the worker's check and that gate entry.
        std::thread::scope(|scope| {
            let (finished, completion) = std::sync::mpsc::channel();
            scope.spawn(move || {
                while let Err(std::sync::mpsc::RecvTimeoutError::Timeout) =
                    completion.recv_timeout(std::time::Duration::from_millis(25))
                {
                    if report.cancelled() {
                        self.cancel();
                    }
                }
            });
            let result = requests.run(self, data, report);
            let _ = finished.send(());
            result
        })
    }
}

fn prepare_progress(
    report: &Reporter,
    stage: &str,
    completed: usize,
    total: usize,
    progress: Progress,
) {
    match progress {
        Progress::Fetching { .. } => report.progress(
            &format!("{stage}.downloading"),
            completed as f32 / total as f32,
        ),
        Progress::Analysing(fraction) => {
            report.progress(stage, (completed as f32 + fraction) / total as f32)
        }
    }
}

fn valid_number(value: f64, min: f64, max: f64, name: &str) -> Result<f64> {
    if !value.is_finite() || value < min || value > max {
        Err(ApiError::invalid(format!(
            "{name} must be between {min} and {max}"
        )))
    } else {
        Ok(value)
    }
}

fn enhance_progress(report: &Reporter, enhancer: &Enhancers, step: concat_host::cutout::Progress) {
    if report.cancelled() {
        enhancer.cancel();
    }
    match step {
        concat_host::cutout::Progress::Fetching { received, total } => {
            report.progress("downloading", received as f32 / total.max(1) as f32)
        }
        concat_host::cutout::Progress::Analysing(fraction) => {
            report.progress("enhancing", fraction)
        }
    }
}

pub(crate) fn write_png(path: &Path, frame: &concat_core::Frame) -> std::result::Result<(), Halt> {
    let partial = path.with_extension("part.png");
    let result = (|| {
        let file = std::fs::File::create(&partial).map_err(|e| e.to_string())?;
        let mut encoder =
            png::Encoder::new(std::io::BufWriter::new(file), frame.width(), frame.height());
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_depth(png::BitDepth::Eight);
        let mut writer = encoder.write_header().map_err(|e| e.to_string())?;
        writer
            .write_image_data(frame.pixels())
            .map_err(|e| e.to_string())?;
        writer.finish().map_err(|e| e.to_string())?;
        std::fs::rename(&partial, path).map_err(|e| e.to_string())
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(partial);
    }
    result.map_err(Halt::Failed)
}

/// A single contract continues to describe every model-callable operation.
pub fn contract_schema() -> Value {
    let mut contract = concat_api::contract_schema();
    let mut generator = SchemaSettings::draft2020_12().into_generator();
    generator.subschema_for::<ExtensionRequest>();
    let status = generator.subschema_for::<ExtensionJobStatus>().to_value();
    let definitions = generator.take_definitions(true);
    let variants = definitions["ExtensionRequest"]["oneOf"]
        .as_array()
        .expect("tagged extensions")
        .clone();
    let request_variants = contract["$defs"]["Request"]["oneOf"]
        .as_array_mut()
        .expect("upstream request");
    request_variants.extend(variants);
    for (name, value) in definitions {
        contract["$defs"]
            .as_object_mut()
            .expect("definitions")
            .entry(name)
            .or_insert(value);
    }
    let previous_status = contract["replies"]["export.status"].clone();
    contract["replies"]["export.status"] = json!({"anyOf":[previous_status,status]});
    for method in METHODS {
        contract["replies"][method] = if method == "models.vision" {
            json!({"type":"array","items":{"type":"object","required":["id","file","downloaded"],
                "properties":{"id":{"type":"string"},"file":{"type":"string"},"sizeBytes":{"type":"integer"},
                    "license":{"type":"string"},"downloaded":{"type":"boolean"}}}})
        } else {
            json!({"$ref":"#/$defs/Started"})
        };
    }
    let upstream_event = contract["event"].clone();
    let events: Vec<String> = METHODS
        .iter()
        .filter(|method| **method != "models.vision")
        .flat_map(|method| {
            ["progress", "done", "failed"].map(|suffix| format!("{method}.{suffix}"))
        })
        .collect();
    contract["event"] = json!({"oneOf":[upstream_event,{"type":"object","required":["event","job","path"],
        "properties":{"event":{"enum":events},"job":{"type":"string"},"path":{"type":"string"},
            "stage":{"type":"string"},"fraction":{"type":"number"},"result":{},"error":{"$ref":"#/$defs/ApiError"}}}]});
    contract["title"] = json!("Nous Cut Concat API");
    contract["extensions"] = json!({"nousCut":"0.3.0","terminalResults":"export.status retains result and terminalEvent after events are drained"});
    contract
}

#[cfg(test)]
mod queue_tests {
    use super::*;
    use std::ffi::{CStr, CString};
    use std::sync::mpsc;
    use std::time::{Duration, Instant};

    const TIMEOUT: Duration = Duration::from_secs(5);

    fn call(handle: u64, request: Value) -> Value {
        let request = CString::new(request.to_string()).unwrap();
        let pointer = unsafe { crate::nous_engine_call(handle, request.as_ptr()) };
        let reply: Value = serde_json::from_str(unsafe { CStr::from_ptr(pointer) }.to_str().unwrap()).unwrap();
        unsafe { crate::nous_engine_string_free(pointer); }
        assert!(reply.get("error").is_none(), "{reply}");
        reply["result"].clone()
    }

    fn status(handle: u64, job: &Value) -> Value {
        call(handle, json!({"method":"export.status","job":job}))
    }

    fn wait_for_state(handle: u64, job: &Value, expected: &str) -> Value {
        let deadline = Instant::now() + TIMEOUT;
        loop {
            let status = status(handle, job);
            if status["state"] != "running" || Instant::now() >= deadline {
                assert_eq!(status["state"], expected, "{status}");
                return status;
            }
            std::thread::sleep(Duration::from_millis(2));
        }
    }

    #[test]
    fn project_prepare_runs_in_order_and_skips_a_cancelled_queued_job() {
        let root = tempfile::tempdir().unwrap();
        let root_path = CString::new(root.path().to_str().unwrap()).unwrap();
        let handle = unsafe { crate::nous_engine_open(root_path.as_ptr()) };
        assert_ne!(handle, 0);
        let project = |name| {
            call(handle, json!({"method":"project.create","location":root.path(),"name":name}));
            root.path().join(name).canonicalize().unwrap()
        };
        let first = project("first");
        let skipped = project("skipped");
        let second = project("second");
        let engine = crate::engine(handle).unwrap();
        let (started_tx, started_rx) = mpsc::channel();
        let blocker = engine.extensions.spawn("media.cutout", &first, Path::new(""), move |report| {
            started_tx.send(()).unwrap();
            let deadline = Instant::now() + TIMEOUT;
            while !report.cancelled() && Instant::now() < deadline {
                std::thread::sleep(Duration::from_millis(2));
            }
            report.check_cancel()?;
            Err(Halt::Failed("fixture timed out".into()))
        }).unwrap()["job"].clone();
        started_rx.recv_timeout(TIMEOUT).unwrap();

        let prepare = |path: &Path| {
            call(handle, json!({"method":"project.prepare","path":path}))["job"].clone()
        };
        let skipped_job = prepare(&skipped);
        let first_job = prepare(&first);
        let second_job = prepare(&second);
        for job in [&skipped_job, &first_job, &second_job] {
            let waiting = status(handle, job);
            assert_eq!(waiting["state"], "running");
            assert_eq!(waiting["stage"], "queued");
        }
        call(handle, json!({"method":"export.cancel","job":skipped_job}));
        let stopped = wait_for_state(handle, &skipped_job, "cancelled");
        assert_ne!(stopped["stage"], "queued");
        assert_eq!(stopped["terminalEvent"]["event"], "project.prepare.failed");
        assert_eq!(status(handle, &blocker)["state"], "running");
        assert_eq!(status(handle, &first_job)["stage"], "queued");
        assert_eq!(status(handle, &second_job)["stage"], "queued");

        call(handle, json!({"method":"export.cancel","job":blocker}));
        wait_for_state(handle, &blocker, "cancelled");
        for job in [&first_job, &second_job] {
            let done = wait_for_state(handle, job, "done");
            assert_ne!(done["stage"], "queued");
            assert_eq!(done["terminalEvent"]["event"], "project.prepare.done");
        }
        crate::nous_engine_close(handle);
        let events = engine.events.lock().unwrap();
        let done: Vec<_> = events.iter()
            .filter(|event| event["event"] == "project.prepare.done")
            .map(|event| &event["job"])
            .collect();
        assert_eq!(done, [&first_job, &second_job]);
    }

    #[test]
    fn closing_project_cancels_only_its_jobs_and_allows_reopening() {
        let root = tempfile::tempdir().unwrap();
        let root_path = CString::new(root.path().to_str().unwrap()).unwrap();
        let handle = unsafe { crate::nous_engine_open(root_path.as_ptr()) };
        assert_ne!(handle, 0);
        let first = root.path().join("first");
        let second = root.path().join("second");
        call(handle, json!({"method":"project.create","location":root.path(),"name":"first"}));
        call(handle, json!({"method":"project.create","location":root.path(),"name":"second"}));
        let first = first.canonicalize().unwrap();
        let second = second.canonicalize().unwrap();
        let engine = crate::engine(handle).unwrap();
        let (started_tx, started_rx) = std::sync::mpsc::channel();
        let first_job = engine.extensions.spawn("media.quality", &first, Path::new(""), move |report| {
            started_tx.send(()).unwrap();
            while !report.cancelled() { std::thread::sleep(Duration::from_millis(2)); }
            Err(Halt::Cancelled)
        }).unwrap()["job"].clone();
        started_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        let first_waiting = engine.extensions.spawn("media.quality", &first, Path::new(""), |_| {
            panic!("closing the project should cancel its queued job")
        }).unwrap()["job"].clone();
        let second_waiting = engine.extensions.spawn("media.quality", &second, Path::new(""), |_| {
            Ok(json!({}))
        }).unwrap()["job"].clone();
        assert_eq!(status(handle, &first_waiting)["stage"], "queued");
        assert_eq!(status(handle, &second_waiting)["stage"], "queued");
        let release = Arc::new(AtomicBool::new(false));
        let other_release = Arc::clone(&release);
        let (other_tx, other_rx) = std::sync::mpsc::channel();
        let other_job = engine.extensions.spawn("media.erase", &second, Path::new(""), move |report| {
            other_tx.send(()).unwrap();
            while !other_release.load(Ordering::Relaxed) && !report.cancelled() {
                std::thread::sleep(Duration::from_millis(2));
            }
            report.check_cancel()?;
            Ok(json!({}))
        }).unwrap()["job"].clone();
        other_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        call(handle, json!({"method":"project.close","path":first,"save":false}));
        let closed = call(handle, json!({"method":"export.status","job":first_job}));
        let other = call(handle, json!({"method":"export.status","job":other_job}));
        release.store(true, Ordering::Relaxed);
        assert_eq!(closed["state"], "cancelled");
        assert_eq!(status(handle, &first_waiting)["state"], "cancelled");
        wait_for_state(handle, &second_waiting, "done");
        assert_eq!(other["state"], "running");
        call(handle, json!({"method":"project.open","path":first}));
        let next = engine.extensions.spawn("media.quality", &first, Path::new(""), |_| Ok(json!({}))).unwrap();
        assert!(next["job"].is_string());
        crate::nous_engine_close(handle);
    }
}
