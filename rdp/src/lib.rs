//! Remote Desktop (RDP) sessions for computers that do not have Byte Connect, such as the one at work
//! behind a VPN. IronRDP speaks the protocol. The app asks with JSON and fetches the picture as pixels.
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    ffi::{c_char, CStr, CString},
    panic::{catch_unwind, AssertUnwindSafe},
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, AtomicI32, Ordering::SeqCst},
        Arc, Mutex, OnceLock,
    },
};

mod clip;
#[cfg(windows)]
mod grab;
#[cfg(target_os = "android")]
mod h264;
mod session;
#[cfg(test)]
mod tests;

use session::Session;

/// Tells the app that a session has news. It comes from another thread and only once until the app looked.
type Knock = extern "C" fn(i32);

struct Open {
    session: Session,
    told: Arc<AtomicBool>,
    /// Empty once the app closed the session. Its window may be gone a moment later.
    knock: Arc<Mutex<Option<Knock>>>,
}

static SESSIONS: Mutex<Option<HashMap<i32, Arc<Open>>>> = Mutex::new(None);
static LAST: AtomicI32 = AtomicI32::new(0);

pub(crate) fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        // Where Android keeps the certificates that it trusts.
        #[cfg(target_os = "android")]
        for dir in ["/apex/com.android.conscrypt/cacerts", "/system/etc/security/cacerts"] {
            if std::env::var_os("SSL_CERT_DIR").is_none() && std::path::Path::new(dir).is_dir() {
                std::env::set_var("SSL_CERT_DIR", dir);
            }
        }
        tokio::runtime::Builder::new_multi_thread().worker_threads(3).enable_all().build().expect("runtime")
    })
}

/// A key from the hook of Windows.
#[cfg(windows)]
pub(crate) fn key(id: i32, code: u16, down: bool) {
    if let Some(o) = get(id) {
        o.session.input(&json!([["k", code, down]]));
    }
}

fn get(id: i32) -> Option<Arc<Open>> {
    SESSIONS.lock().unwrap().as_ref()?.get(&id).cloned()
}

fn call(v: &Value, knock: Option<Knock>) -> Value {
    let op = v["op"].as_str().unwrap_or_default();
    if op == "open" {
        let id = LAST.fetch_add(1, SeqCst) + 1;
        let told = Arc::new(AtomicBool::new(false));
        let knock = Arc::new(Mutex::new(knock));
        let (t, door) = (told.clone(), knock.clone());
        let there = move || {
            let door = door.lock().unwrap();
            if let Some(k) = door.filter(|_| !t.swap(true, SeqCst)) {
                k(id);
            }
        };
        return match Session::open(v, there) {
            Ok(session) => {
                SESSIONS.lock().unwrap().get_or_insert_with(HashMap::new).insert(id, Arc::new(Open { session, told, knock }));
                json!({ "ok": true, "id": id })
            }
            Err(e) => json!({ "error": e }),
        };
    }
    #[cfg(windows)]
    match op {
        "seal" => return json!({ "ok": true, "text": secret::seal(v["text"].as_str().unwrap_or_default()) }),
        // Which keyboard Windows uses in this moment.
        "layout" => return json!({ "ok": true, "layout": grab::layout() }),
        "unseal" => return json!({ "ok": true, "text": secret::unseal(v["text"].as_str().unwrap_or_default()) }),
        _ => {}
    }
    let id = v["id"].as_i64().unwrap_or(0) as i32;
    let Some(o) = get(id) else { return json!({ "error": "closed" }) };
    let s = &o.session;
    let ok = match op {
        "news" => {
            // What comes from now on is worth another knock.
            o.told.store(false, SeqCst);
            let p = s.picture.lock().unwrap();
            return json!({ "ok": true, "news": s.news(), "width": p.width, "height": p.height, "picture": p.new });
        }
        "stats" => {
            let (tx, rx) = s.traffic();
            return json!({ "ok": true, "tx": tx, "rx": rx });
        }
        "input" => {
            s.input(&v["events"]);
            true
        }
        "release" => {
            s.release();
            true
        }
        // The keys that Windows would keep for itself, while the window of the session has the keyboard.
        #[cfg(windows)]
        "grab" => {
            grab::set(if v["on"] == true { id } else { 0 }, id);
            true
        }
        "locks" => {
            s.locks(v["scroll"] == true, v["num"] == true, v["caps"] == true);
            true
        }
        "resize" => {
            s.resize(v["width"].as_u64().unwrap_or(0), v["height"].as_u64().unwrap_or(0), v["scale"].as_u64().unwrap_or(100));
            true
        }
        "put-text" => s.clip.put_text(v["text"].as_str().unwrap_or_default().to_owned()),
        "put-files" => s.put_files(&v["paths"]),
        "fetch-files" => s.clip.fetch(PathBuf::from(v["dir"].as_str().unwrap_or_default())),
        "stop-files" => {
            s.clip.stop_fetch();
            true
        }
        "close" => {
            *o.knock.lock().unwrap() = None;
            #[cfg(windows)]
            grab::set(0, id);
            s.close();
            SESSIONS.lock().unwrap().as_mut().and_then(|a| a.remove(&id));
            true
        }
        _ => return json!({ "error": "unknown" }),
    };
    json!({ "ok": ok })
}

