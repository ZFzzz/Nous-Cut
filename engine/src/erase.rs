// SPDX-License-Identifier: AGPL-3.0-or-later
//! MI-GAN image inpainting and frame-wise video repair. A fixed mask is
//! applied to every requested video frame, with the original sound kept.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

use concat_core::{Frame, Halt, time::Rational};
use concat_media::{DecodeOptions, Decoder, EncodeOptions, Encoder, FrameSink, FrameSource};
use ort::session::Session;
use schemars::JsonSchema;
use serde::Deserialize;
use serde_json::{Value, json};

static NEXT_FILE: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(crate) struct EraseStroke {
    /// Points in the displayed source image, normalized to 0..1.
    points: Vec<[f64; 2]>,
    /// Brush radius as a fraction of the shorter image side, 0..1.
    radius: f64,
}

pub(crate) struct EraseRequest {
    pub model: PathBuf,
    pub lama: bool,
    pub project: PathBuf,
    pub source: String,
    pub mask: Option<String>,
    pub strokes: Vec<EraseStroke>,
    pub still: bool,
    pub start: f64,
    pub duration: Option<f64>,
    pub clip_id: Option<String>,
}

pub(crate) fn validate_strokes(strokes: &[EraseStroke]) -> Result<(), String> {
    if strokes.is_empty() {
        return Err("Choose a mask image or draw an area to erase".into());
    }
    for stroke in strokes {
        if !stroke.radius.is_finite()
            || stroke.radius <= 0.0
            || stroke.radius > 1.0
            || stroke.points.is_empty()
        {
            return Err("Each stroke needs points and a radius between 0 and 1".into());
        }
        if stroke
            .points
            .iter()
            .flatten()
            .any(|v| !v.is_finite() || !(0.0..=1.0).contains(v))
        {
            return Err("Stroke coordinates must be normalized between 0 and 1".into());
        }
    }
    Ok(())
}

