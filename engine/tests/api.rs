// SPDX-License-Identifier: AGPL-3.0-or-later
use nous_cut_engine::*;
use serde_json::{Value, json};
use std::ffi::{CStr, CString};
use std::time::{Duration, Instant};

struct Client(u64);
impl Client {
    fn open(root: &std::path::Path) -> Self {
        let path = CString::new(root.to_str().unwrap()).unwrap();
        let handle = unsafe { nous_engine_open(path.as_ptr()) };
        assert_ne!(handle, 0);
        Self(handle)
    }
    fn request(&self, value: Value) -> Value {
        let input = CString::new(value.to_string()).unwrap();
        let pointer = unsafe { nous_engine_call(self.0, input.as_ptr()) };
        let result: Value =
            serde_json::from_str(unsafe { CStr::from_ptr(pointer) }.to_str().unwrap()).unwrap();
        unsafe {
            nous_engine_string_free(pointer);
        }
        result
    }
    fn call(&self, value: Value) -> Value {
        let reply = self.request(value.clone());
        assert!(reply.get("error").is_none(), "{value}: {reply}");
        reply["result"].clone()
    }
    fn events(&self) -> Value {
        let pointer = nous_engine_events(self.0);
        let result: Value =
            serde_json::from_str(unsafe { CStr::from_ptr(pointer) }.to_str().unwrap()).unwrap();
        unsafe {
            nous_engine_string_free(pointer);
        }
        result["result"].clone()
    }
    fn wait(&self, job: &Value) -> Value {
        let deadline = Instant::now() + Duration::from_secs(120);
        loop {
            let state = self.call(json!({"method":"export.status","job":job}));
            if state["state"] != "running" {
                return state;
            }
            assert!(Instant::now() < deadline, "job timed out: {state}");
            std::thread::sleep(Duration::from_millis(50));
        }
    }
}
impl Drop for Client {
    fn drop(&mut self) {
        nous_engine_close(self.0);
    }
}

#[test]
fn model_listing_reuses_the_native_models_directory() {
    let root = tempfile::tempdir().unwrap();
    let models = root.path().join("Models");
    std::fs::create_dir(&models).unwrap();
    std::fs::write(models.join("migan_pipeline_v2.onnx"), b"bundled").unwrap();
    for _ in 0..2 {
        let client = Client::open(root.path());
        let listed = client.call(json!({"method":"models.list"}));
        assert!(
            listed["transcribers"]
                .as_array()
                .is_some_and(|list| !list.is_empty())
        );
        assert!(
            listed["speech"]
                .as_array()
                .is_some_and(|list| !list.is_empty())
        );
        client.call(json!({"method":"models.vision"}));
    }
    assert!(models.join("whisper-models").is_dir());
    assert!(models.join("tts-models").is_dir());
    assert!(!models.join("Models").exists());
    assert!(
        !std::fs::read_dir(root.path())
            .unwrap()
            .any(|entry| { entry.unwrap().file_name() == "models" })
    );
    assert_eq!(
        std::fs::read(models.join("migan_pipeline_v2.onnx")).unwrap(),
        b"bundled"
    );
}

