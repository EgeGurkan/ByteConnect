//! The way between the devices without a server and without anything to set up. The `link` folder has
//! the engine. This loads it, tells it what it needs to know, and takes the connections that come
//! over it. A device ID is all that somebody types.
//!
//! It runs in the process that holds the settings: the app itself, or the service once installed.
use crate::{network_key, server::{Caller, ConnectionMeta, ServerPtr}};
use hbb_common::{
    allow_err,
    anyhow::{anyhow, Context},
    bail,
    config::{option2bool, Config},
    lazy_static, log, rand, timeout, whoami,
    tokio::{
        self,
        io::{AsyncReadExt, AsyncWriteExt},
        net::{TcpListener, TcpStream},
    },
    ResultType, Stream,
};
use serde_json::{json, Value};
use std::{
    ffi::{c_char, CStr, CString},
    net::{Ipv4Addr, SocketAddr, UdpSocket},
    sync::{Mutex, Once},
    time::{Duration, Instant, SystemTime},
};

/// Every room of the LAN bridge has one of the 254 ports after this one, the same on all its devices.
pub const LAN_PORT: u16 = 21300;
/// Where the engine of every device listens on the home network, if the port is free.
pub const PORT: u16 = 21287;
/// For an owner who runs a relay for iroh: its addresses, separated by commas.
const OPTION_RELAYS: &str = "link-relays";
const OPTION_STUN: &str = "link-stun";
/// Set once this device works without a server.
const OPTION_SINCE: &str = "link-since";
/// Longer than the engine tries itself (includes auto-wake from sleep on Connect).
const CONNECT_MS: u64 = 32_000;

type Call = unsafe extern "C" fn(*const c_char) -> *mut c_char;
type Free = unsafe extern "C" fn(*mut c_char);

struct Api {
    start: Call,
    call: Call,
    free: Free,
    _lib: libloading::Library,
}

lazy_static::lazy_static! {
    static ref API: Option<Api> = match load() {
        Ok(a) => Some(a),
        Err(e) => {
            log::error!("the engine between the devices is missing: {e:#}");
            None
        }
    };
    /// Where this process takes connections, and what the engine says at the door.
    static ref DESK: Mutex<(u16, String)> = Default::default();
    static ref ENTRY: Mutex<Option<(Instant, u16, String)>> = Default::default();
}

fn load() -> ResultType<Api> {
    #[cfg(windows)]
    let path = std::env::current_exe()?.with_file_name("bytelink.dll");
    #[cfg(not(windows))]
    let path = "libbytelink.so";
    unsafe {
        let lib = libloading::Library::new(path)?;
        Ok(Api {
            start: *lib.get::<Call>(b"bytelink_start\0")?,
            call: *lib.get::<Call>(b"bytelink_call\0")?,
            free: *lib.get::<Free>(b"bytelink_free\0")?,
            _lib: lib,
        })
    }
}

fn pass(f: impl Fn(&Api) -> Call, v: &Value) -> Value {
    let (Some(api), Ok(text)) = (API.as_ref(), CString::new(v.to_string())) else {
        return json!({ "error": "off" });
    };
    unsafe {
        let reply = f(api)(text.as_ptr());
        if reply.is_null() {
            return json!({ "error": "off" });
        }
        let v = serde_json::from_slice(CStr::from_ptr(reply).to_bytes()).unwrap_or_default();
        (api.free)(reply);
        v
    }
}

static IN_USE: Mutex<Option<(Instant, Duration)>> = Mutex::new(None);

/// Whether somebody works with the window right now, or a call or a file is under way. The window says so
/// again and again, and an update waits meanwhile.
pub fn window_is_in_use() -> bool {
    IN_USE.lock().unwrap().map_or(false, |(at, long)| at.elapsed() < long)
}

