//! The LAN bridge: the devices of a room see each other as if they were on one local network, also
//! while nobody is connected to anybody. A device joins with the name and the password of the room,
//! or asks with the ID of a member. The members keep the room among themselves (`link/src/room.rs`).
//! A device can be in several rooms at once.
//!
//! `ByteConnectLan` (the `lan` folder) runs the network. Windows allows a virtual adapter only to an
//! administrator, so the installed service starts it directly, and the unpacked app asks once.
//!
//! A room gives nobody control of a device. That still needs the network key and the password.
use hbb_common::{
    bail,
    config::{option2bool, Config},
    log, rand, ResultType,
};
use serde_json::{json, Value};
use std::{
    sync::{Mutex, Once},
    time::Duration,
};

/// On unless the user turns it off. A device without a room does nothing.
pub const OPTION_LAN_BRIDGE: &str = "enable-lan-bridge";

/// What the window asks for. Runs in the process that holds the settings.
pub fn call(request: &str) -> String {
    let mut v: Value = serde_json::from_str(request).unwrap_or_default();
    let what = v["op"].take();
    #[cfg(windows)]
    match what.as_str() {
        Some("fw-list") => return crate::platform::windows::list_lan_firewall_apps().to_string(),
        Some("fw-add") => {
            let path = v["path"].as_str().unwrap_or_default();
            return crate::platform::windows::add_lan_firewall_app(path).to_string();
        }
        Some("fw-remove") => {
            let rule = v["rule"].as_str().unwrap_or_default();
            return crate::platform::windows::remove_lan_firewall_app(rule).to_string();
        }
        _ => {}
    }
    v["op"] = json!("room");
    v["do"] = what.clone();
    let mut reply = crate::link::call(v);
    if what == "status" && reply["error"].is_null() {
        #[cfg(windows)]
        let network = worker::status();
        #[cfg(not(windows))]
        let network = json!({});
        reply["network"] = network;
    }
    reply.to_string()
}

pub struct Settings {
    /// Changes when the network has to start again.
    #[allow(dead_code)]
    id: String,
    pub json: String,
}

fn make(v: &Value) -> Option<Settings> {
    // Whoever comes later finds the way in by itself, so a new member interrupts nothing.
    let id = |r: &Value| {
        let text = |k: &str| r[k].as_str().filter(|v| !v.is_empty());
        Some(format!("{} {} {}", text("network")?, text("secret")?, text("ip")?))
    };
    let ids: Option<Vec<String>> = v["rooms"].as_array().filter(|r| !r.is_empty())?.iter().map(id).collect();
    Some(Settings { id: ids?.join("\n"), json: v.to_string() })
}

/// `None` while the bridge is off or no room of this device is on.
pub fn settings() -> Option<Settings> {
    let on = |k: &str| option2bool(k, &Config::get_option(k));
    if on("stop-service") && cfg!(windows) || !on(OPTION_LAN_BRIDGE) {
        return None;
    }
    make(&crate::link::call(json!({ "op": "room-settings" })))
}

#[cfg(windows)]
pub use worker::{allow, is_busy, start};

#[cfg(windows)]
mod worker {
    use super::*;
    use hbb_common::{anyhow::anyhow, tokio};
    use std::{
        io::{BufRead, Write},
        os::windows::process::CommandExt,
        path::PathBuf,
        sync::mpsc,
        time::Instant,
    };

    pub const PIPE_PREFIX: &str = "byteconnect-lan-";
    const CREATE_NO_WINDOW: u32 = 0x08000000;
    const RETRY: Duration = Duration::from_secs(10);
    /// How long the network may take to come up, with the administrator question.
    const PATIENCE: Duration = Duration::from_secs(90);
    /// Byte delta over a 2-second tick that indicates an active LAN game or file transfer (vs idle keepalives).
    const ACTIVE_TRAFFIC_DELTA_BYTES: u64 = 16 * 1024;
    /// How long after active LAN traffic the updater waits before restarting the service.
    const BUSY_HOLD: Duration = Duration::from_secs(30);