#[test]
fn real_media_document_history_preview_and_export_through_the_c_abi() {
    let storage = tempfile::tempdir().unwrap();
    let client = Client::open(storage.path());
    let input = storage.path().join("input.mp4");
    let status = std::process::Command::new("ffmpeg")
        .args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "lavfi",
            "-i",
            "color=c=red:s=128x128:r=10",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:sample_rate=24000",
            "-t",
            "1",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "aac",
        ])
        .arg(&input)
        .status()
        .unwrap();
    assert!(status.success());
    let path = storage.path().join("test").to_str().unwrap().to_owned();
    let created = client.call(
        json!({"method":"project.create","location":storage.path(),"name":"test",
        "video":{"width":128,"height":128,"rateNum":10,"rateDen":1}}),
    );
    let timeline = &created["project"]["timelines"][0];
    let track = timeline["tracks"][0]["id"].as_str().expect("default track");
    let imported = client.call(json!({"method":"media.import","path":path,"file":input}));
    let media = imported["project"]["media"][0]["id"].as_str().unwrap();
    let added=client.call(json!({"method":"edit.apply","path":path,"command":{"op":"addClip","mediaId":media,"trackId":track,"start":0}}));
    let clip = added["createdId"].as_str().unwrap();
    let edited=client.call(json!({"method":"edit.apply","path":path,"command":{"op":"updateClip","clipId":clip,"patch":{"volume":0.25,"opacity":0.7}}}));
    assert_eq!(
        edited["project"]["timelines"][0]["clips"][0]["volume"],
        0.25
    );
    let undo = client.call(json!({"method":"edit.undo","path":path}));
    assert_eq!(undo["project"]["timelines"][0]["clips"][0]["volume"], 1.0);
    let redo = client.call(json!({"method":"edit.redo","path":path}));
    assert_eq!(redo["document"], edited["document"]);
    client.call(json!({"method":"edit.apply","path":path,"command":{"op":"addTextClip","start":0,"duration":0.8,"style":{"content":"Test $100","fontSize":0.1}}}));
    let view = client.call(json!({"method":"project.get","path":path}));
    assert_eq!(
        view["project"]["timelines"][0]["clips"]
            .as_array()
            .unwrap()
            .len(),
        2
    );
    client.call(json!({"method":"project.save","path":path}));
    client.call(json!({"method":"project.close","path":path,"save":false}));
    let reopened = client.call(json!({"method":"project.open","path":path}));
    assert_eq!(reopened["document"], view["document"]);
    // Restore exactly the snapshot format used by the Swift trial adapter.
    let copy = storage.path().join("copy");
    client.call(json!({"method":"project.create","location":storage.path(),"name":"copy"}));
    client.call(json!({"method":"project.close","path":copy,"save":false}));
    std::fs::write(copy.join("project.concat"), view["document"].to_string()).unwrap();
    let restored = client.call(json!({"method":"project.open","path":copy}));
    assert_eq!(restored["document"], view["document"]);
    let preview = storage.path().join("preview.png");
    client.call(json!({"method":"preview.frame","path":path,"time":0.2,"output":preview,"width":128,"height":128}));
    assert!(std::fs::metadata(preview).unwrap().len() > 100);
    let output = storage.path().join("result.mp4");
    let started = client.call(json!({"method":"export.run","path":path,"output":output}));
    let deadline = Instant::now() + Duration::from_secs(60);
    loop {
        let state = client.call(json!({"method":"export.status","job":started["job"]}));
        if state["state"] != "running" {
            assert_eq!(state["state"], "done", "{state}");
            break;
        }
        assert!(Instant::now() < deadline, "export timed out");
        std::thread::sleep(Duration::from_millis(100));
    }
    let probe = client.call(json!({"method":"media.probe","path":output}));
    assert!(
        probe["audio"].is_object(),
        "export keeps source audio: {probe}"
    );
    let pcm = std::process::Command::new("ffmpeg")
        .args(["-v", "error", "-i"])
        .arg(&output)
        .args(["-f", "f32le", "-ac", "1", "-ar", "24000", "-"])
        .output()
        .unwrap();
    assert!(pcm.status.success());
    let energy: f64 = pcm
        .stdout
        .chunks_exact(4)
        .map(|bytes| f64::from(f32::from_le_bytes(bytes.try_into().unwrap())).powi(2))
        .sum();
    assert!(
        energy > 0.01,
        "exported audio must contain the source sine wave"
    );
}

#[test]
fn errors_are_structured_and_all_contract_entries_are_present() {
    let root = tempfile::tempdir().unwrap();
    let client = Client::open(root.path());
    assert!(client.request(json!({"method":"missing"}))["error"].is_object());
    assert!(client.request(json!({"method":"edit.apply","path":"missing","command":{"op":"trimClip","delta":"bad"}}))["error"].is_object());
    let contract = nous_cut_engine::contract_schema();
    assert_eq!(
        contract["$defs"]["Request"]["oneOf"]
            .as_array()
            .unwrap()
            .len(),
        50
    );
    assert_eq!(
        contract["$defs"]["Command"]["oneOf"]
            .as_array()
            .unwrap()
            .len(),
        64
    );
    assert!(
        !client
            .call(json!({"method":"catalogue.list"}))
            .as_array()
            .unwrap()
            .is_empty()
    );
    assert_eq!(contract["replies"].as_object().unwrap().len(), 50);
    for reference in contract.to_string().split("\"$ref\":\"#/$defs/").skip(1) {
        let name = reference.split('"').next().unwrap();
        assert!(
            contract["$defs"].get(name).is_some(),
            "unresolved schema reference {name}"
        );
    }
}