/// Asks the engine in this process.
pub fn call(mut v: Value) -> Value {
    if v["op"] == "in-use" {
        let long = Duration::from_millis(v["ms"].as_u64().unwrap_or(0).min(60_000));
        *IN_USE.lock().unwrap() = Some((Instant::now(), long));
        return json!({ "ok": true });
    }
    if v["op"] == "let-in" {
        return let_in(&v);
    }
    if v["op"] == "wake" && v.get("lan_nets").is_none() {
        if let Some(nets) = crate::lan::local_lan_nets() {
            v["lan_nets"] = json!(nets);
        }
    }
    pass(|a| a.call, &v)
}

/// The user lets a device of the call control this one, still lets it, or does not any more (see
/// `let_in.rs`). It can come once "ready" is true.
fn let_in(v: &Value) -> Value {
    let node = v["node"].as_str().unwrap_or_default();
    let Some(key) = v["key"].as_str() else {
        crate::let_in::end(node);
        return json!({ "ok": true });
    };
    crate::let_in::allow(node, key);
    // The door may be closed for everybody else. The engine learns that somebody comes.
    let ready = DESK.lock().unwrap().0 != 0;
    if v["first"] == true && ready && stopped() {
        pass(|a| a.start, &settings(&about_me()));
    }
    json!({ "ok": true, "ready": ready })
}

pub fn call_text(request: &str) -> String {
    call(serde_json::from_str(request).unwrap_or_default()).to_string()
}

/// The files of messages, for the window. The engine may run with more rights than the user, so it gets
/// what is in a file and never its path.
///
/// `{ "do": "put", "to": id, "path": path }` or `{ "do": "get", "id": number, "dir": folder }`.
pub fn file(request: &str) -> String {
    let v: Value = serde_json::from_str(request).unwrap_or_default();
    match if v["do"] == "put" { put_file(&v) } else { get_file(&v) } {
        Ok(v) => v,
        Err(e) => {
            log::error!("the file of a message: {e:#}");
            json!({ "error": "file-not-taken" })
        }
    }
    .to_string()
}

fn at_the_entry(mut v: Value) -> ResultType<(std::net::TcpStream, Value)> {
    const ENTRY: &str = r#"{"op":"entry"}"#;
    #[cfg(any(target_os = "android", target_os = "ios"))]
    let entry = call_text(ENTRY);
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let entry = crate::ipc::link_call(ENTRY)?.unwrap_or_default();
    let entry: Value = serde_json::from_str(&entry)?;
    let port = entry["port"].as_u64().context("The engine is not ready yet")? as u16;
    v["k"] = entry["k"].clone();
    let mut tcp = std::net::TcpStream::connect(("127.0.0.1", port))?;
    tcp.set_read_timeout(Some(Duration::from_secs(40)))?;
    tcp.set_write_timeout(Some(Duration::from_secs(40)))?;
    std::io::Write::write_all(&mut tcp, format!("{v}\n").as_bytes())?;
    let reply = answer_of(&mut tcp)?;
    Ok((tcp, reply))
}

fn answer_of(tcp: &mut std::net::TcpStream) -> ResultType<Value> {
    let (mut line, mut b) = (Vec::new(), [0]);
    while line.len() < 4096 {
        std::io::Read::read_exact(tcp, &mut b)?;
        if b[0] == b'\n' {
            return Ok(serde_json::from_slice(&line)?);
        }
        line.push(b[0]);
    }
    bail!("line too long");
}

fn put_file(v: &Value) -> ResultType<Value> {
    let path = std::path::Path::new(v["path"].as_str().unwrap_or_default());
    if !path.is_file() {
        return Ok(json!({ "error": "file-not-taken" }));
    }
    let mut f = std::fs::File::open(path)?;
    let size = f.metadata()?.len();
    let name: String = path.file_name().unwrap_or_default().to_string_lossy().chars().take(200).collect();
    let mut put = json!({ "to": v["to"], "name": name, "size": size });
    if v["rid"].is_string() {
        put["rid"] = v["rid"].clone();
    }
    let (mut tcp, reply) = at_the_entry(json!({ "put": put }))?;
    if reply["ok"] != true {
        return Ok(reply);
    }
    std::io::copy(&mut std::io::Read::take(&mut f, size), &mut tcp)?;
    answer_of(&mut tcp)
}

