// SPDX-License-Identifier: AGPL-3.0-or-later
//! Trimap-guided alpha refinement with ViTMatte Small Composition-1k.

use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};

use concat_core::{Frame, Halt};
use concat_vision::{mask::Mask, runtime::{Input, Model}};

const TILE: usize = 512;
const OVERLAP: usize = 128;
const STEP: usize = TILE - OVERLAP;

pub(crate) fn refine(
    frame: &Frame,
    mask: &Mask,
    model_path: &Path,
    cancel: &AtomicBool,
    progress: impl FnMut(f32),
) -> Result<Mask, Halt> {
    let mut model = None;
    refine_with(frame, mask, cancel, progress, |input, h, w| {
        if model.is_none() {
            model = Some(Model::from_file(model_path)?);
        }
        let output = model.as_mut().unwrap().run(
            vec![Input { name: "pixel_values", dims: vec![1, 4, h, w], data: input.into() }],
            &["alphas"],
        )?;
        let output = output.into_iter().next().ok_or("Invalid ViTMatte output")?;
        if output.dims != [1, 1, h, w]
            || output.data.len() != h * w
            || output.data.iter().any(|v| !v.is_finite())
        {
            return Err("Invalid ViTMatte output".into());
        }
        Ok(output.data.to_vec())
    })
}

fn check_cancel(cancel: &AtomicBool) -> Result<(), Halt> {
    if cancel.load(Ordering::Relaxed) { Err(Halt::Cancelled) } else { Ok(()) }
}

fn tile_starts(length: usize) -> Vec<usize> {
    let mut starts = vec![0];
    while starts.last().unwrap() + TILE < length {
        starts.push(starts.last().unwrap() + STEP);
    }
    starts
}

fn edge_weight(position: usize, length: usize, has_before: bool, has_after: bool) -> f32 {
    let mut weight = 1.0f32;
    if has_before && position < OVERLAP {
        weight = weight.min((position + 1) as f32 / (OVERLAP + 1) as f32);
    }
    if has_after && position + OVERLAP >= length {
        weight = weight.min((length - position) as f32 / (OVERLAP + 1) as f32);
    }
    weight
}