#[test]
fn extension_validation_and_model_readiness_are_explicit() {
    let root = tempfile::tempdir().unwrap();
    let client = Client::open(root.path());
    let path = root.path().join("extensions");
    client.call(json!({"method":"project.create","location":root.path(),"name":"extensions"}));
    let source = root.path().join("source.txt");
    std::fs::write(&source, b"not media").unwrap();
    let models = client.call(json!({"method":"models.vision"}));
    assert_eq!(models.as_array().unwrap().len(), 7);
    assert!(
        models
            .as_array()
            .unwrap()
            .iter()
            .all(|model| model["downloaded"] == false)
    );
    let invalid =
        client.request(json!({"method":"video.enhance","path":path,"file":source,"scale":8}));
    assert_eq!(invalid["error"]["code"], "invalid");
    let span =
        client.request(json!({"method":"video.enhance","path":path,"file":source,"start":1}));
    assert_eq!(span["error"]["code"], "invalid");
    let clone=client.request(json!({"method":"speech.clone","path":path,"file":source,"text":"test","model":"chatterbox-turbo-q8"}));
    assert_eq!(clone["error"]["code"], "invalid");
    assert!(
        clone["error"]["message"]
            .as_str()
            .unwrap()
            .contains("Install")
    );
    let unknown =
        client.request(json!({"method":"audio.beats","path":path,"file":source,"invented":true}));
    assert_eq!(unknown["error"]["code"], "invalid");
    let started = client.call(json!({"method":"audio.beats","path":path,"file":source}));
    let failed = client.wait(&started["job"]);
    assert_eq!(failed["state"], "failed");
    assert_eq!(failed["terminalEvent"]["event"], "audio.beats.failed");
    client.events();
    assert_eq!(
        client.call(json!({"method":"export.status","job":started["job"]})),
        failed
    );
}

#[test]
fn real_voice_isolation_and_beats_keep_results_after_event_drain() {
    let root = tempfile::tempdir().unwrap();
    let client = Client::open(root.path());
    let path = root.path().join("audio");
    client.call(json!({"method":"project.create","location":root.path(),"name":"audio"}));
    let source = root.path().join("input.wav");
    let generated = std::process::Command::new("ffmpeg")
        .args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:sample_rate=48000",
            "-t",
            "2",
            "-ac",
            "1",
        ])
        .arg(&source)
        .status()
        .unwrap();
    assert!(generated.success());
    let isolate = client.call(json!({"method":"audio.isolate","path":path,"file":source}));
    let isolated = client.wait(&isolate["job"]);
    assert_eq!(isolated["state"], "done", "{isolated}");
    for key in ["voice", "rest"] {
        let file = std::path::Path::new(isolated["result"][key].as_str().unwrap());
        assert!(std::fs::metadata(file).unwrap().len() > 100);
        let probe = client.call(json!({"method":"media.probe","path":file}));
        assert!(probe["audio"].is_object(), "{probe}");
    }
    client.events();
    assert_eq!(
        client.call(json!({"method":"export.status","job":isolate["job"]})),
        isolated
    );
    let beats = client.call(json!({"method":"audio.beats","path":path,"file":source}));
    let analysed = client.wait(&beats["job"]);
    assert_eq!(analysed["state"], "done", "{analysed}");
    assert!(analysed["result"]["beats"].is_array());
    assert!((analysed["result"]["seconds"].as_f64().unwrap() - 2.0).abs() < 0.1);
    client.events();
    assert_eq!(
        client.call(json!({"method":"export.status","job":beats["job"]})),
        analysed
    );
    let cancelled = client.call(json!({"method":"audio.beats","path":path,"file":source}));
    client.call(json!({"method":"export.cancel","job":cancelled["job"]}));
    let state = client.wait(&cancelled["job"]);
    assert_eq!(state["state"], "cancelled", "{state}");
    assert_eq!(state["error"]["code"], "cancelled");
}

