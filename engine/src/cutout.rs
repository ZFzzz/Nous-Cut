// SPDX-License-Identifier: AGPL-3.0-or-later
//! Apply a selection mask to a still image without altering its colour.

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

use concat_core::{Frame, Halt};
use concat_doc::model::{BrushTool, Stroke};
use concat_media::{DecodeOptions, Decoder, FrameSource};
use schemars::JsonSchema;
use serde::Deserialize;
use serde_json::{Value, json};

static NEXT_FILE: AtomicU64 = AtomicU64::new(1);

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(crate) struct CutoutStroke {
    /// Either brush or eraser.
    tool: String,
    /// Brush diameter as a fraction of source-image width, greater than zero and at most one.
    size: f64,
    /// Source-image coordinates in the 0 through 1 range.
    points: Vec<[f64; 2]>,
}

pub(crate) fn validate_strokes(strokes: &[CutoutStroke]) -> Result<(), &'static str> {
    if strokes.len() > 64 || strokes.iter().map(|s| s.points.len()).sum::<usize>() > 8192 {
        return Err("Too many cutout strokes or points");
    }
    if strokes.iter().any(|s| {
        !matches!(s.tool.as_str(), "brush" | "eraser") || !s.size.is_finite()
            || s.size <= 0.0 || s.size > 1.0 || s.points.is_empty()
            || s.points.iter().flatten().any(|v| !v.is_finite() || !(0.0..=1.0).contains(v))
    }) {
        return Err("Invalid cutout stroke");
    }
    Ok(())
}

pub(crate) struct CutoutRequest {
    pub project: PathBuf,
    pub source: String,
    pub mask: String,
    pub clip_id: Option<String>,
    pub refine_model: Option<PathBuf>,
    pub strokes: Vec<CutoutStroke>,
}

impl CutoutRequest {
    pub fn run(
        self,
        cancel: &AtomicBool,
        mut progress: impl FnMut(&str, f32),
    ) -> Result<Value, Halt> {
        check_cancel(cancel)?;
        progress("loading", 0.0);
        let options = DecodeOptions::default().in_software().threaded(2);
        let source_options = safe_image_options(&self.source, options.clone());
        let mut source = Decoder::open(&self.source, &source_options).map_err(|e| e.to_string())?;
        let image = source
            .next_frame()
            .map_err(|e| e.to_string())?
            .ok_or_else(|| "The source contains no image".to_owned())?;
        let (width, height) = (image.width(), image.height());
        if width > 8192 || height > 8192 || u64::from(width) * u64::from(height) > 16_777_216 {
            return Err("Cutout supports images up to 16 megapixels".into());
        }
        check_cancel(cancel)?;
        let mask_options = safe_image_options(&self.mask, options);
        let mut decoder = Decoder::open(&self.mask, &mask_options).map_err(|e| e.to_string())?;
        let mask = decoder
            .next_frame()
            .map_err(|e| e.to_string())?
            .ok_or_else(|| "The mask contains no image".to_owned())?;
        let mut mask_width = mask.width() as usize;
        let mut mask_height = mask.height() as usize;
        if mask_width == 0
            || mask_height == 0
            || mask_width > 8192
            || mask_height > 8192
            || mask_width * mask_height > 16_777_216
        {
            return Err("The mask has an unsupported size".into());
        }
        let mut values = Vec::with_capacity(mask_width * mask_height);
        for row in mask.pixels().chunks_exact(mask_width * 4) {
            check_cancel(cancel)?;
            for pixel in row.chunks_exact(4) {
                let luminance = (u32::from(pixel[0]) * 77
                    + u32::from(pixel[1]) * 150
                    + u32::from(pixel[2]) * 29)
                    / 256;
                values.push((luminance * u32::from(pixel[3]) / 255) as u8);
            }
        }
        if let Some(model) = self.refine_model {
            check_cancel(cancel)?;
            progress("refining", 0.2);
            let coarse = concat_vision::mask::Mask::from_bytes(mask_width as u32, mask_height as u32, values)
                .ok_or_else(|| "The selection mask has an invalid size".to_owned())?;
            let refined = crate::refine::refine(&image, &coarse, &model, cancel, |fraction| {
                progress("refining", 0.2 + 0.7 * fraction);
            })?;
            check_cancel(cancel)?;
            mask_width = refined.width() as usize;
            mask_height = refined.height() as usize;
            values = refined.bytes().to_vec();
        }
        if !self.strokes.is_empty() {
            let mut full = Vec::with_capacity(width as usize * height as usize);
            for y in 0..height {
                check_cancel(cancel)?;
                let (y0, y1, fy) = sample_position(y, height, mask_height as u32);
                for x in 0..width {
                    let (x0, x1, fx) = sample_position(x, width, mask_width as u32);
                    let top = f32::from(values[y0 * mask_width + x0]) * (1.0 - fx) + f32::from(values[y0 * mask_width + x1]) * fx;
                    let bottom = f32::from(values[y1 * mask_width + x0]) * (1.0 - fx) + f32::from(values[y1 * mask_width + x1]) * fx;
                    full.push((top * (1.0 - fy) + bottom * fy).round() as u8);
                }
            }
            let mut painted = concat_vision::mask::Mask::from_bytes(width, height, full)
                .ok_or_else(|| "The selection mask has an invalid size".to_owned())?;
            for stroke in self.strokes {
                check_cancel(cancel)?;
                let stroke = Stroke {
                    tool: if stroke.tool == "brush" { BrushTool::Brush } else { BrushTool::Eraser },
                    size: stroke.size,
                    points: stroke.points,
                    at: None,
                };
                painted = concat_vision::strokes::paint(&painted, &[stroke], width as f32 / height as f32, &|_| None);
                check_cancel(cancel)?;
            }
            mask_width = width as usize;
            mask_height = height as usize;
            values = painted.bytes().to_vec();
        }
        let x_positions: Vec<_> = (0..width)
            .map(|x| sample_position(x, width, mask_width as u32))
            .collect();
        let mut pixels = image.pixels().to_vec();
        let mut any_selected = false;
        for y in 0..height {
            check_cancel(cancel)?;
            let (y0, y1, fy) = sample_position(y, height, mask_height as u32);
            for x in 0..width as usize {
                let (x0, x1, fx) = x_positions[x];
                let top = f32::from(values[y0 * mask_width + x0]) * (1.0 - fx)
                    + f32::from(values[y0 * mask_width + x1]) * fx;
                let bottom = f32::from(values[y1 * mask_width + x0]) * (1.0 - fx)
                    + f32::from(values[y1 * mask_width + x1]) * fx;
                let selection = (top * (1.0 - fy) + bottom * fy).round() as u32;
                any_selected |= selection != 0;
                let alpha = &mut pixels[(y as usize * width as usize + x) * 4 + 3];
                *alpha = ((u32::from(*alpha) * selection + 127) / 255) as u8;
            }
        }
        if !any_selected {
            return Err("The selection mask is empty".into());
        }
        let frame = Frame::from_rgba(width, height, pixels)
            .ok_or_else(|| "The cutout image has an invalid size".to_owned())?;
        let cache = self.project.join("cache");
        std::fs::create_dir_all(&cache).map_err(|e| e.to_string())?;
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_err(|e| e.to_string())?
            .as_nanos();
        let target = cache.join(format!(
            "cutout-{stamp}-{}.png",
            NEXT_FILE.fetch_add(1, Ordering::Relaxed)
        ));
        check_cancel(cancel)?;
        progress("writing", 0.9);
        crate::api_extensions::write_png(&target, &frame)?;
        if let Err(error) = check_cancel(cancel) {
            let _ = std::fs::remove_file(&target);
            return Err(error);
        }
        Ok(
            json!({"file":target,"source":self.source,"clipId":self.clip_id,"width":width,"height":height}),
        )
    }
}

