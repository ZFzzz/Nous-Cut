// SPDX-License-Identifier: AGPL-3.0-or-later
//! Deterministic inspection of a rendered file's streams and sampled frames.

use std::sync::atomic::{AtomicBool, Ordering};

use concat_core::{Halt, time::Rational};
use concat_media::{DecodeOptions, Decoder, FrameSource, SeekableSource};
use serde_json::{Value, json};

pub(crate) struct QualityRequest {
    pub source: String,
    pub expected_width: Option<u32>,
    pub expected_height: Option<u32>,
    pub expect_audio: Option<bool>,
    pub samples: u32,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[ignore = "requires NOUS_QA_BLACK_VIDEO and NOUS_QA_WHITE_VIDEO fixtures"]
    fn detects_dark_frames_and_missing_audio_without_failing() {
        let run = |name: &str| QualityRequest {
            source: std::env::var(name).unwrap(),
            expected_width: Some(320), expected_height: Some(180), expect_audio: Some(true), samples: 4,
        }.run(&AtomicBool::new(false), |_| {}).unwrap();
        let black = run("NOUS_QA_BLACK_VIDEO");
        let warnings = black["warnings"].as_array().unwrap();
        assert_eq!(warnings.iter().filter(|item| item["code"] == "dark_frame").count(), 4);
        assert!(warnings.iter().any(|item| item["code"] == "audio_missing"));
        let white = run("NOUS_QA_WHITE_VIDEO");
        assert!(white["warnings"].as_array().unwrap().is_empty());
        assert_eq!(white["hasAudio"], true);
    }
}

impl QualityRequest {
    pub fn run(self, cancel: &AtomicBool, mut progress: impl FnMut(f32)) -> Result<Value, Halt> {
        if cancel.load(Ordering::Relaxed) { return Err(Halt::Cancelled); }
        let info = concat_host::media::probe(&self.source).map_err(Halt::Failed)?;
        let video = info.video.as_ref().ok_or_else(|| Halt::Failed("The file has no video stream".into()))?;
        if video.width == 0 || video.height == 0 {
            return Err(Halt::Failed("The video has invalid dimensions".into()));
        }
        let mut warnings = Vec::new();
        if self.expected_width.is_some_and(|width| width != video.width)
            || self.expected_height.is_some_and(|height| height != video.height) {
            warnings.push(json!({"code":"dimensions_mismatch", "expectedWidth":self.expected_width,
                "expectedHeight":self.expected_height, "width":video.width, "height":video.height}));
        }
        if self.expect_audio == Some(true) && info.audio.is_none() {
            warnings.push(json!({"code":"audio_missing"}));
        }
        let scale = (160.0 / f64::from(video.width.max(video.height))).min(1.0);
        let width = (f64::from(video.width) * scale).round().max(1.0) as u32;
        let height = (f64::from(video.height) * scale).round().max(1.0) as u32;
        let mut decoder = Decoder::open(&self.source, &DecodeOptions::default().scaled_to(width, height).in_software().threaded(2))
            .map_err(|error| Halt::Failed(error.to_string()))?;
        let duration = info.duration.filter(|value| value.is_finite() && *value > 0.0);
        let count = if duration.is_some() { self.samples } else { 1 };
        let mut frames = Vec::with_capacity(count as usize);
        for index in 0..count {
            if cancel.load(Ordering::Relaxed) { return Err(Halt::Cancelled); }
            let requested = duration.map_or(0.0, |length| length * (f64::from(index) + 0.5) / f64::from(count));
            let time = Rational::approximate(requested).ok_or_else(|| Halt::Failed("Invalid video duration".into()))?;
            decoder.seek(time).map_err(|error| Halt::Failed(error.to_string()))?;
            let frame = decoder.next_frame().map_err(|error| Halt::Failed(error.to_string()))?
                .ok_or_else(|| Halt::Failed(format!("No video frame at {requested:.3} seconds")))?;
            let actual = decoder.position().map(|position| position.as_f64());
            let total = frame.pixels().len() / 4;
            if total == 0 { return Err(Halt::Failed("The decoded frame has no pixels".into())); }
            let dark = frame.pixels().chunks_exact(4)
                .filter(|pixel| pixel[0] <= 16 && pixel[1] <= 16 && pixel[2] <= 16).count();
            let dark_fraction = dark as f64 / total as f64;
            if dark_fraction >= 0.995 {
                warnings.push(json!({"code":"dark_frame", "requestedTime":requested, "actualTime":actual,
                    "darkFraction":dark_fraction}));
            }
            frames.push(json!({"requestedTime":requested,"actualTime":actual,"darkFraction":dark_fraction}));
            progress((index + 1) as f32 / count as f32);
        }
        Ok(json!({"file":self.source,"duration":duration,"width":video.width,"height":video.height,
            "hasAudio":info.audio.is_some(),"audioTracks":info.audio_tracks.len(),"frames":frames,"warnings":warnings}))
    }
}
