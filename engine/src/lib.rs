// SPDX-License-Identifier: AGPL-3.0-or-later
//! A C ABI over the full Concat API for the Swift shell. The same document
//! and commands power manual edits, AI trials, rendering and export.

use std::collections::{BTreeMap, VecDeque};
use std::ffi::{CStr, CString, c_char, c_void};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use concat_api::{Api, Reply, Request, Response};
use serde_json::{Value, json};

mod api_extensions;
mod cutout;
mod quality;
mod refine;
mod erase;
mod inpaint;
mod lama;
mod storage;
mod view;

pub use api_extensions::contract_schema;

/// A platform voice writes one WAV synchronously on a Rust job thread.
/// Swift schedules AVSpeechSynthesizer on its own required queue.
#[unsafe(no_mangle)]
pub extern "C" fn nous_engine_set_system_voice(
    callback: Option<unsafe extern "C" fn(
        *const c_char,
        *const c_char,
        f32,
        unsafe extern "C" fn(*const c_void) -> i32,
        *const c_void,
    ) -> i32>,
) {
    if let Some(callback) = callback {
        concat_speech::tts::set_system_voice(Box::new(move |text, path, speed, cancel| {
            let text = CString::new(text).map_err(|e| e.to_string())?;
            let path =
                CString::new(path.to_string_lossy().as_bytes()).map_err(|e| e.to_string())?;
            unsafe extern "C" fn cancelled(context: *const c_void) -> i32 {
                let flag = unsafe { &*context.cast::<AtomicBool>() };
                i32::from(flag.load(Ordering::Relaxed))
            }
            match unsafe {
                callback(text.as_ptr(), path.as_ptr(), speed, cancelled, (cancel as *const AtomicBool).cast())
            } {
                0 => Ok(()),
                _ => Err("The device's voice could not finish this narration".into()),
            }
        }));
    }
}

struct Engine {
    api: Mutex<Api>,
    events: Arc<Mutex<VecDeque<Value>>>,
    extensions: api_extensions::Extensions,
    closed: AtomicBool,
}

type Engines = BTreeMap<u64, Arc<Engine>>;
static ENGINES: OnceLock<Mutex<Engines>> = OnceLock::new();
static NEXT_HANDLE: AtomicU64 = AtomicU64::new(1);

fn engines() -> &'static Mutex<Engines> {
    ENGINES.get_or_init(|| Mutex::new(BTreeMap::new()))
}

fn error(message: impl ToString) -> Value {
    json!({"error":{"code":"failed","message":message.to_string()}})
}

fn engine(handle: u64) -> Result<Arc<Engine>, String> {
    engines()
        .lock()
        .map_err(|_| "engine register unavailable")?
        .get(&handle)
        .cloned()
        .ok_or_else(|| "engine has been closed".into())
}

fn owned(value: Value) -> *mut c_char {
    // serde_json escapes embedded NULs, so CString cannot reject this JSON.
    CString::new(value.to_string())
        .expect("JSON string")
        .into_raw()
}

unsafe fn input<'a>(value: *const c_char) -> Result<&'a str, String> {
    if value.is_null() {
        return Err("missing UTF-8 input".into());
    }
    unsafe { CStr::from_ptr(value) }
        .to_str()
        .map_err(|_| "invalid UTF-8 input".into())
}

fn guarded(work: impl FnOnce() -> Result<Value, String>) -> *mut c_char {
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(work));
    owned(match result {
        Ok(Ok(value)) => value,
        Ok(Err(message)) => error(message),
        Err(_) => error("the engine stopped after an internal failure"),
    })
}

