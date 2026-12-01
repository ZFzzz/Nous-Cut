// SPDX-License-Identifier: AGPL-3.0-or-later
//! Still-image repair with the fixed-size LaMa ONNX model.

use std::sync::atomic::{AtomicBool, Ordering};

use concat_core::Halt;
use ort::{session::Session, value::Tensor};

const SIZE: usize = 512;

fn coordinate(index: usize, source: usize, target: usize) -> (usize, usize, f32) {
    let point = ((index as f64 + 0.5) * source as f64 / target as f64 - 0.5)
        .clamp(0.0, (source - 1) as f64);
    let first = point.floor() as usize;
    (
        first,
        (first + 1).min(source - 1),
        (point - first as f64) as f32,
    )
}

pub(crate) fn repair(
    session: &mut Session,
    rgba: &[u8],
    mask: &[u8],
    width: usize,
    height: usize,
    cancel: &AtomicBool,
) -> Result<Vec<u8>, Halt> {
    let mut min_x = width;
    let mut min_y = height;
    let mut max_x = 0;
    let mut max_y = 0;
    let mut known = false;
    for (index, &value) in mask.iter().enumerate() {
        if value == 0 {
            known = true;
        } else {
            let x = index % width;
            let y = index / width;
            min_x = min_x.min(x);
            min_y = min_y.min(y);
            max_x = max_x.max(x + 1);
            max_y = max_y.max(y + 1);
        }
    }
    if min_x == width {
        return Ok(rgba.to_vec());
    }
    if !known {
        return Err("leave some known background around the selection".into());
    }
    let side = ((max_x - min_x).max(max_y - min_y) * 2).max(SIZE);
    let crop_width = side.min(width);
    let crop_height = side.min(height);
    let left = ((min_x + max_x).saturating_sub(crop_width) / 2).min(width - crop_width);
    let top = ((min_y + max_y).saturating_sub(crop_height) / 2).min(height - crop_height);
    let count = SIZE * SIZE;
    let mut image = vec![0.0f32; 3 * count];
    let mut selection = vec![0.0f32; count];
    for y in 0..SIZE {
        if cancel.load(Ordering::Relaxed) {
            return Err(Halt::Cancelled);
        }
        let (y0, y1, fy) = coordinate(y, crop_height, SIZE);
        let nearest_y = ((y * crop_height + crop_height / 2) / SIZE).min(crop_height - 1);
        for x in 0..SIZE {
            let (x0, x1, fx) = coordinate(x, crop_width, SIZE);
            let nearest_x = ((x * crop_width + crop_width / 2) / SIZE).min(crop_width - 1);
            selection[y * SIZE + x] = if mask[(top + nearest_y) * width + left + nearest_x] > 0 {
                1.0
            } else {
                0.0
            };
            for channel in 0..3 {
                let sample =
                    |xx, yy| f32::from(rgba[((top + yy) * width + left + xx) * 4 + channel]);
                let a = sample(x0, y0) * (1.0 - fx) + sample(x1, y0) * fx;
                let b = sample(x0, y1) * (1.0 - fx) + sample(x1, y1) * fx;
                image[channel * count + y * SIZE + x] = (a * (1.0 - fy) + b * fy) / 255.0;
            }
        }
    }
    // Keep tiny or disconnected selected regions when the crop is reduced.
    if crop_width > SIZE || crop_height > SIZE {
        for y in 0..crop_height {
            if cancel.load(Ordering::Relaxed) {
                return Err(Halt::Cancelled);
            }
            for x in 0..crop_width {
                if mask[(top + y) * width + left + x] != 0 {
                    selection[(y * SIZE / crop_height) * SIZE + x * SIZE / crop_width] = 1.0;
                }
            }
        }
    }
    let image = Tensor::from_array(([1usize, 3, SIZE, SIZE], image)).map_err(|e| e.to_string())?;
    let selection =
        Tensor::from_array(([1usize, 1, SIZE, SIZE], selection)).map_err(|e| e.to_string())?;
    let outputs = session
        .run(ort::inputs!["image" => image, "mask" => selection])
        .map_err(|e| e.to_string())?;
    if cancel.load(Ordering::Relaxed) {
        return Err(Halt::Cancelled);
    }
    let (shape, output) = outputs[0]
        .try_extract_tensor::<f32>()
        .map_err(|e| e.to_string())?;
    if shape.as_ref() != [1, 3, SIZE as i64, SIZE as i64] || output.len() != 3 * count {
        return Err("the inpainting model returned an unexpected image shape".into());
    }
    let mut result = rgba.to_vec();
    for y in 0..crop_height {
        if cancel.load(Ordering::Relaxed) {
            return Err(Halt::Cancelled);
        }
        let (y0, y1, fy) = coordinate(y, SIZE, crop_height);
        for x in 0..crop_width {
            let index = (top + y) * width + left + x;
            let alpha = u32::from(mask[index]);
            if alpha == 0 {
                continue;
            }
            let (x0, x1, fx) = coordinate(x, SIZE, crop_width);
            for channel in 0..3 {
                let sample = |xx, yy| output[channel * count + yy * SIZE + xx];
                let a = sample(x0, y0) * (1.0 - fx) + sample(x1, y0) * fx;
                let b = sample(x0, y1) * (1.0 - fx) + sample(x1, y1) * fx;
                let predicted = (a * (1.0 - fy) + b * fy).clamp(0.0, 255.0).round() as u32;
                let original = u32::from(rgba[index * 4 + channel]);
                result[index * 4 + channel] =
                    ((predicted * alpha + original * (255 - alpha) + 127) / 255) as u8;
            }
        }
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn real_lama_preserves_unselected_pixels_and_alpha() {
        let Some(path) = std::env::var_os("NOUS_LAMA_MODEL") else {
            return;
        };
        let mut session = Session::builder()
            .unwrap()
            .with_intra_threads(2)
            .unwrap()
            .commit_from_file(path)
            .unwrap();
        let (width, height) = (128, 128);
        let mut image = vec![0; width * height * 4];
        for pixel in image.chunks_exact_mut(4) {
            pixel.copy_from_slice(&[60, 140, 200, 121]);
        }
        let mut mask = vec![0; width * height];
        for y in 45..80 {
            for x in 44..85 {
                let index = y * width + x;
                mask[index] = if x == 44 { 100 } else { 255 };
                image[index * 4..index * 4 + 3].copy_from_slice(&[240, 20, 20]);
            }
        }
        mask[0] = 255;
        let cancel = AtomicBool::new(false);
        let result = repair(&mut session, &image, &mask, width, height, &cancel).unwrap();
        assert_ne!(result, image);
        for index in 0..mask.len() {
            if mask[index] == 0 {
                assert_eq!(
                    &result[index * 4..index * 4 + 4],
                    &image[index * 4..index * 4 + 4]
                );
            }
            assert_eq!(result[index * 4 + 3], image[index * 4 + 3]);
        }
        assert_eq!(
            repair(
                &mut session,
                &image,
                &vec![0; mask.len()],
                width,
                height,
                &cancel
            )
            .unwrap(),
            image
        );
        assert!(
            repair(
                &mut session,
                &image,
                &vec![255; mask.len()],
                width,
                height,
                &cancel
            )
            .is_err()
        );
        cancel.store(true, Ordering::Relaxed);
        assert!(matches!(
            repair(&mut session, &image, &mask, width, height, &cancel),
            Err(Halt::Cancelled)
        ));
    }
}