fn refine_with(
    frame: &Frame,
    mask: &Mask,
    cancel: &AtomicBool,
    mut progress: impl FnMut(f32),
    mut infer: impl FnMut(Vec<f32>, usize, usize) -> Result<Vec<f32>, Halt>,
) -> Result<Mask, Halt> {
    check_cancel(cancel)?;
    let (left, top, right, bottom) = selection_bounds(mask, frame.width(), frame.height())
        .ok_or_else(|| "The selection mask is empty".to_owned())?;
    let width = (right - left) as usize;
    let height = (bottom - top) as usize;
    let radius = (width.max(height) / 128).clamp(8, 32);
    let original = if mask.width() == frame.width() && mask.height() == frame.height() {
        mask.clone()
    } else {
        let mut resized = Mask::filled(frame.width(), frame.height(), 0);
        for y in 0..frame.height() {
            check_cancel(cancel)?;
            for x in 0..frame.width() {
                let u = (x as f32 + 0.5) / frame.width() as f32;
                let v = (y as f32 + 0.5) / frame.height() as f32;
                resized.bytes_mut()[y as usize * frame.width() as usize + x as usize] =
                    (mask.sample(u, v) * 255.0).round() as u8;
            }
        }
        resized
    };
    let mut result = original.clone();
    let xs = tile_starts(width);
    let ys = tile_starts(height);
    let total = xs.len() * ys.len();
    let mut completed = 0usize;
    // Only a single tile-height strip of accumulation is retained.
    let mut sums = vec![0.0f32; width * TILE];
    let mut weights = vec![0.0f32; width * TILE];
    let frame_width = frame.width() as usize;
    for (row, &tile_y) in ys.iter().enumerate() {
        check_cancel(cancel)?;
        let tile_height = TILE.min(height - tile_y);
        for (column, &tile_x) in xs.iter().enumerate() {
            check_cancel(cancel)?;
            let tile_width = TILE.min(width - tile_x);
            let x0 = (left as usize + tile_x).saturating_sub(radius);
            let y0 = (top as usize + tile_y).saturating_sub(radius);
            let x1 = (left as usize + tile_x + tile_width + radius).min(frame_width);
            let y1 = (top as usize + tile_y + tile_height + radius).min(frame.height() as usize);
            let halo_width = x1 - x0;
            let halo_height = y1 - y0;
            let pitch = halo_width + 1;
            let mut nonzero = vec![0u32; pitch * (halo_height + 1)];
            let mut nonfull = vec![0u32; pitch * (halo_height + 1)];
            for y in 0..halo_height {
                check_cancel(cancel)?;
                let mut row_nonzero = 0u32;
                let mut row_nonfull = 0u32;
                for x in 0..halo_width {
                    let value = original.bytes()[(y0 + y) * frame_width + x0 + x];
                    // Match the legacy trimap thresholds for probable background and foreground.
                    row_nonzero += u32::from(value > 10);
                    row_nonfull += u32::from(value < 245);
                    let index = (y + 1) * pitch + x + 1;
                    nonzero[index] = nonzero[index - pitch] + row_nonzero;
                    nonfull[index] = nonfull[index - pitch] + row_nonfull;
                }
            }
            let padded_width = tile_width.div_ceil(32) * 32;
            let padded_height = tile_height.div_ceil(32) * 32;
            let n = padded_width * padded_height;
            let mut trimap = vec![0u8; n];
            let mut has_refinable_unknown = false;
            for y in 0..tile_height {
                for x in 0..tile_width {
                    let gx = left as usize + tile_x + x;
                    let gy = top as usize + tile_y + y;
                    let ax = gx.saturating_sub(radius).max(x0) - x0;
                    let ay = gy.saturating_sub(radius).max(y0) - y0;
                    let bx = (gx + radius + 1).min(x1) - x0;
                    let by = (gy + radius + 1).min(y1) - y0;
                    let sum = |table: &[u32]| {
                        i64::from(table[by * pitch + bx]) + i64::from(table[ay * pitch + ax])
                            - i64::from(table[ay * pitch + bx]) - i64::from(table[by * pitch + ax])
                    };
                    let value = if sum(&nonzero) == 0 { 0 } else if sum(&nonfull) == 0 { 255 } else { 128 };
                    trimap[y * padded_width + x] = value;
                    let source = original.bytes()[gy * frame_width + gx];
                    // Preserve the legacy refined API's faint-alpha protection.
                    has_refinable_unknown |= value == 128 && (source == 0 || source > 10);
                }
            }
            if has_refinable_unknown {
                let mut input = vec![0.0f32; n * 4];
                for y in 0..tile_height {
                    check_cancel(cancel)?;
                    for x in 0..tile_width {
                        let i = y * padded_width + x;
                        input[3 * n + i] = f32::from(trimap[i]) / 255.0;
                        let gx = left as usize + tile_x + x;
                        let gy = top as usize + tile_y + y;
                        let pixel = &frame.pixels()[(gy * frame_width + gx) * 4..][..4];
                        for channel in 0..3 {
                            input[channel * n + i] = f32::from(pixel[channel]) / 127.5 - 1.0;
                        }
                    }
                }
                let values = infer(input, padded_height, padded_width)?;
                check_cancel(cancel)?;
                if values.len() != n || values.iter().any(|v| !v.is_finite()) {
                    return Err("Invalid ViTMatte output".into());
                }
                for y in 0..tile_height {
                    check_cancel(cancel)?;
                    let wy = edge_weight(y, tile_height, row > 0, row + 1 < ys.len());
                    for x in 0..tile_width {
                        let gx = left as usize + tile_x + x;
                        let gy = top as usize + tile_y + y;
                        let source = original.bytes()[gy * frame_width + gx];
                        let i = y * padded_width + x;
                        if trimap[i] != 128 || (source > 0 && source <= 10) { continue; }
                        let weight = wy * edge_weight(x, tile_width, column > 0, column + 1 < xs.len());
                        let at = y * width + tile_x + x;
                        sums[at] += values[i].clamp(0.0, 1.0) * weight;
                        weights[at] += weight;
                    }
                }
            }
            completed += 1;
            progress(completed as f32 / total as f32);
        }
        let flush = if row + 1 < ys.len() { STEP } else { tile_height };
        for y in 0..flush {
            check_cancel(cancel)?;
            for x in 0..width {
                let at = y * width + x;
                if weights[at] > 0.0 {
                    let index = (top as usize + tile_y + y) * frame_width + left as usize + x;
                    result.bytes_mut()[index] = (sums[at] / weights[at] * 255.0).round() as u8;
                }
            }
        }
        if row + 1 < ys.len() {
            sums.copy_within(flush * width.., 0);
            weights.copy_within(flush * width.., 0);
            let kept = (TILE - flush) * width;
            sums[kept..].fill(0.0);
            weights[kept..].fill(0.0);
        }
    }
    check_cancel(cancel)?;
    Ok(result)
}