/// A name that is not taken yet in this folder.
fn free_name(dir: &std::path::Path, name: &str) -> std::path::PathBuf {
    let (stem, end) = match name.rfind('.') {
        Some(i) if i > 0 => name.split_at(i),
        _ => (name, ""),
    };
    // The names say where the second one came from (`Downloads.kt` does the same).
    let ours = format!("{stem} - ByteConnect");
    let all = [name.to_owned(), format!("{ours}{end}")].into_iter().chain((1..).map(|i| format!("{ours} ({i}){end}")));
    all.map(|n| dir.join(n)).find(|p| !p.exists()).unwrap_or_else(|| dir.join(name))
}

fn get_file(v: &Value) -> ResultType<Value> {
    let dir = std::path::PathBuf::from(v["dir"].as_str().unwrap_or_default());
    if !dir.is_absolute() {
        bail!("no folder");
    }
    std::fs::create_dir_all(&dir)?;
    let (mut tcp, reply) = at_the_entry(json!({ "get": if v["rid"].is_string() { json!({ "rid": v["rid"], "line": v["id"] }) } else { v["id"].clone() } }))?;
    if reply["ok"] != true {
        return Ok(reply);
    }
    let name = reply["name"].as_str().unwrap_or_default();
    // The engine cleans every name. This is only for the case that it does not.
    if name.is_empty() || std::path::Path::new(name).file_name() != Some(std::ffi::OsStr::new(name)) {
        bail!("not a name");
    }
    let half = dir.join(format!("{name}.part"));
    let path = free_name(&dir, name);
    let written = std::fs::File::create(&half).and_then(|mut f| std::io::copy(&mut tcp, &mut f));
    let done = written.and_then(|n| {
        if Some(n) != reply["size"].as_u64() {
            return Err(std::io::ErrorKind::UnexpectedEof.into());
        }
        std::fs::rename(&half, &path)
    });
    if let Err(e) = done {
        std::fs::remove_file(&half).ok();
        return Err(e.into());
    }
    // Windows then asks before it starts a program that came from somebody else.
    #[cfg(windows)]
    std::fs::write(format!("{}:Zone.Identifier", path.display()), "[ZoneTransfer]\r\nZoneId=3\r\n").ok();
    Ok(json!({ "ok": true, "path": path.to_string_lossy() }))
}

/// Asks the engine, whichever process it runs in.
pub async fn ask(v: Value) -> Value {
    #[cfg(any(target_os = "android", target_os = "ios"))]
    return tokio::task::spawn_blocking(move || call(v)).await.unwrap_or_default();
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        let reply = crate::ipc::get_config_async(&format!("link:{v}"), CONNECT_MS).await;
        let text = reply.ok().flatten().unwrap_or_default();
        serde_json::from_str(&text).unwrap_or_default()
    }
}

/// An ID server that the user entered. Without one the devices find each other by themselves.
pub fn has_server() -> bool {
    !crate::using_public_server()
}

fn list(option: &str) -> Vec<String> {
    let text = Config::get_option(option);
    text.split(',').map(|s| s.trim().to_owned()).filter(|s| !s.is_empty()).collect()
}

/// What rarely changes and takes a moment to find out.
fn about_me() -> Value {
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let (user, macs) = (crate::platform::get_active_username(), crate::lan::local_macs());
    #[cfg(any(target_os = "android", target_os = "ios"))]
    let (user, macs) = (String::new(), Vec::<String>::new());
    json!({
        "name": crate::common::hostname(), "user": user, "os": whoami::platform().to_string(), "macs": macs,
        "dir": Config::path("link").to_string_lossy(),
        "file_key": crate::encode64(hbb_common::sodiumoxide::crypto::hash::sha256::hash(
            &[&b"byte-connect link files:"[..], &hbb_common::get_uuid()].concat()).0),
        "lan": LAN_PORT, "relays": list(OPTION_RELAYS), "stun": list(OPTION_STUN),
    })
}