#[test]
fn real_content_erase_accepts_brush_and_mask_and_keeps_video_audio() {
    let Some(model) = std::env::var_os("NOUS_MIGAN_MODEL") else {
        eprintln!("NOUS_MIGAN_MODEL is unset, skipping model inference test");
        return;
    };
    let root = tempfile::tempdir().unwrap();
    std::fs::create_dir(root.path().join("Models")).unwrap();
    std::fs::copy(model, root.path().join("Models/migan_pipeline_v2.onnx")).unwrap();
    let client = Client::open(root.path());
    let path = root.path().join("erase");
    client.call(json!({"method":"project.create","location":root.path(),"name":"erase"}));
    let source = root.path().join("image.png");
    let mut pixels = vec![0; 128 * 128 * 4];
    for y in 0..128 {
        for x in 0..128 {
            let color = if (55..73).contains(&x) && (55..73).contains(&y) {
                [240, 20, 20, 255]
            } else {
                [80, 160, 210, 255]
            };
            pixels[(y * 128 + x) * 4..(y * 128 + x + 1) * 4].copy_from_slice(&color);
        }
    }
    write_test_png(&source, 128, 128, &pixels);
    let image = client.call(
        json!({"method":"media.erase","path":path,"file":source,"clipId":"test-image",
        "strokes":[{"points":[[0.5,0.5]],"radius":0.13}]}),
    );
    let repaired = client.wait(&image["job"]);
    assert_eq!(repaired["state"], "done", "{repaired}");
    assert_eq!(repaired["result"]["clipId"], "test-image");
    let mut decoder = concat_media::Decoder::open(
        repaired["result"]["file"].as_str().unwrap(),
        &Default::default(),
    )
    .unwrap();
    let frame = concat_media::FrameSource::next_frame(&mut decoder)
        .unwrap()
        .unwrap();
    assert_eq!(frame.pixel(0, 0), Some([80, 160, 210, 255]));
    assert_ne!(frame.pixel(64, 64), Some([240, 20, 20, 255]));
    let video = root.path().join("input.mp4");
    let generated = std::process::Command::new("ffmpeg")
        .args([
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "color=c=blue:s=128x128:r=10,drawbox=x=55:y=55:w=18:h=18:color=red:t=fill",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:sample_rate=24000",
            "-t",
            "1",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "aac",
        ])
        .arg(&video)
        .status()
        .unwrap();
    assert!(generated.success());
    let mask = root.path().join("mask.png");
    let mut mask_pixels = vec![0; 64 * 64 * 4];
    for y in 0..64 {
        for x in 0..64 {
            let value = if (25..39).contains(&x) && (25..39).contains(&y) {
                255
            } else {
                0
            };
            mask_pixels[(y * 64 + x) * 4..(y * 64 + x + 1) * 4]
                .copy_from_slice(&[value, value, value, 255]);
        }
    }
    write_test_png(&mask, 64, 64, &mask_pixels);
    let started = client.call(
        json!({"method":"media.erase","path":path,"file":video,"mask":mask,
        "clipId":"test-video","start":0.2,"duration":0.5}),
    );
    let finished = client.wait(&started["job"]);
    assert_eq!(finished["state"], "done", "{finished}");
    assert_eq!(finished["result"]["sourceStart"], 0.2);
    assert_eq!(finished["result"]["duration"], 0.5);
    assert_eq!(finished["result"]["temporalConsistency"], false);
    let output = std::path::Path::new(finished["result"]["file"].as_str().unwrap());
    let info = client.call(json!({"method":"media.probe","path":output}));
    assert!(info["audio"].is_object(), "{info}");
    assert!(
        (info["duration"].as_f64().unwrap() - 0.5).abs() < 0.1,
        "{info}"
    );
    let pcm = std::process::Command::new("ffmpeg")
        .args(["-v", "error", "-i"])
        .arg(output)
        .args(["-f", "f32le", "-ac", "1", "-ar", "24000", "-"])
        .output()
        .unwrap();
    assert!(pcm.status.success());
    let energy: f64 = pcm
        .stdout
        .chunks_exact(4)
        .map(|bytes| f64::from(f32::from_le_bytes(bytes.try_into().unwrap())).powi(2))
        .sum();
    assert!(
        energy > 0.01,
        "repaired video must retain real source audio"
    );
    client.events();
    assert_eq!(
        client.call(json!({"method":"export.status","job":started["job"]})),
        finished
    );
}