/// Takes JSON and gives JSON. The answer goes back with `byterdp_free`.
///
/// # Safety
/// `request` is null or a text that ends with a zero.
#[no_mangle]
pub unsafe extern "C" fn byterdp_call(request: *const c_char, knock: Option<Knock>) -> *mut c_char {
    let answer = catch_unwind(AssertUnwindSafe(|| {
        if request.is_null() {
            return json!({ "error": "bad" });
        }
        let v = serde_json::from_slice(unsafe { CStr::from_ptr(request) }.to_bytes()).unwrap_or_default();
        call(&v, knock)
    }));
    CString::new(answer.unwrap_or_else(|_| json!({ "error": "failed" })).to_string()).unwrap_or_default().into_raw()
}

/// # Safety
/// `text` is null or came from `byterdp_call`, and goes back once.
#[no_mangle]
pub unsafe extern "C" fn byterdp_free(text: *mut c_char) {
    if !text.is_null() {
        drop(unsafe { CString::from_raw(text) });
    }
}

/// Copies the picture as BGRA. Returns its size in bytes, or 0 when it does not fit or there is none.
///
/// # Safety
/// `to` has room for `room` bytes.
#[no_mangle]
pub unsafe extern "C" fn byterdp_picture(id: i32, to: *mut u8, room: usize) -> usize {
    let Some(o) = get(id).filter(|_| !to.is_null()) else { return 0 };
    let Ok(mut p) = o.session.picture.lock() else { return 0 };
    let n = p.pixels.len();
    if n == 0 || n > room {
        return 0;
    }
    unsafe { std::ptr::copy_nonoverlapping(p.pixels.as_ptr(), to, n) };
    p.new = false;
    n
}

/// The sound library asks Android for the devices, and needs to know the app for that.
#[cfg(target_os = "android")]
#[no_mangle]
pub extern "system" fn Java_com_carriez_flutter_1hbb_RdpSound_init(env: jni::JNIEnv, _: jni::objects::JClass, app: jni::objects::JObject) {
    static ONCE: std::sync::Once = std::sync::Once::new();
    ONCE.call_once(|| {
        if let (Ok(vm), Ok(app)) = (env.get_java_vm(), env.new_global_ref(app)) {
            // It has to stay valid as long as the app runs.
            let app = std::mem::ManuallyDrop::new(app);
            unsafe { ndk_context::initialize_android_context(vm.get_java_vm_pointer() as _, app.as_raw() as _) };
        }
    });
}

/// The sound library looks for this function in the C library of Windows. Here that one is built in.
#[cfg(all(windows, target_feature = "crt-static"))]
mod built_in {
    extern "C" {
        fn floor(x: f64) -> f64;
    }
    #[used]
    #[no_mangle]
    pub static __imp_floor: unsafe extern "C" fn(f64) -> f64 = floor;
}

/// Windows encrypts a password so that only this user on this computer can read it.
#[cfg(windows)]
mod secret {
    use base64::{engine::general_purpose::STANDARD, Engine};
    use windows_sys::Win32::{Foundation::LocalFree, Security::Cryptography::*};

    fn turn(b: &[u8], seal: bool) -> Option<Vec<u8>> {
        let from = CRYPT_INTEGER_BLOB { cbData: b.len() as u32, pbData: b.as_ptr() as *mut u8 };
        let mut to = CRYPT_INTEGER_BLOB { cbData: 0, pbData: std::ptr::null_mut() };
        let null = std::ptr::null();
        unsafe {
            let ok = if seal {
                CryptProtectData(&from, null as _, null as _, null as _, null as _, CRYPTPROTECT_UI_FORBIDDEN, &mut to)
            } else {
                CryptUnprotectData(&from, std::ptr::null_mut(), null as _, null as _, null as _, CRYPTPROTECT_UI_FORBIDDEN, &mut to)
            };
            if ok == 0 {
                return None;
            }
            let out = std::slice::from_raw_parts(to.pbData, to.cbData as usize).to_vec();
            LocalFree(to.pbData as _);
            Some(out)
        }
    }

    pub fn seal(text: &str) -> String {
        turn(text.as_bytes(), true).map(|b| STANDARD.encode(b)).unwrap_or_default()
    }

    pub fn unseal(text: &str) -> String {
        STANDARD.decode(text).ok().and_then(|b| turn(&b, false)).and_then(|b| String::from_utf8(b).ok()).unwrap_or_default()
    }

    #[test]
    fn a_password_opens_only_whole() {
        let s = seal("gizli ş");
        assert!(!s.contains("gizli") && unseal(&s) == "gizli ş");
        assert_eq!((unseal("AAAA"), unseal(&s[..s.len() - 8])), (String::new(), String::new()));
    }
}