fn stopped() -> bool {
    option2bool("stop-service", &Config::get_option("stop-service"))
}

fn settings(about: &Value) -> Value {
    let stopped = stopped() && !crate::let_in::any();
    let desk = DESK.lock().unwrap().clone();
    let mut v = about.clone();
    if let Some(name) = crate::common::own_device_name() {
        v["name"] = json!(name);
    }
    v["check_ids"] = json!(!Config::get_option(base::config::keys::OPTION_ID_WHITELIST).trim().is_empty());
    v["id"] = json!(Config::get_id());
    v["desk"] = json!(if stopped { 0 } else { desk.0 });
    v["desk_token"] = json!(desk.1);
    v["specs"] = crate::specs::get();
    if let Some(nets) = crate::lan::local_lan_nets() {
        v["lan_nets"] = json!(nets);
    }
    v
}

/// The addresses of this device, which change with the network. Nothing is sent.
fn way_out() -> (Option<std::net::IpAddr>, Vec<(String, Ipv4Addr, u8)>) {
    let to_internet = || {
        let s = UdpSocket::bind("0.0.0.0:0").ok()?;
        s.connect("8.8.8.8:9").ok()?;
        s.local_addr().ok().map(|a| a.ip())
    };
    // With a VPN app the way out always starts at the address of that app, and an ad blocker is one too.
    #[cfg(target_os = "android")]
    let all = crate::lan::own_networks();
    #[cfg(not(target_os = "android"))]
    let all = Vec::new();
    (to_internet(), all)
}

/// Settings from the time when the devices needed a server of their own. With them this device would
/// look for one that is not there any more, and use a key that the others do not have.
fn forget_old_server() {
    if !Config::get_option(OPTION_SINCE).is_empty() {
        return;
    }
    for k in [
        "custom-rendezvous-server", "relay-server", "api-server", "key", "server-addresses",
        network_key::OPTION_NETWORK_KEY, "own-server", "own-server-address", "own-server-backup",
    ] {
        if !Config::get_option(k).is_empty() {
            Config::set_option(k.to_owned(), String::new());
        }
    }
    Config::set_option(OPTION_SINCE.to_owned(), "1".to_owned());
}

/// Notifies the engine synchronously (coalescing rapid burst events so Android's
/// `onAvailable` -> `VALIDATED` sequence never drops the validated signal).
/// Calling this synchronously from a Kotlin worker thread lets Android hold a brief
/// partial WakeLock for the exact duration of the reconnect + DNS note publish.
pub fn notify_network_change_sync() {
    use std::sync::atomic::{AtomicBool, Ordering::SeqCst};
    static RUNNING: AtomicBool = AtomicBool::new(false);
    static PENDING: AtomicBool = AtomicBool::new(false);

    if RUNNING.swap(true, SeqCst) {
        PENDING.store(true, SeqCst);
        return;
    }
    struct Guard<'a>(&'a AtomicBool);
    impl Drop for Guard<'_> {
        fn drop(&mut self) {
            self.0.store(false, SeqCst);
        }
    }
    let _guard = Guard(&RUNNING);

    for _ in 0..3 {
        PENDING.store(false, SeqCst);
        call(json!({ "op": "network" }));
        #[cfg(not(target_os = "ios"))]
        allow_err!(crate::lan::meet_neighbours());
        if !PENDING.swap(false, SeqCst) {
            break;
        }
    }
}

/// Non-blocking wrapper for callers on the main/UI/watchdog threads.
pub fn notify_network_change() {
    std::thread::spawn(notify_network_change_sync);
}

