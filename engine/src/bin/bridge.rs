// SPDX-License-Identifier: AGPL-3.0-or-later
//! Line-delimited JSON harness for exercising the exact C ABI from Node.
use std::collections::BTreeSet;
use std::ffi::{CStr, CString};
use std::io::{BufRead, Write};

use nous_cut_engine::*;
use serde_json::{Value, json};

fn decode(pointer: *mut std::ffi::c_char) -> Result<Value, String> {
    if pointer.is_null() {
        return Err("The engine returned no response".into());
    }
    let response = unsafe { CStr::from_ptr(pointer) }
        .to_str()
        .map_err(|e| e.to_string())
        .and_then(|text| serde_json::from_str(text).map_err(|e| e.to_string()));
    unsafe {
        nous_engine_string_free(pointer);
    }
    response
}

fn main() {
    let mut handles = BTreeSet::new();
    let mut stdout = std::io::stdout().lock();
    for line in std::io::stdin().lock().lines() {
        let response = (|| -> Result<Value, String> {
            let value: Value = serde_json::from_str(&line.map_err(|e| e.to_string())?)
                .map_err(|e| e.to_string())?;
            let handle = value["handle"].as_u64().unwrap_or(0);
            match value["operation"].as_str() {
                Some("open") => {
                    let root = CString::new(value["root"].as_str().ok_or("Missing root")?)
                        .map_err(|e| e.to_string())?;
                    let handle = unsafe { nous_engine_open(root.as_ptr()) };
                    if handle == 0 {
                        return Err("Could not open the engine".into());
                    }
                    handles.insert(handle);
                    Ok(json!({"handle":handle}))
                }
                Some("call") => {
                    let request =
                        CString::new(value["request"].to_string()).map_err(|e| e.to_string())?;
                    decode(unsafe { nous_engine_call(handle, request.as_ptr()) })
                }
                Some("events") => decode(nous_engine_events(handle)),
                Some("schema") => decode(nous_engine_schema()),
                Some("close") => {
                    nous_engine_close(handle);
                    handles.remove(&handle);
                    Ok(json!({"result":{}}))
                }
                _ => Err("Unknown harness operation".into()),
            }
        })()
        .unwrap_or_else(|message| json!({"error":{"code":"failed","message":message}}));
        if writeln!(stdout, "{response}")
            .and_then(|_| stdout.flush())
            .is_err()
        {
            break;
        }
    }
    for handle in handles {
        nous_engine_close(handle);
    }
}