    hbb_common::lazy_static::lazy_static! {
        static ref ALLOWED: Mutex<Option<Instant>> = Default::default();
        /// The state in one word, and the last line of `ByteConnectLan`.
        static ref STATUS: Mutex<(&'static str, String)> = Mutex::new(("off", String::new()));
        static ref LAST_ACTIVE_TRAFFIC: Mutex<Option<Instant>> = Default::default();
    }

    pub fn is_busy() -> bool {
        LAST_ACTIVE_TRAFFIC
            .lock()
            .unwrap()
            .map_or(false, |t| t.elapsed() < BUSY_HOLD)
    }

    pub(super) fn note_traffic(prev_bytes: &mut Option<u64>, now_bytes: u64) {
        if let Some(prev) = *prev_bytes {
            if now_bytes.saturating_sub(prev) >= ACTIVE_TRAFFIC_DELTA_BYTES {
                *LAST_ACTIVE_TRAFFIC.lock().unwrap() = Some(Instant::now());
            }
        }
        *prev_bytes = Some(now_bytes);
    }

    pub fn status() -> Value {
        let s = STATUS.lock().unwrap();
        json!({ "state": s.0, "detail": serde_json::from_str::<Value>(&s.1).unwrap_or_default() })
    }

    fn set(state: &'static str, line: &str) {
        *STATUS.lock().unwrap() = (state, line.to_owned());
    }

    /// The user pressed the button, so the administrator question may appear in the next moments.
    pub fn allow() {
        *ALLOWED.lock().unwrap() = Some(Instant::now());
    }

    fn allowed() -> bool {
        ALLOWED.lock().unwrap().map_or(false, |t| t.elapsed() < Duration::from_secs(20))
    }

    pub fn program() -> ResultType<PathBuf> {
        let exe = std::env::current_exe()?.with_file_name("ByteConnectLan.exe");
        if !exe.is_file() {
            bail!("ByteConnectLan.exe is missing");
        }
        Ok(exe)
    }

    struct Running {
        id: String,
        since: Instant,
        /// Takes new settings. Dropping it ends the network.
        input: tokio::sync::mpsc::UnboundedSender<String>,
        lines: mpsc::Receiver<String>,
        /// Completes once `ByteConnectLan.exe` has exited and torn down its adapter.
        done: std::thread::JoinHandle<()>,
    }

    enum How {
        /// This process has the rights.
        Child,
        /// The helper of the app that already got them at the start.
        Portable,
        /// Windows asks the user.
        Ask,
    }

    fn how() -> Option<How> {
        if crate::platform::is_root() || crate::platform::is_elevated(None).unwrap_or(false) {
            Some(How::Child)
        } else if crate::portable_service::client::running() {
            Some(How::Portable)
        } else {
            let yes = allowed();
            *ALLOWED.lock().unwrap() = None;
            yes.then_some(How::Ask)
        }
    }

    fn launch(s: Settings, how: How) -> Running {
        let (tx, lines) = mpsc::channel();
        let (input, settings) = tokio::sync::mpsc::unbounded_channel();
        input.send(s.json).ok();
        let done = std::thread::spawn(move || {
            let done = match how {
                How::Child => as_child(settings, &tx),
                _ => over_pipe(how, settings, &tx),
            };
            if let Err(e) = done {
                log::error!("LAN bridge: {e:#}");
                tx.send(json!({ "running": false, "error": e.to_string() }).to_string()).ok();
            }
        });
        Running { id: s.id, since: Instant::now(), input, lines, done }
    }

    fn as_child(mut settings: tokio::sync::mpsc::UnboundedReceiver<String>, tx: &mpsc::Sender<String>) -> ResultType<()> {
        use std::process::{Command, Stdio};
        let mut child = Command::new(program()?)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()?;
        let mut input = child.stdin.take().ok_or(anyhow!("no input"))?;
        let output = child.stdout.take().ok_or(anyhow!("no output"))?;
        // It takes the adapter down and ends when its input closes.
        std::thread::spawn(move || {
            while let Some(json) = settings.blocking_recv() {
                if input.write_all(format!("{json}\n").as_bytes()).and_then(|_| input.flush()).is_err() {
                    break;
                }
            }
        });
        for line in std::io::BufReader::new(output).lines() {
            if tx.send(line?).is_err() {
                break;
            }
        }
        for _ in 0..80 {
            if child.try_wait()?.is_some() {
                return Ok(());
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        child.kill()?;
        child.wait()?;
        Ok(())
    }

    /// Only this user, administrators and Windows itself can open the pipe. It carries the secret.
    fn create_pipe(name: &str) -> ResultType<tokio::net::windows::named_pipe::NamedPipeServer> {
        use windows::{
            core::w,
            Win32::{
                Foundation::{LocalFree, HLOCAL},
                Security::{
                    Authorization::{ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1},
                    PSECURITY_DESCRIPTOR, SECURITY_ATTRIBUTES,
                },
            },
        };
        let mut descriptor = PSECURITY_DESCRIPTOR::default();
        unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                w!("D:P(A;;GA;;;OW)(A;;GA;;;BA)(A;;GA;;;SY)"),
                SDDL_REVISION_1,
                &mut descriptor,
                None,
            )?;
            let mut attributes = SECURITY_ATTRIBUTES {
                nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as _,
                lpSecurityDescriptor: descriptor.0,
                bInheritHandle: false.into(),
            };
            let pipe = tokio::net::windows::named_pipe::ServerOptions::new()
                .first_pipe_instance(true)
                .max_instances(1)
                .create_with_security_attributes_raw(
                    format!(r"\\.\pipe\{name}"),
                    &mut attributes as *mut _ as *mut _,
                );
            LocalFree(Some(HLOCAL(descriptor.0)));
            Ok(pipe?)
        }
    }

    #[tokio::main(flavor = "current_thread")]
    async fn over_pipe(
        how: How,
        mut settings: tokio::sync::mpsc::UnboundedReceiver<String>,
        tx: &mpsc::Sender<String>,
    ) -> ResultType<()> {
        use tokio::io::{AsyncBufReadExt, AsyncWriteExt};
        let exe = program()?;
        let name = format!("{PIPE_PREFIX}{:032x}", rand::random::<u128>());
        let pipe = create_pipe(&name)?;
        match how {
            How::Portable => crate::portable_service::client::start_lan_bridge(&name)?,
            _ => {
                let arg = format!("--pipe {name}");
                let asked = tokio::task::spawn_blocking(move || crate::platform::run_uac(&exe.to_string_lossy(), &arg));
                if !asked.await?? {
                    bail!("permission");
                }
            }
        }
        tokio::time::timeout(Duration::from_secs(20), pipe.connect()).await??;
        let (read, mut write) = tokio::io::split(pipe);
        let mut lines = tokio::io::BufReader::new(read).lines();
        loop {
            tokio::select! {
                json = settings.recv() => match json {
                    Some(json) => {
                        write.write_all(format!("{json}\n").as_bytes()).await?;
                        write.flush().await?;
                    }
                    None => return Ok(()),
                },
                line = lines.next_line() => match line? {
                    Some(line) => if tx.send(line).is_err() { return Ok(()) },
                    None => return Ok(()),
                },
            }
        }
    }

    /// See `lan/src/share.ps1`.
    fn left_shared() -> bool {
        let machine = winreg::RegKey::predef(winreg::enums::HKEY_LOCAL_MACHINE);
        machine.open_subkey(r"SOFTWARE\ByteConnect").and_then(|k| k.get_value::<String, _>("Sharing")).is_ok()
    }

    fn run() {
        let mut current: Option<Running> = None;
        let mut exiting: Option<std::thread::JoinHandle<()>> = None;
        let mut not_before = Instant::now();
        let mut tidied = false;
        let mut prev_bytes: Option<u64> = None;
        loop {
            std::thread::sleep(Duration::from_secs(1));
            if let Some(handle) = exiting.take() {
                if handle.is_finished() {
                    let _ = handle.join();
                } else {
                    exiting = Some(handle);
                }
            }
            let want = settings();
            if let Some(r) = &mut current {
                let mut gone = want.is_none();
                if let Some(w) = want.as_ref().filter(|w| w.id != r.id) {
                    // Another secret or room: the same program goes on with it, and does not touch the
                    // rooms that stay.
                    r.id = w.id.clone();
                    r.since = Instant::now();
                    gone = r.input.send(w.json.clone()).is_err();
                }
                loop {
                    match r.lines.try_recv() {
                        Ok(line) => {
                            let v: Value = serde_json::from_str(&line).unwrap_or_default();
                            if v["running"] == true {
                                if let Some(bytes) = v["bytes"].as_u64() {
                                    note_traffic(&mut prev_bytes, bytes);
                                }
                                set("on", &line);
                            } else if v["error"] == "permission" {
                                set("permission", "");
                                gone = true;
                            } else if v["error"].as_str().map_or(false, |e| !e.is_empty()) {
                                set("error", &line);
                                gone = true;
                            } else if r.since.elapsed() > PATIENCE {
                                gone = true;
                            }
                        }
                        Err(mpsc::TryRecvError::Empty) => break,
                        Err(mpsc::TryRecvError::Disconnected) => {
                            gone = true;
                            break;
                        }
                    }
                }
                if gone {
                    if let Some(old) = current.take() {
                        drop(old.input);
                        drop(old.lines);
                        exiting = Some(old.done);
                    }
                    prev_bytes = None;
                    not_before = Instant::now() + if want.is_some() { RETRY } else { Duration::from_secs(2) };
                }
            }
            match want {
                None => {
                    set("off", "");
                    // An earlier run ended without putting the sharing settings back. This one does.
                    if current.is_none() && exiting.is_none() && !tidied {
                        tidied = true;
                        if let Some(h) = how().filter(|_| left_shared()) {
                            let none = Settings { id: String::new(), json: json!({ "rooms": [] }).to_string() };
                            current = Some(launch(none, h));
                            std::thread::sleep(Duration::from_secs(3));
                        }
                    }
                }
                Some(w) if current.is_none() && exiting.is_none() => {
                    let ask = allowed();
                    if Instant::now() < not_before && !ask {
                        continue;
                    }
                    match how() {
                        Some(h) => {
                            set("starting", "");
                            current = Some(launch(w, h));
                        }
                        None => set("permission", ""),
                    }
                }
                _ => {}
            }
        }
    }

    pub fn start() {
        static START: Once = Once::new();
        START.call_once(|| {
            std::thread::spawn(run);
        });
    }

    /// In the helper that runs with administrator rights.
    pub fn serve_pipe(name: &str) -> ResultType<()> {
        let id = name.strip_prefix(PIPE_PREFIX).unwrap_or_default();
        if id.len() != 32 || !id.chars().all(|c| c.is_ascii_hexdigit()) {
            bail!("bad pipe name");
        }
        std::process::Command::new(program()?)
            .args(["--pipe", name])
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()?;
        Ok(())
    }
}

#[cfg(windows)]
pub use worker::serve_pipe;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_another_network_starts_the_bridge_again() {
        let room = json!({ "network": "bc-1", "secret": "s", "ip": "10.201.1.2/24", "peers": ["192.168.1.7:21301"] });
        let v = json!({ "rooms": [room] });
        let s = make(&v).unwrap();
        assert_eq!(serde_json::from_str::<Value>(&s.json).unwrap(), v);
        let mut other = v.clone();
        other["rooms"][0]["peers"] = json!(["192.168.1.7:21301", "tcp:127.0.0.1:5000"]);
        assert_eq!(make(&other).unwrap().id, s.id);
        other["rooms"][0]["secret"] = json!("t");
        assert_ne!(make(&other).unwrap().id, s.id);
        assert_ne!(make(&json!({ "rooms": [room, other["rooms"][0]] })).unwrap().id, s.id);
        for k in ["network", "secret", "ip"] {
            let mut r = v.clone();
            r["rooms"][0][k] = Value::Null;
            assert!(make(&r).is_none(), "{k}");
        }
        assert!(make(&Value::Null).is_none() && make(&json!({ "rooms": [] })).is_none());
    }

    #[test]
    fn without_the_engine_nothing_runs() {
        assert!(settings().is_none());
        assert!(serde_json::from_str::<Value>(&call(r#"{"op":"status"}"#)).unwrap()["error"].is_string());
    }

    #[cfg(windows)]
    #[test]
    fn the_helper_starts_nothing_for_a_made_up_name() {
        for bad in ["", "x", "byteconnect-lan-", "byteconnect-lan-../../x", "byteconnect-lan-1 --evil"] {
            assert!(serve_pipe(bad).is_err());
        }
    }

    #[cfg(windows)]
    #[test]
    fn idle_room_is_not_busy_but_active_traffic_marks_busy() {
        let mut prev = None;
        worker::note_traffic(&mut prev, 10_000);
        // Idle keepalive traffic (< 16 KB) does not mark the bridge busy.
        worker::note_traffic(&mut prev, 12_000);
        assert!(!is_busy());
        // Active transfer (>= 16 KB delta) marks the bridge busy.
        worker::note_traffic(&mut prev, 40_000);
        assert!(is_busy());
    }
}