/// Synchronous low-power heartbeat: verifies/recovers relay and refreshes the pkarr DNS note.
pub fn heartbeat_sync() {
    call(json!({ "op": "heartbeat" }));
    #[cfg(not(target_os = "ios"))]
    allow_err!(crate::lan::meet_neighbours());
}

/// Non-blocking periodic heartbeat for Windows/desktop lock-screen watchdogs.
pub fn heartbeat_async() {
    std::thread::spawn(heartbeat_sync);
}

/// Starts the engine and keeps it up to date.
pub fn start() {
    static START: Once = Once::new();
    START.call_once(|| {
        forget_old_server();
        // No server asks for it any more. But settings without it count as empty, and then the
        // installation leaves the ID, the password and the room behind.
        Config::get_key_pair();
        #[cfg(not(target_os = "android"))]
        crate::specs::look();
        // Also on a phone that shares nothing at the moment.
        #[cfg(not(target_os = "ios"))]
        std::thread::spawn(|| allow_err!(crate::lan::start_listening()));
        std::thread::spawn(|| {
            let (mut last, mut about, mut asked) = (Value::Null, Value::Null, Instant::now());
            let (mut out, mut nets, mut looked) = (way_out(), crate::lan::local_lan_nets(), None::<Instant>);
            let mut last_wall = SystemTime::now();
            loop {
                let wall_now = SystemTime::now();
                let slept = wall_now.duration_since(last_wall).unwrap_or(Duration::ZERO) >= Duration::from_secs(15);
                last_wall = wall_now;
                // The hardware addresses come a few seconds after the start.
                let more = cfg!(windows) && about["macs"] == json!([]) && asked.elapsed() > Duration::from_secs(5);
                if about.is_null() || more || slept || asked.elapsed() > Duration::from_secs(30) {
                    (about, asked) = (about_me(), Instant::now());
                }
                let now = settings(&about);
                // Without an ID there is nothing that others could look for.
                if now != last && now["id"].as_str().map_or(false, |i| !i.is_empty()) {
                    let r = pass(|a| a.start, &now);
                    if r["ok"] == true {
                        last = now;
                    } else {
                        log::error!("the engine between the devices did not start: {r}");
                    }
                }
                // Detect route/interface changes (including Wi-Fi reconnects or PC sleep/wake).
                let now_out = way_out();
                let now_nets = crate::lan::local_lan_nets();
                if slept || now_out != out || now_nets != nets {
                    out = now_out;
                    nets = now_nets;
                    looked = None;
                    call(json!({ "op": "network" }));
                }
                if last.is_object() && looked.map_or(true, |t| t.elapsed() > Duration::from_secs(30)) {
                    looked = Some(Instant::now());
                    // Devices on the same network find each other also without the internet.
                    std::thread::spawn(|| allow_err!(crate::lan::meet_neighbours()));
                }
                std::thread::sleep(Duration::from_secs(2));
            }
        });
    });
}

/// A device that comes over the relay has no address that says anything. This one is its own, so
/// that wrong passwords of one device do not lock out another. The range is used by nobody. All devices
/// that this one does not know share one: a new identity costs nothing, and must not buy new tries.
fn stand_in(id: &str) -> SocketAddr {
    let h = hbb_common::sodiumoxide::crypto::hash::sha256::hash(id.as_bytes()).0;
    SocketAddr::from((Ipv4Addr::new(198, 18 + (h[0] & 1), h[1], h[2]), 1))
}

async fn read_line(tcp: &mut TcpStream) -> ResultType<Value> {
    let mut line = Vec::new();
    loop {
        match tcp.read_u8().await? {
            b'\n' => return Ok(serde_json::from_slice(&line)?),
            b => line.push(b),
        }
        if line.len() > 2048 {
            bail!("line too long");
        }
    }
}