impl EraseRequest {
    pub(crate) fn run(
        self,
        cancel: &AtomicBool,
        mut progress: impl FnMut(&str, f32),
    ) -> Result<Value, Halt> {
        progress("loading", 0.0);
        check_cancel(cancel)?;
        let mut session = Session::builder()
            .map_err(|e| e.to_string())?
            .with_intra_threads(2)
            .map_err(|e| e.to_string())?
            .commit_from_file(&self.model)
            .map_err(|e| e.to_string())?;
        let options = DecodeOptions::default()
            .in_software()
            .threaded(2)
            .starting_at(Rational::approximate(self.start).unwrap_or(Rational::ZERO));
        let options = if self.still { crate::cutout::safe_image_options(&self.source, options) } else { options };
        let mut decoder = Decoder::open(&self.source, &options).map_err(|e| e.to_string())?;
        let first = decoder
            .next_frame()
            .map_err(|e| e.to_string())?
            .ok_or_else(|| "The source has no image at the requested start".to_owned())?;
        let (width, height) = (first.width(), first.height());
        if width > 8192 || height > 8192 || u64::from(width) * u64::from(height) > 16_777_216 {
            return Err("Inpainting supports images up to 16 megapixels".into());
        }
        let mask = self.selection(width, height)?;
        if !mask.iter().any(|&v| v > 0) || !mask.iter().any(|&v| v == 0) {
            return Err("Select an area and leave some known background around it".into());
        }
        std::fs::create_dir_all(self.project.join("cache")).map_err(|e| e.to_string())?;
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_err(|e| e.to_string())?
            .as_nanos();
        let target = self.project.join("cache").join(format!(
            "erase-{stamp}-{}.{}",
            NEXT_FILE.fetch_add(1, Ordering::Relaxed),
            if self.still { "png" } else { "mp4" }
        ));
        let repair = |session: &mut Session, frame: &Frame| -> Result<Frame, Halt> {
            check_cancel(cancel)?;
            let pixels = if self.lama {
                crate::lama::repair(
                    session,
                    frame.pixels(),
                    &mask,
                    width as usize,
                    height as usize,
                    cancel,
                )?
            } else {
                crate::inpaint::repair(
                    session,
                    frame.pixels(),
                    &mask,
                    width as usize,
                    height as usize,
                )?
            };
            Frame::from_rgba(width, height, pixels)
                .ok_or_else(|| Halt::Failed("The repaired frame has an invalid size".into()))
        };
        if self.still {
            let repaired = repair(&mut session, &first)?;
            check_cancel(cancel)?;
            crate::api_extensions::write_png(&target, &repaired)?;
            return Ok(self.result(target, None, width, height));
        }
        let info = concat_media::probe(&self.source).map_err(|e| e.to_string())?;
        let video = info.require_video().map_err(|e| e.to_string())?;
        let rate = video.frame_rate;
        let fps = rate.fps().as_f64();
        let available = info
            .duration
            .map(|duration| (duration.as_f64() - self.start).max(0.0));
        let duration = self.duration.or(available);
        let expected = duration.map_or(0.0, |duration| duration * fps);
        let partial_video = target.with_extension("part.mp4");
        let partial_audio = target.with_extension("part.m4a");
        let partial_muxed = target.with_extension("muxed.part.mp4");
        let result = (|| -> Result<f64, Halt> {
            let mut encoder = Encoder::create(
                &partial_video,
                width,
                height,
                rate,
                &EncodeOptions {
                    threads: 2,
                    ..Default::default()
                },
            )
            .map_err(|e| e.to_string())?;
            let mut next = Some(first);
            let mut frames = 0u64;
            let mut previous: Option<(Frame, Frame)> = None;
            while let Some(frame) = next.take() {
                check_cancel(cancel)?;
                if let Some(duration) = duration {
                    let time = decoder
                        .position()
                        .map_or(self.start + frames as f64 / fps, |time| time.as_f64());
                    if time >= self.start + duration - 0.000001 {
                        break;
                    }
                }
                let answer = match &previous {
                    Some((before, answer)) if before == &frame => answer.clone(),
                    _ => {
                        let answer = repair(&mut session, &frame)?;
                        previous = Some((frame, answer.clone()));
                        answer
                    }
                };
                encoder.write_frame(&answer).map_err(|e| e.to_string())?;
                frames += 1;
                progress(
                    "repairing",
                    if expected > 0.0 {
                        (frames as f64 / expected).min(0.99) as f32
                    } else {
                        0.0
                    },
                );
                next = decoder.next_frame().map_err(|e| e.to_string())?;
            }
            if frames == 0 {
                return Err("The requested range contains no video frames".into());
            }
            encoder.finish().map_err(|e| e.to_string())?;
            drop(encoder);
            check_cancel(cancel)?;
            let covered = frames as f64 / fps;
            if info.audio.is_some() {
                progress("mixing audio", 0.99);
                if self.start > 0.0 || self.duration.is_some() {
                    let clip = concat_media::audio::AudioClip {
                        path: PathBuf::from(&self.source),
                        stream: None,
                        start: 0.0,
                        duration: covered,
                        source_start: self.start,
                        speed: 1.0,
                        tempo: Vec::new(),
                        preserve_pitch: true,
                        volume: 1.0,
                        volume_curve: concat_core::animate::Track::new(Vec::new()),
                        fade_in: 0.0,
                        fade_out: 0.0,
                        filter_chain: String::new(),
                    };
                    concat_media::audio::mix_to_file_until(
                        &[clip],
                        &[],
                        covered,
                        &partial_audio,
                        &|| cancel.load(Ordering::Relaxed),
                    )
                    .map_err(|e| e.to_string())?;
                    check_cancel(cancel)?;
                    concat_media::audio::mux(&partial_video, &partial_audio, &partial_muxed)
                        .map_err(|e| e.to_string())?;
                } else {
                    concat_media::audio::mux(
                        &partial_video,
                        Path::new(&self.source),
                        &partial_muxed,
                    )
                    .map_err(|e| e.to_string())?;
                }
                check_cancel(cancel)?;
                std::fs::rename(&partial_muxed, &target).map_err(|e| e.to_string())?;
            } else {
                check_cancel(cancel)?;
                std::fs::rename(&partial_video, &target).map_err(|e| e.to_string())?;
            }
            Ok(covered)
        })();
        drop(decoder);
        for path in [&partial_video, &partial_audio, &partial_muxed] {
            let _ = std::fs::remove_file(path);
        }
        result.map(|covered| self.result(target, Some(covered), width, height))
    }