#[test]
#[ignore = "requires NOUS_CUT_RVM_MODEL pointing to the real RVM MobileNetV3 weights"]
fn person_matting_preserves_the_subject_and_removes_the_fixture_background() {
    let root = tempfile::tempdir().unwrap();
    let storage = root.path().canonicalize().unwrap();
    let model = std::env::var_os("NOUS_CUT_RVM_MODEL").expect("NOUS_CUT_RVM_MODEL");
    let models = storage.join("Models/cutout-models");
    std::fs::create_dir_all(&models).unwrap();
    std::fs::copy(model, models.join("rvm-mobilenetv3.onnx")).unwrap();
    let source = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../studio-media/portrait.jpg")
        .canonicalize()
        .unwrap();
    let client = Client::open(&storage);
    let path = storage.join("portrait");
    let created = client.call(
        json!({"method":"project.create","location":storage,"name":"portrait",
        "video":{"width":720,"height":720,"rateNum":24,"rateDen":1}}),
    );
    let imported = client.call(json!({"method":"media.import","path":path,"file":source}));
    let added = client.call(json!({"method":"edit.apply","path":path,"command":{
        "op":"addClip","mediaId":imported["project"]["media"][0]["id"],
        "trackId":created["project"]["timelines"][0]["tracks"][0]["id"],"start":0}}));
    client.call(json!({"method":"edit.apply","path":path,"command":{
        "op":"setClipCutout","clipId":added["createdId"],
        "cutout":{"mode":"auto","subject":"person","feather":0}}}));
    let dir = concat_vision::mask_dir(
        &path,
        source.to_str().unwrap(),
        &concat_doc::model::Subject::Person,
    );
    let mut old = concat_vision::MaskStore::open(&dir);
    old.set_model("rvm-mobilenetv3-hd-v2@still").unwrap();
    old.put(0, &concat_vision::Mask::filled(720, 720, 128))
        .unwrap();
    let prepared = client.call(json!({"method":"project.prepare","path":path}));
    let ready = client.wait(&prepared["job"]);
    assert_eq!(ready["state"], "done", "{ready}");
    let store = concat_vision::MaskStore::open(&dir);
    assert_eq!(
        store.model(),
        Some(format!("{}@still", concat_vision::segment::PERSON_MODEL_ID).as_str())
    );
    let mask = store.mask_at(0.0).unwrap();
    assert_eq!((mask.width(), mask.height()), (720, 720));
    // Opaque interior points and distant background points on this fixed
    // photograph catch corrupted inference without inventing hair ground truth.
    for (x, y) in [(340, 400), (380, 570), (500, 570), (650, 620)] {
        let alpha = mask.bytes()[y * 720 + x];
        assert!(alpha > 240, "subject at {x},{y} was removed: {alpha}");
    }
    for (x, y) in [(120, 120), (165, 200), (100, 500), (620, 300)] {
        let alpha = mask.bytes()[y * 720 + x];
        assert!(alpha < 15, "background at {x},{y} was retained: {alpha}");
    }
    let preview = path.join("preview.png");
    client.call(json!({"method":"preview.frame","path":path,"time":0,"width":720,"height":720,"output":preview}));
    let mut decoder =
        concat_media::Decoder::open(preview.to_str().unwrap(), &Default::default()).unwrap();
    let frame = concat_media::FrameSource::next_frame(&mut decoder)
        .unwrap()
        .unwrap();
    assert!(
        frame.pixel(500, 570).unwrap()[0] > 100,
        "sweater must survive compositing"
    );
    assert!(
        frame.pixel(120, 120).unwrap()[0] < 5,
        "bus must disappear in the rendered preview"
    );
}