/// Takes the connections for remote control that the engine brings. Only this device itself can get
/// to the port, and only the engine knows the token.
pub async fn serve(server: ServerPtr) {
    let listener = loop {
        match TcpListener::bind("127.0.0.1:0").await {
            Ok(l) => break l,
            Err(e) => log::error!("no port for the engine: {e}"),
        }
        hbb_common::sleep(3.).await;
    };
    let token = format!("{:032x}", rand::random::<u128>());
    let port = listener.local_addr().map_or(0, |a| a.port());
    *DESK.lock().unwrap() = (port, token.clone());
    loop {
        let Ok((mut tcp, _)) = listener.accept().await else {
            hbb_common::sleep(0.1).await;
            continue;
        };
        let (server, token) = (server.clone(), token.clone());
        tokio::spawn(async move {
            let Ok(Ok(v)) = timeout(3_000, read_line(&mut tcp)).await else { return };
            if v["k"] != token.as_str() {
                return;
            }
            if let Some(action) = v["power"].as_str() {
                let reply = handle_power_action(action);
                let _ = tcp.write_all(format!("{reply}\n").as_bytes()).await;
                let _ = tcp.flush().await;
                return;
            }
            let text = |k: &str| v[k].as_str().unwrap_or_default().to_owned();
            let (from, friend) = (text("from"), v["friend"] == true);
            let caller = Caller { id: from.clone(), node: text("node"), friend, sure: v["sure"] == true };
            let known_as = if friend { caller.node.as_str() } else { "stranger" };
            let addr = v["at"].as_str().and_then(|a| a.parse().ok()).unwrap_or_else(|| stand_in(known_as));
            let meta = ConnectionMeta { caller: Some(caller), ..Default::default() };
            tcp.set_nodelay(true).ok();
            let local = tcp.local_addr().unwrap_or(Config::get_any_listen_addr(true));
            log::info!("{from} connects, address {addr}");
            allow_err!(
                crate::server::create_tcp_connection(server, Stream::from(tcp, local), addr, true, meta).await
            );
        });
    }
}

/// Executes a verified remote power action (`lock`, `sleep`, `restart`, `shutdown`) on desktop OSes.
/// Replied before sleep/restart/shutdown runs so the remote caller receives confirmation cleanly.
fn handle_power_action(action: &str) -> Value {
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        let _ = action;
        return json!({ "e": "unsupported" });
    }
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        // The same switch as for a restart in a session: Settings > Security > Permissions.
        let key = base::config::keys::OPTION_ENABLE_REMOTE_RESTART;
        if matches!(action, "sleep" | "restart" | "shutdown") && !option2bool(key, &Config::get_option(key)) {
            log::info!("Remote power action refused by the permissions: {action}");
            return json!({ "e": "not-allowed" });
        }
        match action {
            "lock" => {
                log::info!("Remote power action: lock screen");
                std::thread::spawn(|| {
                    std::thread::sleep(Duration::from_millis(100));
                    crate::platform::lock_screen();
                });
                json!({ "ok": true })
            }
            "sleep" => {
                log::info!("Remote power action: sleep");
                std::thread::spawn(|| {
                    std::thread::sleep(Duration::from_millis(250));
                    if let Err(e) = system_shutdown::sleep() {
                        log::error!("Failed to sleep: {e}");
                    }
                });
                json!({ "ok": true })
            }
            "restart" => {
                log::info!("Remote power action: restart");
                std::thread::spawn(|| {
                    std::thread::sleep(Duration::from_millis(250));
                    #[cfg(any(target_os = "windows", target_os = "linux"))]
                    if let Err(e) = system_shutdown::force_reboot() {
                        log::error!("Failed to restart: {e}");
                    }
                    #[cfg(target_os = "macos")]
                    if let Err(e) = system_shutdown::reboot() {
                        log::error!("Failed to restart: {e}");
                    }
                });
                json!({ "ok": true })
            }
            "shutdown" => {
                log::info!("Remote power action: shutdown");
                std::thread::spawn(|| {
                    std::thread::sleep(Duration::from_millis(250));
                    #[cfg(any(target_os = "windows", target_os = "linux"))]
                    if let Err(e) = system_shutdown::force_shutdown() {
                        log::error!("Failed to shut down: {e}");
                    }
                    #[cfg(target_os = "macos")]
                    if let Err(e) = system_shutdown::shutdown() {
                        log::error!("Failed to shut down: {e}");
                    }
                });
                json!({ "ok": true })
            }
            _ => json!({ "e": "invalid" }),
        }
    }
}