fn selection_bounds(mask: &Mask, width: u32, height: u32) -> Option<(u32, u32, u32, u32)> {
    let (mw, mh) = (mask.width(), mask.height());
    // Exclude near-zero interpolation noise when choosing the model crop.
    // Pixels outside that crop retain their original alpha below.
    let threshold = if mask.bytes().iter().any(|&value| value > 10) { 10 } else { 0 };
    let mut bounds: Option<(u32, u32, u32, u32)> = None;
    for (index, &value) in mask.bytes().iter().enumerate() {
        if value <= threshold { continue; }
        let x = index as u32 % mw;
        let y = index as u32 / mw;
        bounds = Some(match bounds {
            Some((x0, y0, x1, y1)) => (x0.min(x), y0.min(y), x1.max(x + 1), y1.max(y + 1)),
            None => (x, y, x + 1, y + 1),
        });
    }
    let (x0, y0, x1, y1) = bounds?;
    let left = (u64::from(x0) * u64::from(width) / u64::from(mw)) as u32;
    let top = (u64::from(y0) * u64::from(height) / u64::from(mh)) as u32;
    let right = (u64::from(x1) * u64::from(width)).div_ceil(u64::from(mw)) as u32;
    let bottom = (u64::from(y1) * u64::from(height)).div_ceil(u64::from(mh)) as u32;
    let margin = (right - left).max(bottom - top).div_ceil(4);
    Some((left.saturating_sub(margin), top.saturating_sub(margin),
        right.saturating_add(margin).min(width), bottom.saturating_add(margin).min(height)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use concat_media::{DecodeOptions, Decoder, FrameSource};

    #[test]
    fn selection_bounds_cover_edges_thin_and_disconnected_regions() {
        let mut mask = Mask::filled(100, 100, 0);
        assert_eq!(selection_bounds(&mask, 200, 100), None);
        mask.bytes_mut()[0] = 255;
        assert_eq!(selection_bounds(&mask, 200, 100), Some((0, 0, 3, 2)));
        mask.bytes_mut()[99 * 100 + 99] = 255;
        assert_eq!(selection_bounds(&mask, 200, 100), Some((0, 0, 200, 100)));
        let mut thin = Mask::filled(100, 100, 0);
        for y in 20..80 { thin.bytes_mut()[y * 100 + 50] = 255; }
        assert_eq!(selection_bounds(&thin, 100, 100), Some((35, 5, 66, 95)));
        thin.bytes_mut()[0] = 5;
        assert_eq!(selection_bounds(&thin, 100, 100), Some((35, 5, 66, 95)));
        let mut faint = Mask::filled(100, 100, 0);
        faint.bytes_mut()[0] = 5;
        assert_eq!(selection_bounds(&faint, 100, 100), Some((0, 0, 2, 2)));
    }

    #[test]
    fn tiled_refinement_reestimates_soft_alpha_and_blends_boundaries() {
        let (width, height) = (1100u32, 600u32);
        let frame = Frame::from_rgba(width, height, vec![255; Frame::byte_len(width, height)]).unwrap();
        let mut mask = Mask::filled(width, height, 0);
        for y in 0..height as usize {
            for x in 450..650 {
                mask.bytes_mut()[y * width as usize + x] = 255;
            }
        }
        mask.bytes_mut()[300 * width as usize + 449] = 97;
        mask.bytes_mut()[301 * width as usize + 449] = 5;
        let mut calls = 0;
        let mut updates = Vec::new();
        let result = refine_with(&frame, &mask, &AtomicBool::new(false), |value| updates.push(value), |_, h, w| {
            calls += 1;
            assert!(h <= TILE && w <= TILE);
            Ok(vec![0.5; h * w])
        }).unwrap();
        assert!(calls > 1);
        assert_eq!(result.at(449, 300), 128);
        assert_eq!(result.at(449, 301), 5);
        assert_eq!(result.at(100, 300), 0);
        assert_eq!(result.at(550, 300), 255);
        for y in [383, 384, 511, 512] {
            assert_eq!(result.at(450, y), 128);
        }
        assert!(updates.windows(2).all(|pair| pair[0] <= pair[1]));
        assert_eq!(updates.last().copied(), Some(1.0));

        let soft = Mask::filled(32, 32, 97);
        let small_frame = Frame::from_rgba(32, 32, vec![255; Frame::byte_len(32, 32)]).unwrap();
        let result = refine_with(&small_frame, &soft, &AtomicBool::new(false), |_| {}, |_, h, w| Ok(vec![0.5; h * w])).unwrap();
        assert_eq!(result.at(16, 16), 128);
        let nearly_opaque = Mask::filled(32, 32, 254);
        let result = refine_with(&small_frame, &nearly_opaque, &AtomicBool::new(false), |_| {}, |_, _, _| unreachable!()).unwrap();
        assert_eq!(result.at(16, 16), 254);
    }

    #[test]
    fn solid_masks_and_thin_structures_are_handled() {
        let (width, height) = (600u32, 600u32);
        let frame = Frame::from_rgba(width, height, vec![255; Frame::byte_len(width, height)]).unwrap();
        let cancel = AtomicBool::new(false);
        let transparent = Mask::filled(width, height, 0);
        assert!(refine_with(&frame, &transparent, &cancel, |_| {}, |_, _, _| unreachable!()).is_err());
        let opaque = Mask::filled(width, height, 255);
        let result = refine_with(&frame, &opaque, &cancel, |_| {}, |_, _, _| unreachable!()).unwrap();
        assert_eq!(result, opaque);
        let mut thin = transparent;
        for y in 100..500 { thin.bytes_mut()[y * width as usize + 300] = 255; }
        let result = refine_with(&frame, &thin, &cancel, |_| {}, |_, h, w| Ok(vec![0.75; h * w])).unwrap();
        assert_eq!(result.at(300, 300), 191);
        assert_eq!(result.at(270, 300), 0);
    }

    #[test]
    fn cancellation_after_inference_does_not_return_a_mask() {
        let (width, height) = (800u32, 800u32);
        let frame = Frame::from_rgba(width, height, vec![255; Frame::byte_len(width, height)]).unwrap();
        let mut mask = Mask::filled(width, height, 0);
        for y in 0..height as usize {
            for x in 300..500 { mask.bytes_mut()[y * width as usize + x] = 255; }
        }
        let cancel = AtomicBool::new(false);
        let result = refine_with(&frame, &mask, &cancel, |_| {}, |_, h, w| {
            cancel.store(true, Ordering::Relaxed);
            Ok(vec![0.5; h * w])
        });
        assert!(matches!(result, Err(Halt::Cancelled)));
    }

    #[test]
    #[ignore = "requires NOUS_QA_REFINER and NOUS_QA_PHOTO fixtures"]
    fn real_model_refines_photo_and_preserves_definite_regions() {
        let path=std::env::var("NOUS_QA_PHOTO").unwrap();
        let mut decoder=Decoder::open(&path,&DecodeOptions::default().scaled_to(250,240).in_software()).unwrap();
        let frame=decoder.next_frame().unwrap().unwrap();
        let mut mask=Mask::filled(250,240,0);
        for y in 40..200 { for x in 40..210 { mask.bytes_mut()[y*250+x]=255; } }
        mask.bytes_mut()[239 * 250] = 5;
        let refined=refine(&frame,&mask,Path::new(&std::env::var("NOUS_QA_REFINER").unwrap()), &AtomicBool::new(false), |_| {}).unwrap();
        assert_eq!(refined.at(0,0),0);
        assert_eq!(refined.at(0,239),5);
        assert_eq!(refined.at(128,128),255);
        assert!(refined.bytes().iter().any(|alpha| *alpha > 0 && *alpha < 255));
    }
}