/// Opens an isolated engine rooted in the application's own storage.
/// Returns zero when startup fails. Never changes process environment variables.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn nous_engine_open(directory: *const c_char) -> u64 {
    std::panic::catch_unwind(|| {
        let storage = PathBuf::from(unsafe { input(directory) }.ok()?);
        std::fs::create_dir_all(&storage).ok()?;
        let storage = storage.canonicalize().ok()?;
        let events = Arc::new(Mutex::new(VecDeque::new()));
        let sink = Arc::clone(&events);
        let dirs = storage::app_dirs(&storage).ok()?;
        let mut api = Api::with_dirs(
            dirs.clone(),
            Arc::new(move |event| {
                if let (Ok(value), Ok(mut queue)) = (serde_json::to_value(event), sink.lock()) {
                    // Polling drains this queue. Progress is replaceable, terminal
                    // events are retained so a suspended UI can finish its task.
                    let name = value["event"].as_str().unwrap_or_default();
                    if name.ends_with(".progress") {
                        queue.retain(|previous: &Value| {
                            previous["event"] != value["event"] || previous["job"] != value["job"]
                        });
                    }
                    queue.push_back(value);
                }
            }),
        );
        api.restrict_writes_to(vec![storage.clone()]);
        api.add_capability("nous-cut-ios");
        let extensions = api_extensions::Extensions::new(storage, dirs, Arc::clone(&events));
        let handle = NEXT_HANDLE.fetch_add(1, Ordering::Relaxed);
        engines().lock().ok()?.insert(
            handle,
            Arc::new(Engine {
                api: Mutex::new(api),
                events,
                extensions,
                closed: AtomicBool::new(false),
            }),
        );
        Some(handle)
    })
    .ok()
    .flatten()
    .unwrap_or(0)
}

/// Dispatches the upstream request verbatim. A view additionally includes the
/// lossless document, which the app stores with its trial and undo history.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn nous_engine_call(handle: u64, request: *const c_char) -> *mut c_char {
    guarded(|| {
        let value: Value =
            serde_json::from_str(unsafe { input(request)? }).map_err(|e| e.to_string())?;
        let engine = engine(handle)?;
        let mut api = engine
            .api
            .lock()
            .map_err(|_| "engine session unavailable")?;
        if engine.closed.load(Ordering::Acquire) {
            return Err("engine has been closed".into());
        }
        if let Some(response) = engine.extensions.dispatch(&mut api, &value) {
            return Ok(response);
        }
        let request: Request = serde_json::from_value(value).map_err(|e| e.to_string())?;
        let closing_project = match &request {
            Request::ProjectClose { path, .. } => Some(std::fs::canonicalize(path).unwrap_or_else(|_| PathBuf::from(path))),
            _ => None,
        };
        let response = api.dispatch(request);
        if matches!(&response, Response::Result(_)) {
            if let Some(project) = closing_project {
                engine.extensions.close_project(&project);
            }
        }
        match response {
            Response::Result(Reply::View(editor)) => {
                let document = editor.document()?;
                let mut result = view::reply(&editor, &document);
                result["result"]["document"] = editor.project;
                Ok(result)
            }
            response => serde_json::to_value(response).map_err(|e| e.to_string()),
        }
    })
}

/// Drains progress and terminal events without calling back into Swift from a
/// Rust worker thread. Serialisation belongs to the caller's engine queue.
#[unsafe(no_mangle)]
pub extern "C" fn nous_engine_events(handle: u64) -> *mut c_char {
    guarded(|| {
        let engine = engine(handle)?;
        let mut queue = engine
            .events
            .lock()
            .map_err(|_| "event queue unavailable")?;
        Ok(json!({"result": queue.drain(..).collect::<Vec<_>>()}))
    })
}

/// This build's generated request/reply/event contract, including every edit.
#[unsafe(no_mangle)]
pub extern "C" fn nous_engine_schema() -> *mut c_char {
    guarded(|| Ok(json!({"result":contract_schema()})))
}

/// Cancels running work before dropping the session and releasing project locks.
#[unsafe(no_mangle)]
pub extern "C" fn nous_engine_close(handle: u64) {
    let _ = std::panic::catch_unwind(|| {
        let removed = engines()
            .lock()
            .ok()
            .and_then(|mut entries| entries.remove(&handle));
        if let Some(engine) = removed {
            engine.closed.store(true, Ordering::Release);
            if let Ok(mut api) = engine.api.lock() {
                engine.extensions.finish();
                api.finish();
            }
        }
    });
}

/// Releases exactly one string returned by this library.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn nous_engine_string_free(value: *mut c_char) {
    if !value.is_null() {
        drop(unsafe { CString::from_raw(value) });
    }
}