async fn entry(fresh: bool) -> ResultType<(u16, String)> {
    if let Some((at, port, k)) = ENTRY.lock().unwrap().clone().filter(|e| !fresh && e.0.elapsed() < Duration::from_secs(20)) {
        let _ = at;
        return Ok((port, k));
    }
    let v = ask(json!({ "op": "entry" })).await;
    let port = v["port"].as_u64().context("The engine is not ready yet")? as u16;
    let k = v["k"].as_str().unwrap_or_default().to_owned();
    *ENTRY.lock().unwrap() = Some((Instant::now(), port, k.clone()));
    Ok((port, k))
}

/// A connection to the device with this ID, wherever it is. Returns the stream, whether the two
/// devices talk directly, and the ID as the other device writes it.
pub async fn connect(id: &str) -> ResultType<(Stream, bool, String)> {
    let mut tcp = None;
    // The engine may have started again since the last time.
    for fresh in [false, true] {
        let (port, k) = entry(fresh).await?;
        if let Ok(Ok(t)) = timeout(1_000, TcpStream::connect(("127.0.0.1", port))).await {
            tcp = Some((t, k));
            break;
        }
    }
    let (mut tcp, k) = tcp.ok_or_else(|| anyhow!("The engine is not ready yet"))?;
    tcp.set_nodelay(true).ok();
    tcp.write_all(format!("{}\n", json!({ "k": k, "to": id })).as_bytes()).await?;
    let v = timeout(CONNECT_MS, read_line(&mut tcp)).await.context("Remote desktop is offline")??;
    if v["ok"] != true {
        match v["e"].as_str().unwrap_or_default() {
            "not-sharing" => bail!("not-sharing"),
            "self" => bail!("this-device"),
            _ => bail!("Remote desktop is offline"),
        }
    }
    let local = tcp.local_addr()?;
    let exact = v["id"].as_str().unwrap_or(id).to_owned();
    Ok((Stream::from(tcp, local), v["direct"] == true, exact))
}

/// Waits for a direct way to this device, which may be found while the session already runs.
pub async fn becomes_direct(id: &str) -> bool {
    for _ in 0..20 {
        hbb_common::sleep(2.).await;
        if ask(json!({ "op": "way", "id": id })).await["direct"] == true {
            return true;
        }
    }
    false
}

/// A session with this device began, so from now on the two know each other: they may exchange messages
/// and invitations, and wake each other up. That puts nobody into a list.
pub fn paired(id: String, name: String, os: String) {
    if id.is_empty() || hbb_common::is_ip_str(&id) || hbb_common::is_domain_port_str(&id) {
        return;
    }
    tokio::spawn(async move { ask(json!({ "op": "paired", "id": id, "name": name, "os": os })).await });
}

/// The same on the controlled device, where the engine runs in this process.
pub fn paired_with(caller: &Caller, name: String, os: String) {
    let v = json!({ "op": "paired", "id": caller.id, "node": caller.node, "name": name, "os": os });
    std::thread::spawn(move || call(v));
}

/// Which of these devices answer right now.
pub async fn online(ids: &[String]) -> (Vec<String>, Vec<String>) {
    let v = ask(json!({ "op": "online", "ids": ids })).await;
    let on: Vec<String> = serde_json::from_value(v["online"].clone()).unwrap_or_default();
    let (on, off) = ids.iter().cloned().partition(|i| on.contains(i));
    (on, off)
}