    fn result(&self, file: PathBuf, duration: Option<f64>, width: u32, height: u32) -> Value {
        json!({"file":file,"source":self.source,"clipId":self.clip_id,"sourceStart":self.start,
            "start":self.start,"duration":duration,"covered":duration.map(|duration| [self.start,self.start+duration]),
            "width":width,"height":height,"temporalConsistency":false,
            "processing":if self.lama {"LaMa still-image inpainting"} else {"MI-GAN frame-wise inpainting with a fixed source mask"}})
    }

    fn selection(&self, width: u32, height: u32) -> Result<Vec<u8>, Halt> {
        if let Some(mask) = &self.mask {
            let options = crate::cutout::safe_image_options(mask, DecodeOptions::default().in_software());
            let mut decoder = Decoder::open(mask, &options)
                .map_err(|e| e.to_string())?;
            let frame = decoder
                .next_frame()
                .map_err(|e| e.to_string())?
                .ok_or_else(|| "The mask contains no image".to_owned())?;
            let mut values = Vec::with_capacity(width as usize * height as usize);
            for y in 0..height {
                for x in 0..width {
                    let pixel = frame
                        .pixel(x * frame.width() / width, y * frame.height() / height)
                        .unwrap_or([0, 0, 0, 0]);
                    let luminance = (u32::from(pixel[0]) * 77
                        + u32::from(pixel[1]) * 150
                        + u32::from(pixel[2]) * 29)
                        / 256;
                    values.push((luminance * u32::from(pixel[3]) / 255) as u8);
                }
            }
            return Ok(values);
        }
        let mut values = vec![0; width as usize * height as usize];
        for stroke in &self.strokes {
            let radius = stroke.radius * f64::from(width.min(height));
            for pair in stroke.points.windows(2) {
                paint_segment(&mut values, width, height, pair[0], pair[1], radius);
            }
            if stroke.points.len() == 1 {
                paint_segment(
                    &mut values,
                    width,
                    height,
                    stroke.points[0],
                    stroke.points[0],
                    radius,
                );
            }
        }
        Ok(values)
    }
}

fn check_cancel(cancel: &AtomicBool) -> Result<(), Halt> {
    if cancel.load(Ordering::Relaxed) {
        Err(Halt::Cancelled)
    } else {
        Ok(())
    }
}

fn paint_segment(
    mask: &mut [u8],
    width: u32,
    height: u32,
    from: [f64; 2],
    to: [f64; 2],
    radius: f64,
) {
    let a = [
        from[0] * f64::from(width - 1),
        from[1] * f64::from(height - 1),
    ];
    let b = [to[0] * f64::from(width - 1), to[1] * f64::from(height - 1)];
    let dx = b[0] - a[0];
    let dy = b[1] - a[1];
    let length = dx * dx + dy * dy;
    let min_x = (a[0].min(b[0]) - radius).floor().max(0.0) as u32;
    let min_y = (a[1].min(b[1]) - radius).floor().max(0.0) as u32;
    let max_x = (a[0].max(b[0]) + radius).ceil().min(f64::from(width - 1)) as u32;
    let max_y = (a[1].max(b[1]) + radius).ceil().min(f64::from(height - 1)) as u32;
    for y in min_y..=max_y {
        for x in min_x..=max_x {
            let t = if length > 0.0 {
                ((f64::from(x) - a[0]) * dx + (f64::from(y) - a[1]) * dy) / length
            } else {
                0.0
            }
            .clamp(0.0, 1.0);
            let distance =
                (f64::from(x) - a[0] - t * dx).powi(2) + (f64::from(y) - a[1] - t * dy).powi(2);
            if distance <= radius * radius {
                mask[y as usize * width as usize + x as usize] = 255;
            }
        }
    }
}