// Probe before decoding so oversized legacy stills are reduced before their
// pixels are allocated. The aspect ratio remains unchanged within one pixel.
pub(crate) fn safe_image_options(path: &str, options: DecodeOptions) -> DecodeOptions {
    let Ok(info) = concat_host::media::probe(path) else { return options };
    let Some(video) = info.video else { return options };
    let (width, height) = (video.width, video.height);
    if width == 0 || height == 0 || (width <= 8192 && height <= 8192 && u64::from(width) * u64::from(height) <= 16_777_216) {
        return options;
    }
    let scale = (8192.0 / f64::from(width))
        .min(8192.0 / f64::from(height))
        .min((16_777_216.0 / (f64::from(width) * f64::from(height))).sqrt());
    let scaled_width = (f64::from(width) * scale).floor().max(1.0) as u32;
    let scaled_height = (f64::from(height) * scale).floor().max(1.0) as u32;
    options.scaled_to(scaled_width, scaled_height)
}

// Pixel-centre mapping preserves same-size masks exactly and bilinearly
// interpolates lower-resolution masks without shifting their edges.
fn sample_position(index: u32, output_size: u32, input_size: u32) -> (usize, usize, f32) {
    let position = ((index as f64 + 0.5) * f64::from(input_size) / f64::from(output_size) - 0.5)
        .clamp(0.0, f64::from(input_size - 1));
    let first = position.floor() as usize;
    (
        first,
        (first + 1).min(input_size as usize - 1),
        (position - first as f64) as f32,
    )
}

