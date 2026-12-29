//! The way between the devices of Byte Connect, without a server and without anything to set up. The
//! app loads this library and talks to it in JSON (see `client/src/link.rs`).
pub mod book;
pub mod calls;
pub mod engine;
pub mod files;
pub mod keys;
pub mod nearest;
pub mod punch;
pub mod room;
pub mod rooms;
pub mod wake;
pub mod wire;

#[cfg(target_os = "android")]
mod android;

use engine::{Engine, Settings};
use serde_json::{json, Value};
use std::{
    ffi::{c_char, CStr, CString},
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{Arc, OnceLock, RwLock},
};

fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| tokio::runtime::Builder::new_multi_thread().worker_threads(3).enable_all().build().expect("runtime"))
}

fn engine() -> &'static RwLock<Option<Arc<Engine>>> {
    static E: OnceLock<RwLock<Option<Arc<Engine>>>> = OnceLock::new();
    E.get_or_init(Default::default)
}

/// Starts the engine, or gives it new settings.
fn start(settings: Settings) -> Value {
    static ONE: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let running = engine().read().unwrap().clone();
    let done = runtime().block_on(async {
        match running {
            Some(e) => e.update(settings).await,
            None => {
                let e = Engine::start(settings).await?;
                *engine().write().unwrap() = Some(e);
                Ok(())
            }
        }
    });
    match done {
        Ok(()) => json!({ "ok": true }),
        Err(e) => json!({ "error": format!("{e:#}") }),
    }
}

fn answer(request: *const c_char, f: impl FnOnce(&str) -> Value) -> *mut c_char {
    // The app owns the text for as long as the call takes.
    let text = if request.is_null() { "" } else { unsafe { CStr::from_ptr(request) }.to_str().unwrap_or_default() };
    let v = catch_unwind(AssertUnwindSafe(|| f(text))).unwrap_or_else(|_| json!({ "error": "Failed" }));
    CString::new(v.to_string()).unwrap_or_default().into_raw()
}

#[no_mangle]
pub extern "C" fn bytelink_start(settings: *const c_char) -> *mut c_char {
    answer(settings, |t| match serde_json::from_str(t) {
        Ok(s) => start(s),
        Err(e) => json!({ "error": e.to_string() }),
    })
}

#[no_mangle]
pub extern "C" fn bytelink_call(request: *const c_char) -> *mut c_char {
    answer(request, |t| {
        let running = engine().read().unwrap().clone();
        match running {
            Some(e) => runtime().block_on(e.call(serde_json::from_str(t).unwrap_or_default())),
            None => json!({ "error": "off" }),
        }
    })
}

/// Gives back a text that one of the other functions returned.
///
/// # Safety
/// `text` comes from this library and is given back once.
#[no_mangle]
pub unsafe extern "C" fn bytelink_free(text: *mut c_char) {
    if !text.is_null() {
        drop(CString::from_raw(text));
    }
}

#[cfg(test)]
mod tests;