/// Whether this device may take the ID: an error for the user, or nothing.
pub async fn claim(id: &str) -> &'static str {
    match ask(json!({ "op": "claim", "id": id })).await["taken"].as_str() {
        Some("online") => "Not available",
        // It belonged to another machine, or to this one before Windows was installed again.
        Some(_) => "id-of-another",
        None => "",
    }
}

/// For the tests that change the server options, which all tests share.
#[cfg(test)]
pub static SERVER_OPTIONS: std::sync::Mutex<()> = std::sync::Mutex::new(());

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_second_file_does_not_replace_the_first() {
        let dir = std::env::temp_dir().join(format!("bc-names-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut names = vec![];
        for _ in 0..3 {
            let p = free_name(&dir, "a.b.txt");
            std::fs::write(&p, "x").unwrap();
            names.push(p.file_name().unwrap().to_string_lossy().into_owned());
        }
        assert_eq!(names, ["a.b.txt", "a.b - ByteConnect.txt", "a.b - ByteConnect (1).txt"]);
        assert_eq!(free_name(&dir, ".env"), dir.join(".env"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn every_device_has_an_address_of_its_own() {
        let (a, b) = (stand_in("office-pc"), stand_in("telefon"));
        assert_ne!(a.ip(), b.ip());
        assert_eq!(a, stand_in("office-pc"));
        for x in [a, b] {
            let std::net::IpAddr::V4(ip) = x.ip() else { panic!() };
            assert!(ip.octets()[0] == 198 && (18..20).contains(&ip.octets()[1]) && !network_key::is_private_address(x.ip()));
        }
    }

    #[test]
    fn a_missing_engine_is_an_error_and_no_crash() {
        assert_eq!(call(json!({ "op": "status" }))["error"], "off");
        assert_eq!(call_text("nonsense"), r#"{"error":"off"}"#);
    }

    #[test]
    fn the_engine_learns_what_it_needs() {
        let v = settings(&json!({ "name": "pc" }));
        // The name that the user gave this device comes first.
        let name = crate::common::own_device_name().unwrap_or_else(|| "pc".to_owned());
        assert_eq!((v["name"].as_str(), v["check_ids"].as_bool()), (Some(name.as_str()), Some(false)));
        assert!(v["id"].is_string() && v["desk"].is_number());
    }

    #[test]
    fn the_settings_of_an_old_server_go_once() {
        let _options = SERVER_OPTIONS.lock().unwrap_or_else(|e| e.into_inner());
        let set = |k: &str, v: &str| Config::set_option(k.to_owned(), v.to_owned());
        for k in ["custom-rendezvous-server", "relay-server", "api-server", "network-key"] {
            set(k, "10.0.0.9");
        }
        set(OPTION_SINCE, "");
        set("approve-mode", "password");
        forget_old_server();
        assert!(!has_server() && Config::get_option("network-key").is_empty() && Config::get_option("api-server").is_empty());
        assert_eq!(Config::get_option("approve-mode"), "password");
        // Whoever enters one afterwards keeps it.
        set("relay-server", "10.0.0.9");
        forget_old_server();
        assert_eq!(Config::get_option("relay-server"), "10.0.0.9");
        for k in ["relay-server", "approve-mode"] {
            set(k, "");
        }
    }

    #[tokio::test]
    async fn a_line_is_read_and_nothing_after_it() {
        let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let mut a = TcpStream::connect(l.local_addr().unwrap()).await.unwrap();
        let (mut b, _) = l.accept().await.unwrap();
        a.write_all(b"{\"ok\":true}\nrest").await.unwrap();
        assert_eq!(read_line(&mut b).await.unwrap()["ok"], true);
        let mut rest = [0; 4];
        b.read_exact(&mut rest).await.unwrap();
        assert_eq!(&rest, b"rest");
        a.write_all(&[b'x'; 3000]).await.unwrap();
        assert!(read_line(&mut b).await.is_err());
    }
}