fn check_cancel(cancel: &AtomicBool) -> Result<(), Halt> {
    if cancel.load(Ordering::Relaxed) {
        Err(Halt::Cancelled)
    } else {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn corrections_replay_in_order_and_preserve_source_alpha() {
        let folder = tempfile::tempdir().unwrap();
        let source = folder.path().join("source.png");
        let mask = folder.path().join("mask.png");
        let image = Frame::from_rgba(16, 16, [100, 120, 140, 128].repeat(256)).unwrap();
        let mut selection_pixels = [0, 0, 0, 255].repeat(256);
        selection_pixels[..4].copy_from_slice(&[255, 255, 255, 255]);
        let selection = Frame::from_rgba(16, 16, selection_pixels).unwrap();
        crate::api_extensions::write_png(&source, &image).unwrap();
        crate::api_extensions::write_png(&mask, &selection).unwrap();
        let stroke = |tool: &str| CutoutStroke { tool: tool.into(), size: 0.5, points: vec![[0.5, 0.5]] };
        for (strokes, expected) in [(vec![stroke("brush"), stroke("eraser")], 0), (vec![stroke("eraser"), stroke("brush")], 128)] {
            let result = CutoutRequest { project: folder.path().into(), source: source.to_string_lossy().into(),
                mask: mask.to_string_lossy().into(), clip_id: None, refine_model: None, strokes }
                .run(&AtomicBool::new(false), |_, _| {});
            let result = result.unwrap();
            let mut decoder = Decoder::open(result["file"].as_str().unwrap(), &DecodeOptions::default().in_software()).unwrap();
            let image = decoder.next_frame().unwrap().unwrap();
            assert_eq!(image.pixel(8, 8).unwrap()[3], expected);
            assert_eq!(image.pixel(0, 0).unwrap()[3], 128);
            assert_eq!(image.pixel(15, 15).unwrap()[3], 0);
        }
    }

    #[test]
    fn corrections_validate_limits_and_tools() {
        let good = || CutoutStroke { tool: "brush".into(), size: 0.1, points: vec![[0.5, 0.5]] };
        assert!(validate_strokes(&[]).is_ok());
        assert!(validate_strokes(&[good()]).is_ok());
        let mut bad = good(); bad.tool = "smartBrush".into();
        assert!(validate_strokes(&[bad]).is_err());
        let mut bad = good(); bad.points = vec![[1.1, 0.5]];
        assert!(validate_strokes(&[bad]).is_err());
        let mut bad = good(); bad.size = 0.0;
        assert!(validate_strokes(&[bad]).is_err());
        assert!(validate_strokes(&(0..65).map(|_| good()).collect::<Vec<_>>()).is_err());
        let mut bad = good(); bad.points = vec![[0.5, 0.5]; 8193];
        assert!(validate_strokes(&[bad]).is_err());
    }

    #[test]
    #[ignore = "requires NOUS_QA_LARGE_IMAGE test fixture"]
    fn oversized_still_keeps_mask_coordinates() {
        let source = std::env::var("NOUS_QA_LARGE_IMAGE").expect("fixture path");
        let folder = tempfile::tempdir().unwrap();
        let mask = folder.path().join("mask.pgm");
        let mut pixels = b"P5\n100 100\n255\n".to_vec();
        for _ in 0..100 { pixels.extend((0..100).map(|x| if x < 50 { 255 } else { 0 })); }
        std::fs::write(&mask,pixels).unwrap();
        let result = CutoutRequest { project:folder.path().to_path_buf(),source,
            mask:mask.to_string_lossy().into_owned(),clip_id:None,refine_model:None,strokes:vec![] }
            .run(&AtomicBool::new(false),|_,_| {}).unwrap();
        let width = result["width"].as_u64().unwrap() as u32;
        let height = result["height"].as_u64().unwrap() as u32;
        assert!(width <= 8192 && height <= 8192 && u64::from(width)*u64::from(height) <= 16_777_216);
        let mut output = Decoder::open(result["file"].as_str().unwrap(),&DecodeOptions::default().in_software()).unwrap();
        let frame = output.next_frame().unwrap().unwrap();
        assert_eq!(frame.pixel(width/4,height/2).unwrap()[3],255);
        assert_eq!(frame.pixel(width*3/4,height/2).unwrap()[3],0);
        println!("cutout output {width}x{height}; selected and unselected mask locations passed");
    }

    #[test]
    #[ignore = "requires photo, mask, model and output fixtures"]
    fn compare_refined_cutout() {
        let source=std::env::var("NOUS_QA_PHOTO").unwrap();
        let mask=std::env::var("NOUS_QA_MASK").unwrap();
        let model=std::env::var("NOUS_QA_REFINER").unwrap();
        let folder=std::path::PathBuf::from(std::env::var("NOUS_QA_OUTPUT").unwrap());
        for (name, refine_model) in [("standard",None),("refined",Some(model.into()))] {
            let started=std::time::Instant::now();
            let result=CutoutRequest {project:folder.clone(),source:source.clone(),mask:mask.clone(),clip_id:None,refine_model,strokes:vec![]}
                .run(&AtomicBool::new(false),|_,_| {}).unwrap();
            std::fs::copy(result["file"].as_str().unwrap(),folder.join(format!("{name}.png"))).unwrap();
            println!("{name}: {}x{}, {:?}",result["width"],result["height"],started.elapsed());
        }
    }
}
