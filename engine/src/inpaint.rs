// SPDX-License-Identifier: AGPL-3.0-or-later
//! MI-GAN's official uint8 ONNX pipeline, using the same ONNX Runtime as
//! Concat. The model is MIT, including the official weights.

use std::collections::BTreeMap;
use std::ffi::c_char;
use std::sync::{Arc, Mutex, OnceLock};

use ort::{session::Session, value::Tensor};
use serde_json::json;

use crate::{NEXT_HANDLE, Ordering, guarded, input};

type Models = BTreeMap<u64, Arc<Mutex<Session>>>;
static MODELS: OnceLock<Mutex<Models>> = OnceLock::new();
fn models() -> &'static Mutex<Models> {
    MODELS.get_or_init(|| Mutex::new(BTreeMap::new()))
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn nous_inpaint_open(path: *const c_char) -> u64 {
    std::panic::catch_unwind(|| {
        let session = Session::builder()
            .ok()?
            .with_intra_threads(2)
            .ok()?
            .commit_from_file(unsafe { input(path) }.ok()?)
            .ok()?;
        let id = NEXT_HANDLE.fetch_add(1, Ordering::Relaxed);
        models()
            .lock()
            .ok()?
            .insert(id, Arc::new(Mutex::new(session)));
        Some(id)
    })
    .ok()
    .flatten()
    .unwrap_or(0)
}

fn dimensions(width: u32, height: u32) -> Result<(usize, usize, usize), String> {
    let width = width as usize;
    let height = height as usize;
    let count = width.checked_mul(height).ok_or("image is too large")?;
    if width < 2 || height < 2 || width > 8192 || height > 8192 || count > 16_777_216 {
        return Err("inpainting supports images up to 16 megapixels".into());
    }
    Ok((width, height, count))
}

pub(crate) fn repair(
    session: &mut Session,
    rgba: &[u8],
    mask: &[u8],
    width: usize,
    height: usize,
) -> Result<Vec<u8>, String> {
    let count = width * height;
    if !mask.iter().any(|&pixel| pixel != 0) {
        return Ok(rgba.to_vec());
    }
    if !mask.iter().any(|&pixel| pixel == 0) {
        return Err("leave some known background around the selection".into());
    }
    let mut planes = vec![0u8; count * 3];
    for index in 0..count {
        for channel in 0..3 {
            planes[channel * count + index] = rgba[index * 4 + channel];
        }
    }
    let known: Vec<u8> = mask
        .iter()
        .map(|&value| if value == 0 { 255 } else { 0 })
        .collect();
    let image =
        Tensor::from_array(([1usize, 3, height, width], planes)).map_err(|e| e.to_string())?;
    let mask_input =
        Tensor::from_array(([1usize, 1, height, width], known)).map_err(|e| e.to_string())?;
    let output = session
        .run(ort::inputs!["image" => image, "mask" => mask_input])
        .map_err(|e| e.to_string())?;
    let (shape, pixels) = output[0]
        .try_extract_tensor::<u8>()
        .map_err(|e| e.to_string())?;
    if shape.as_ref() != [1, 3, height as i64, width as i64] || pixels.len() != count * 3 {
        return Err("the inpainting model returned an unexpected image shape".into());
    }
    let mut result = rgba.to_vec();
    for index in 0..count {
        let alpha = mask[index] as u32;
        for channel in 0..3 {
            let predicted = pixels[channel * count + index] as u32;
            let original = rgba[index * 4 + channel] as u32;
            result[index * 4 + channel] =
                ((predicted * alpha + original * (255 - alpha) + 127) / 255) as u8;
        }
    }
    Ok(result)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn nous_inpaint_rgba(
    handle: u64,
    rgba: *const u8,
    mask: *const u8,
    width: u32,
    height: u32,
    output: *mut u8,
) -> *mut c_char {
    guarded(|| {
        let (width, height, count) = dimensions(width, height)?;
        if rgba.is_null() || mask.is_null() || output.is_null() {
            return Err("missing image buffer".into());
        }
        let rgba = unsafe { std::slice::from_raw_parts(rgba, count * 4) };
        let mask = unsafe { std::slice::from_raw_parts(mask, count) };
        let model = models()
            .lock()
            .map_err(|_| "model register unavailable")?
            .get(&handle)
            .cloned()
            .ok_or("model is not loaded")?;
        let mut session = model.lock().map_err(|_| "inpainting session unavailable")?;
        let repaired = repair(&mut session, rgba, mask, width, height)?;
        unsafe {
            std::ptr::copy_nonoverlapping(repaired.as_ptr(), output, count * 4);
        }
        Ok(json!({"result":{"width":width,"height":height}}))
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn nous_inpaint_close(handle: u64) {
    if let Ok(mut entries) = models().lock() {
        entries.remove(&handle);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_invalid_buffers_before_reading_memory() {
        assert!(dimensions(0, 100).is_err());
        assert!(dimensions(u32::MAX, u32::MAX).is_err());
        assert!(dimensions(4096, 4096).is_ok());
    }
    #[test]
    fn real_migan_preserves_known_pixels_and_fills_selection() {
        let Some(path) = std::env::var_os("NOUS_MIGAN_MODEL") else {
            return;
        };
        let mut session = Session::builder().unwrap().commit_from_file(path).unwrap();
        let mut image = vec![0u8; 128 * 128 * 4];
        let mut mask = vec![0u8; 128 * 128];
        for y in 0..128 {
            for x in 0..128 {
                let index = y * 128 + x;
                image[index * 4..index * 4 + 4].copy_from_slice(&[80, 160, 210, 255]);
                if (55..73).contains(&x) && (55..73).contains(&y) {
                    image[index * 4..index * 4 + 3].copy_from_slice(&[240, 20, 20]);
                    mask[index] = 255;
                }
            }
        }
        let repaired = repair(&mut session, &image, &mask, 128, 128).unwrap();
        assert_ne!(repaired, image);
        for index in 0..mask.len() {
            if mask[index] == 0 {
                assert_eq!(
                    &repaired[index * 4..index * 4 + 4],
                    &image[index * 4..index * 4 + 4]
                );
            }
            assert_eq!(repaired[index * 4 + 3], 255);
        }
        assert_eq!(
            repair(&mut session, &image, &vec![0; mask.len()], 128, 128).unwrap(),
            image
        );
        assert!(repair(&mut session, &image, &vec![255; mask.len()], 128, 128).is_err());
    }
}