#[test]
fn project_prepare_keeps_document_and_supports_full_and_empty_brush_bases() {
    let root = tempfile::tempdir().unwrap();
    let client = Client::open(root.path());
    client.call(json!({"method":"project.create","location":root.path(),"name":"empty"}));
    let empty = client.call(json!({"method":"project.prepare","path":root.path().join("empty")}));
    let ready = client.wait(&empty["job"]);
    assert_eq!(ready["state"], "done", "{ready}");
    assert_eq!(
        ready["result"],
        json!({"ready":true,"cutouts":0,"smartStrokes":0,"stabilizers":0,"voices":0})
    );
    for (width, height) in [(128_u32, 96_u32), (96, 128)] {
        let name = format!("brush-{width}");
        let path = root.path().join(&name);
        let source = root.path().join(format!("{name}.png"));
        let pixels = [240, 80, 20, 255].repeat((width * height) as usize);
        write_test_png(&source, width, height, &pixels);
        let created = client.call(
            json!({"method":"project.create","location":root.path(),"name":name,
            "video":{"width":width,"height":height,"rateNum":10,"rateDen":1,"canvas":"#00000000"}}),
        );
        let track = &created["project"]["timelines"][0]["tracks"][0]["id"];
        let imported = client.call(json!({"method":"media.import","path":path,"file":source}));
        let added = client.call(json!({"method":"edit.apply","path":path,"command":{
            "op":"addClip","mediaId":imported["project"]["media"][0]["id"],"trackId":track,"start":0,"duration":1}}));
        let clip = &added["createdId"];
        // Use a cached segmentation result. This test exercises the public
        // prepare/preview path without downloading a visual model.
        let dir = concat_vision::mask_dir(
            &path,
            source.to_str().unwrap(),
            &concat_doc::model::Subject::Person,
        );
        let mut mask = concat_vision::MaskStore::open(&dir);
        mask.set_model(&format!(
            "{}@still",
            concat_vision::segment::PERSON_MODEL_ID
        ))
        .unwrap();
        mask.put(0, &concat_vision::Mask::filled(width, height, 128))
            .unwrap();
        let diameter = 1.0_f64.hypot(f64::from(height) / f64::from(width)) + 0.01;
        for (base_tool, tool, centre_visible) in
            [("eraser", "brush", true), ("brush", "eraser", false)]
        {
            let edited = client.call(json!({"method":"edit.apply","path":path,"command":{
                "op":"setClipCutout","clipId":clip,"cutout":{"mode":"custom","subject":"person","feather":0,
                    "strokes":[{"tool":base_tool,"size":diameter,"points":[[0.5,0.5]]},
                        {"tool":tool,"size":0.3,"points":[[0.5,0.5]]}]}}}));
            let cutout = &edited["project"]["timelines"][0]["clips"][0]["cutout"];
            let wire: concat_api::wire::Cutout = serde_json::from_value(cutout.clone()).unwrap();
            assert_eq!(wire.mode, concat_api::wire::CutoutMode::Custom);
            assert_eq!(wire.strokes.len(), 2);
            let roundtrip = client.call(json!({"method":"edit.apply","path":path,"command":{
                "op":"setClipCutout","clipId":clip,"cutout":cutout}}));
            assert_eq!(roundtrip["document"], edited["document"]);
            let started = client.call(json!({"method":"project.prepare","path":path}));
            let prepared = client.wait(&started["job"]);
            assert_eq!(prepared["state"], "done", "{prepared}");
            assert_eq!(prepared["result"]["cutouts"], 1);
            assert_eq!(prepared["result"]["smartStrokes"], 0);
            let after = client.call(json!({"method":"project.get","path":path}));
            assert_eq!(after["document"], edited["document"]);
            assert_eq!(after["canUndo"], edited["canUndo"]);
            let preview = path.join(format!("{base_tool}.png"));
            client.call(json!({"method":"preview.frame","path":path,"time":0.2,"output":preview,"width":width,"height":height}));
            let mut decoder =
                concat_media::Decoder::open(preview.to_str().unwrap(), &Default::default())
                    .unwrap();
            let frame = concat_media::FrameSource::next_frame(&mut decoder)
                .unwrap()
                .unwrap();
            let centre = frame.pixel(width / 2, height / 2).unwrap();
            let corner = frame.pixel(0, 0).unwrap();
            if centre_visible {
                assert!(
                    centre[0] > 200 && corner[0] < 10,
                    "{base_tool}: {centre:?}, {corner:?}"
                );
                assert_eq!((centre[3], corner[3]), (255, 0));
            } else {
                assert!(
                    centre[0] < 10 && corner[0] > 200,
                    "{base_tool}: {centre:?}, {corner:?}"
                );
                assert_eq!((centre[3], corner[3]), (0, 255));
            }
        }
        client.call(json!({"method":"edit.apply","path":path,"command":{
            "op":"setClipCutout","clipId":clip,"cutout":{"mode":"custom","subject":"person",
                "strokes":[{"tool":"smartBrush","size":0.1,"points":[[0.5,0.5]]}]}}}));
        let missing_at = client.request(json!({"method":"project.prepare","path":path}));
        assert_eq!(missing_at["error"]["code"], "invalid");
        assert!(
            missing_at["error"]["message"]
                .as_str()
                .unwrap()
                .contains("source seconds")
        );
    }
}

#[test]
fn project_prepare_runs_real_stabilization_and_reuses_voice_and_smart_regions() {
    let root = tempfile::tempdir().unwrap();
    let client = Client::open(root.path());
    let path = root.path().join("prepare");
    let source = root.path().join("source.mp4");
    let generated = std::process::Command::new("ffmpeg")
        .args([
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=size=128x96:rate=10",
            "-f",
            "lavfi",
            "-i",
            "sine=frequency=440:sample_rate=24000",
            "-t",
            "0.5",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-c:a",
            "aac",
        ])
        .arg(&source)
        .status()
        .unwrap();
    assert!(generated.success());
    let created = client.call(
        json!({"method":"project.create","location":root.path(),"name":"prepare",
        "video":{"width":128,"height":96,"rateNum":10,"rateDen":1}}),
    );
    let track = &created["project"]["timelines"][0]["tracks"][0]["id"];
    let imported = client.call(json!({"method":"media.import","path":path,"file":source}));
    assert_eq!(imported["project"]["media"][0]["hasAudio"], true);
    assert_eq!(imported["project"]["media"][0]["rateNum"], 10);
    assert_eq!(imported["project"]["media"][0]["rateDen"], 1);
    assert!(
        !imported["project"]["media"][0]["streams"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    let added = client.call(json!({"method":"edit.apply","path":path,"command":{
        "op":"addClip","mediaId":imported["project"]["media"][0]["id"],"trackId":track,"start":0}}));
    let clip = &added["createdId"];
    client.call(json!({"method":"edit.apply","path":path,"command":{
        "op":"setClipStabilize","clipId":clip,"stabilize":{"smoothness":0.5}}}));
    client.call(json!({"method":"edit.apply","path":path,"command":{
        "op":"setClipVoice","clipId":clip,"voice":{"kind":"speech","voice":1,"background":0}}}));
    let changed = client.call(json!({"method":"edit.apply","path":path,"command":{
        "op":"setClipSpeedCurve","clipId":clip,"curve":[{"at":0,"speed":1,"slope":1},{"at":1,"speed":2,"slope":1}]}}));
    let visible = &changed["project"]["timelines"][0]["clips"][0];
    assert_eq!(visible["stabilize"]["smoothness"], 0.5);
    assert_eq!(visible["voice"]["kind"], "speech");
    assert_eq!(visible["speedCurve"][0]["slope"].as_f64(), Some(1.0));
    assert_eq!(visible["timeMap"]["kind"], "keyed");
    assert!(visible["sourceEnd"].as_f64().unwrap() > visible["sourceIn"].as_f64().unwrap());
    for (op, key) in [
        ("setClipVoice", "voice"),
        ("setClipStabilize", "stabilize"),
        ("setClipSpeedCurve", "curve"),
    ] {
        let value = if key == "curve" {
            &visible["speedCurve"]
        } else {
            &visible[key]
        };
        let mut command = json!({"op":op,"clipId":clip});
        command[key] = value.clone();
        let roundtrip = client.call(json!({"method":"edit.apply","path":path,"command":command}));
        assert_eq!(roundtrip["document"], changed["document"], "{op}");
    }
    let voice = concat_export::voice_stems_dir(
        &path,
        source.to_str().unwrap(),
        None,
        &concat_doc::model::VoiceKind::Speech,
    );
    std::fs::create_dir_all(&voice).unwrap();
    let extract = std::process::Command::new("ffmpeg")
        .args(["-v", "error", "-i"])
        .arg(&source)
        .args(["-vn", "-ac", "1", "-ar", "24000"])
        .arg(voice.join("voice.wav"))
        .status()
        .unwrap();
    assert!(extract.success());
    std::fs::copy(voice.join("voice.wav"), voice.join("rest.wav")).unwrap();
    let before = client.call(json!({"method":"project.get","path":path}));
    let started = client.call(json!({"method":"project.prepare","path":path}));
    let prepared = client.wait(&started["job"]);
    assert_eq!(prepared["state"], "done", "{prepared}");
    assert_eq!(prepared["result"]["stabilizers"], 1);
    assert_eq!(prepared["result"]["voices"], 1);
    let motion = concat_vision::stabilize::motion_dir(&path, source.to_str().unwrap());
    assert!(concat_vision::stabilize::Motion::read(&motion).is_some());
    assert_eq!(
        client.call(json!({"method":"project.get","path":path}))["document"],
        before["document"]
    );
    client.events();
    assert_eq!(
        client.call(json!({"method":"export.status","job":started["job"]})),
        prepared
    );
    // A smart stroke uses the cached object region, including pixels far
    // from the brush point. No SlimSAM download or inference is needed.
    let image = root.path().join("smart.png");
    write_test_png(&image, 128, 96, &[230, 30, 20, 255].repeat(128 * 96));
    let imported = client.call(json!({"method":"media.import","path":path,"file":image}));
    let media = imported["project"]["media"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["path"] == image.to_str().unwrap())
        .unwrap();
    let added = client.call(json!({"method":"edit.apply","path":path,"command":{
        "op":"addClip","mediaId":media["id"],"trackId":track,"start":0.5,"duration":1}}));
    let smart_clip = &added["createdId"];
    client.call(json!({"method":"edit.apply","path":path,"command":{
        "op":"setClipCutout","clipId":smart_clip,"cutout":{"mode":"custom","subject":"person","feather":0,
            "strokes":[{"tool":"smartBrush","size":0.05,"points":[[0.65,0.5]],"at":0}]}}}));
    let mask_dir = concat_vision::mask_dir(
        &path,
        image.to_str().unwrap(),
        &concat_doc::model::Subject::Person,
    );
    let mut masks = concat_vision::MaskStore::open(&mask_dir);
    masks
        .set_model(&format!(
            "{}@still",
            concat_vision::segment::PERSON_MODEL_ID
        ))
        .unwrap();
    masks
        .put(0, &concat_vision::Mask::filled(128, 96, 0))
        .unwrap();
    let stroke = concat_doc::model::Stroke {
        tool: concat_doc::model::BrushTool::SmartBrush,
        size: 0.05,
        points: vec![[0.65, 0.5]],
        at: Some(concat_doc::Tick::ZERO),
    };
    let mut region = concat_vision::Mask::filled(128, 96, 0);
    for y in 0..96 {
        for x in 64..128 {
            region.bytes_mut()[y * 128 + x] = 255;
        }
    }
    concat_vision::MaskStore::open(&concat_vision::region_dir(&mask_dir, &stroke))
        .put(0, &region)
        .unwrap();
    let started = client.call(json!({"method":"project.prepare","path":path}));
    let ready = client.wait(&started["job"]);
    assert_eq!(ready["state"], "done", "{ready}");
    assert_eq!(ready["result"]["smartStrokes"], 1);
    let preview = path.join("smart-preview.png");
    client.call(json!({"method":"preview.frame","path":path,"time":0.7,"output":preview,"width":128,"height":96}));
    let mut decoder =
        concat_media::Decoder::open(preview.to_str().unwrap(), &Default::default()).unwrap();
    let frame = concat_media::FrameSource::next_frame(&mut decoder)
        .unwrap()
        .unwrap();
    assert!(frame.pixel(120, 10).unwrap()[0] > 200);
    assert!(frame.pixel(10, 10).unwrap()[0] < 10);
}

fn write_test_png(path: &std::path::Path, width: u32, height: u32, pixels: &[u8]) {
    let file = std::fs::File::create(path).unwrap();
    let mut encoder = png::Encoder::new(file, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut writer = encoder.write_header().unwrap();
    writer.write_image_data(pixels).unwrap();
    writer.finish().unwrap();
}

#[test]
fn still_cutout_applies_mask_to_original_alpha() {
    let root = tempfile::tempdir().unwrap();
    let client = Client::open(root.path());
    let project = root.path().join("cutout");
    client.call(json!({"method":"project.create","location":root.path(),"name":"cutout"}));
    let source = root.path().join("source.png");
    let mask = root.path().join("mask.png");
    let pixels = [
        20, 40, 60, 255, 80, 100, 120, 128, 10, 30, 50, 64, 200, 150, 100, 255,
    ];
    let values = [
        0, 0, 0, 255, 128, 128, 128, 255, 255, 255, 255, 128, 255, 255, 255, 255,
    ];
    write_test_png(&source, 2, 2, &pixels);
    write_test_png(&mask, 2, 2, &values);
    let started = client.call(json!({"method":"media.cutout","path":project,"file":source,"mask":mask,"clipId":"subject","still":true}));
    let finished = client.wait(&started["job"]);
    assert_eq!(finished["state"], "done", "{finished}");
    assert_eq!(finished["result"]["clipId"], "subject");
    assert_eq!(finished["result"]["width"], 2);
    assert_eq!(finished["result"]["height"], 2);
    let mut decoder = concat_media::Decoder::open(
        finished["result"]["file"].as_str().unwrap(),
        &Default::default(),
    )
    .unwrap();
    let frame = concat_media::FrameSource::next_frame(&mut decoder)
        .unwrap()
        .unwrap();
    assert_eq!(
        frame.pixels(),
        &[
            20, 40, 60, 0, 80, 100, 120, 64, 10, 30, 50, 32, 200, 150, 100, 255
        ]
    );
    let events = client.events();
    assert!(
        events
            .as_array()
            .unwrap()
            .iter()
            .any(|event| event["event"] == "media.cutout.done" && event["job"] == started["job"])
    );
    let larger = root.path().join("larger.png");
    let gradient_mask = root.path().join("gradient.png");
    write_test_png(&larger, 4, 4, &[100, 120, 140, 255].repeat(16));
    write_test_png(
        &gradient_mask,
        2,
        2,
        &[
            0, 0, 0, 255, 255, 255, 255, 255, 0, 0, 0, 255, 255, 255, 255, 255,
        ],
    );
    let started = client.call(json!({"method":"media.cutout","path":project,"file":larger,"mask":gradient_mask,"still":true}));
    let finished = client.wait(&started["job"]);
    assert_eq!(finished["state"], "done", "{finished}");
    let mut decoder = concat_media::Decoder::open(
        finished["result"]["file"].as_str().unwrap(),
        &Default::default(),
    )
    .unwrap();
    let frame = concat_media::FrameSource::next_frame(&mut decoder)
        .unwrap()
        .unwrap();
    assert_eq!(
        (0..4)
            .map(|x| frame.pixel(x, 1).unwrap()[3])
            .collect::<Vec<_>>(),
        vec![0, 64, 191, 255]
    );
    let rejected = client.request(
        json!({"method":"media.cutout","path":project,"file":source,"mask":mask,"still":false}),
    );
    assert!(rejected.get("error").is_some());
}
