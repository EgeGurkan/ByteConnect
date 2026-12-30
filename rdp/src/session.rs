//! One session with a remote computer: what the app asks for goes in, pictures and news come out.
use crate::clip::Clip;
use base64::{engine::general_purpose::STANDARD, Engine};
use ironrdp_cfg::AudioMode;
use ironrdp_client::{
    config::{ClipboardType, ConfigBuilder, Destination},
    output_channel::output_channel,
    rdp::{AutoReconnectDecision, RdpClient, RdpInputEvent, RdpInputSender, RdpOutputEvent},
};
use ironrdp_connector::{ConnectorError, ConnectorErrorKind};
use ironrdp_input::{Database, MouseButton, MousePosition, Operation, Scancode, WheelRotations};
use ironrdp_pdu::{
    gcc::KeyboardType,
    rdp::{capability_sets::MajorPlatformType, client_info::PerformanceFlags},
};
use serde_json::{json, Value};
use std::{
    collections::VecDeque,
    net::TcpListener as StdTcpListener,
    path::PathBuf,
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::Duration,
};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::watch;

pub type Tell = Arc<dyn Fn(Value) + Send + Sync>;

/// How often a session that broke is taken up again without the password. After that the app tries it with a
/// new session.
const TRIES: u32 = 3;

/// 8192 x 8192, the most that RDP allows for one screen.
const MOST_PIXELS: usize = 1 << 26;

/// The picture as the app draws it: blue, green, red, alpha.
#[derive(Default)]
pub struct Picture {
    pub width: u16,
    pub height: u16,
    pub pixels: Vec<u8>,
    pub new: bool,
}

pub struct Session {
    sender: RdpInputSender,
    keys: Mutex<Database>,
    pub clip: Clip,
    pub picture: Arc<Mutex<Picture>>,
    news: Arc<Mutex<VecDeque<Value>>>,
    tx_bytes: Arc<AtomicU64>,
    rx_bytes: Arc<AtomicU64>,
    stop_meter: watch::Sender<bool>,
}

impl Picture {
    fn put(&mut self, from: &[u32], width: u16, height: u16, left: usize, top: usize, w: usize) {
        // Nobody has such a screen, and it would take all of the memory.
        if width as usize * height as usize > MOST_PIXELS {
            return;
        }
        if (self.width, self.height) != (width, height) {
            (self.width, self.height) = (width, height);
            self.pixels = vec![0; width as usize * height as usize * 4];
            self.pixels.chunks_exact_mut(4).for_each(|p| p[3] = 255);
        }
        let line = width as usize * 4;
        for (row, colors) in from.chunks_exact(w.max(1)).enumerate() {
            let at = (top + row) * line + left * 4;
            let Some(out) = self.pixels.get_mut(at..at + w * 4) else { return };
            for (o, c) in out.chunks_exact_mut(4).zip(colors) {
                o.copy_from_slice(&(c | 0xff00_0000).to_le_bytes());
            }
        }
        self.new = true;
    }
}

/// `COMPANY\name`, `name@company.com` and `name` as people type them.
pub fn split_user(user: &str) -> (Option<String>, String) {
    match user.trim().split_once('\\') {
        Some((d, u)) if !d.is_empty() => (Some(d.to_owned()), u.to_owned()),
        Some((_, u)) => (None, u.to_owned()),
        None => (None, user.trim().to_owned()),
    }
}

/// The address of a computer, with a port or without one.
pub fn address(text: &str) -> Option<(String, u16)> {
    let t = text.trim();
    if t.is_empty() || t.chars().any(|c| c.is_whitespace() || c.is_control() || "/\\?#@".contains(c)) {
        return None;
    }
    if let Some(rest) = t.strip_prefix('[') {
        let (host, port) = rest.split_once(']')?;
        let port = if port.is_empty() { 3389 } else { port.strip_prefix(':')?.parse().ok()? };
        return host.parse::<std::net::Ipv6Addr>().ok().map(|_| (host.to_owned(), port));
    }
    match t.matches(':').count() {
        0 => Some((t.to_owned(), 3389)),
        1 => {
            let (host, port) = t.split_once(':')?;
            (!host.is_empty()).then_some((host.to_owned(), port.parse().ok().filter(|p| *p != 0)?))
        }
        _ => t.parse::<std::net::Ipv6Addr>().ok().map(|_| (t.to_owned(), 3389)),
    }
}

fn reason_text(all: &str, kind: Option<&ConnectorErrorKind>) -> &'static str {
    let low = all.to_lowercase();
    let has = |words: &[&str]| words.iter().any(|w| low.contains(w));
    match kind {
        Some(ConnectorErrorKind::AccessDenied) => "denied",
        Some(ConnectorErrorKind::Credssp(_)) => "wrong-password",
        Some(ConnectorErrorKind::Negotiation(_)) => "not-supported",
        _ if has(&["logon", "credssp", "wrong password"]) => "wrong-password",
        _ if has(&["resolve", "lookup", "no such host", "dns", "failed to lookup", "unknown host"]) => "no-address",
        // The way opens and closes at once: the computer or the VPN is about to start.
        _ if has(&["not enough bytes", "unexpected eof", "unexpected end", "connection reset", "connection aborted", "broken pipe"]) => "lost",
        _ if has(&["timed out", "timeout", "refused", "unreachable", "tcp connect", "connect"]) => "unreachable",
        _ => "failed",
    }
}

/// What to say to the user, and what exactly happened.
fn reason(e: &ConnectorError) -> (&'static str, String) {
    let mut all = e.to_string();
    let mut next = std::error::Error::source(e);
    while let Some(s) = next {
        all += &format!(": {s}");
        next = s.source();
    }
    let what = reason_text(&all, Some(e.kind()));
    (what, all)
}

async fn pump_counted(
    mut reader: tokio::net::tcp::OwnedReadHalf,
    mut writer: tokio::net::tcp::OwnedWriteHalf,
    counter: Arc<AtomicU64>,
    mut stop: watch::Receiver<bool>,
) {
    let mut buf = [0u8; 16 * 1024];
    loop {
        let n = tokio::select! {
            _ = stop.changed() => break,
            res = reader.read(&mut buf) => match res {
                Ok(0) | Err(_) => break,
                Ok(n) => n,
            },
        };
        counter.fetch_add(n as u64, Ordering::Relaxed);
        if writer.write_all(&buf[..n]).await.is_err() {
            break;
        }
    }
    let _ = writer.shutdown().await;
}

/// Spawns a local loopback byte-counting relay so `tx_bytes` and `rx_bytes` reflect real wire traffic
/// without changing the TLS/CredSSP destination hostname.
fn start_traffic_meter(
    host: String,
    port: u16,
    tx: Arc<AtomicU64>,
    rx: Arc<AtomicU64>,
    last_err: Arc<Mutex<Option<String>>>,
    stop_rx: watch::Receiver<bool>,
) -> Option<u16> {
    let std_listener = StdTcpListener::bind("127.0.0.1:0").ok()?;
    let local_port = std_listener.local_addr().ok()?.port();
    std_listener.set_nonblocking(true).ok()?;
    crate::runtime().spawn(async move {
        let Ok(listener) = TcpListener::from_std(std_listener) else { return };
        let mut stop = stop_rx;
        loop {
            let client_sock = tokio::select! {
                _ = stop.changed() => break,
                res = listener.accept() => match res {
                    Ok((s, _)) => s,
                    Err(_) => break,
                },
            };
            let _ = client_sock.set_nodelay(true);
            let h = host.clone();
            let tx_c = tx.clone();
            let rx_c = rx.clone();
            let err_c = last_err.clone();
            let mut conn_stop = stop.clone();
            tokio::spawn(async move {
                let target = if h.contains(':') && !h.starts_with('[') {
                    format!("[{h}]:{port}")
                } else {
                    format!("{h}:{port}")
                };
                let upstream = tokio::select! {
                    _ = conn_stop.changed() => return,
                    res = tokio::time::timeout(Duration::from_secs(15), TcpStream::connect(&target)) => res,
                };
                let server_sock = match upstream {
                    Ok(Ok(s)) => {
                        *err_c.lock().unwrap() = None;
                        s
                    }
                    Ok(Err(e)) => {
                        *err_c.lock().unwrap() = Some(format!("TCP connect: {e}"));
                        return;
                    }
                    Err(_) => {
                        *err_c.lock().unwrap() = Some("TCP connect timed out".to_owned());
                        return;
                    }
                };
                let _ = server_sock.set_nodelay(true);
                let (cr, cw) = client_sock.into_split();
                let (sr, sw) = server_sock.into_split();
                let up = pump_counted(cr, sw, tx_c, conn_stop.clone());
                let down = pump_counted(sr, cw, rx_c, conn_stop);
                tokio::join!(up, down);
            });
        }
    });
    Some(local_port)
}

impl Session {
    pub fn open(v: &Value, news_there: impl Fn() + Send + Sync + 'static) -> Result<Self, String> {
        let text = |k: &str| v[k].as_str().unwrap_or_default().to_owned();
        let num = |k: &str, or: u64| v[k].as_u64().unwrap_or(or);
        let (host, port) = address(&text("host")).ok_or("bad-address")?;
        let (domain, user) = split_user(&text("user"));
        if user.is_empty() {
            return Err("no-user".into());
        }
        let news: Arc<Mutex<VecDeque<Value>>> = Default::default();
        let news_there = Arc::new(news_there);
        let tell: Tell = {
            let (news, there) = (news.clone(), news_there.clone());
            Arc::new(move |v| {
                {
                    let mut n = news.lock().unwrap();
                    // Only the last one of these counts. So a remote computer that sends them without end
                    // neither fills the memory nor keeps the end of the session from being told.
                    if ["files-progress", "files", "text", "pointer", "pointer-at", "note", "net"].iter().any(|e| v["e"] == *e) {
                        n.retain(|o| o["e"] != v["e"]);
                    }
                    if n.len() >= 500 {
                        n.pop_front();
                    }
                    n.push_back(v);
                }
                there();
            })
        };
        let clip = Clip::new(v["text"] == true, v["files"] == true, tell.clone());

        // The remote computer takes even widths only.
        let size = |k: &str, or| (num(k, or).clamp(200, 8192) & !1) as u16;
        let tx_bytes = Arc::new(AtomicU64::new(0));
        let rx_bytes = Arc::new(AtomicU64::new(0));
        let meter_err: Arc<Mutex<Option<String>>> = Default::default();
        let (stop_meter, stop_meter_rx) = watch::channel(false);
        let local_port = start_traffic_meter(
            host.clone(),
            port,
            tx_bytes.clone(),
            rx_bytes.clone(),
            meter_err.clone(),
            stop_meter_rx,
        );

        let platform = if cfg!(windows) { MajorPlatformType::WINDOWS } else { MajorPlatformType::ANDROID };
        let mut b = ConfigBuilder::new()
            .with_destination(Destination::from_parts(host, port))
            .with_username(user)
            .with_password(text("password"))
            .with_client_build(22631)
            .with_client_dir("C:\\Windows\\System32\\mstscax.dll")
            .with_client_name("ByteConnect")
            .with_platform(platform)
            .with_keyboard_type(KeyboardType::IBM_ENHANCED)
            .with_keyboard_functional_keys_count(12)
            .with_keyboard_layout(num("layout", 0) as u32)
            .with_desktop_width(size("width", 1280))
            .with_desktop_height(size("height", 800))
            .with_desktop_scale_factor(num("scale", 100).clamp(100, 500) as u32)
            .with_autologon(true)
            .with_server_pointer(true)
            .with_pointer_software_rendering(false)
            .with_connection_timeout(Duration::from_secs(30))
            .with_clipboard(if clip.text || clip.files { ClipboardType::Enable } else { ClipboardType::Disable })
            // Windows makes up its own certificate, which nobody signed, so asking about it helps nobody. The
            // password itself never goes out: the sign-in only proves that both sides know it.
            .with_certificate_validation(ironrdp_tls::CertificateValidation::DangerouslyAcceptInvalidCertificate)
            // Without it Windows paints its screen piece by piece, which everybody can watch.
            .with_graphics_pipeline(true);
        #[cfg(target_os = "android")]
        {
            b = b.with_h264_decoder(Some(crate::h264::factory()));
        }
        if let Some(local_port) = local_port {
            b = b.with_initial_tcp_destination(Destination::from_parts("127.0.0.1", local_port));
        }
        if let Some(d) = domain {
            b = b.with_domain(d);
        }
        // As a new Windows has it: whole windows move, not only their frames.
        let mut look = PerformanceFlags::ENABLE_FONT_SMOOTHING | PerformanceFlags::ENABLE_DESKTOP_COMPOSITION;
        // A black desktop instead of the picture, for a slow connection.
        if v["plain"] == true {
            look |= PerformanceFlags::DISABLE_WALLPAPER;
        }
        let here = v["speaker"] == "here";
        b = b
            .with_performance_flags(look)
            .with_audio_mode(match v["speaker"].as_str() {
                Some("here") => AudioMode::RedirectToClient,
                Some("there") => AudioMode::PlayOnServer,
                _ => AudioMode::Disabled,
            })
            // Windows starts the sound only for somebody who can also share devices. None is shared.
            .with_rdpdr(here)
            .with_audio_capture(v["microphone"] == "here");
        let config = b.build().map_err(|e| format!("{e:#}"))?;

        let (output, mut events) = output_channel(64);
        let mut client = RdpClient::new(config, output).with_auto_reconnect(TRIES).with_desktop_updates();
        if clip.text || clip.files {
            client = client.with_cliprdr_backend_factory(Box::new(clip.clone()));
        }
        let sender = client.input_sender();
        clip.connect(sender.clone());
        let picture: Arc<Mutex<Picture>> = Default::default();
        crate::runtime();
        // It stays on one thread, and its steps are too big for a usual one.
        std::thread::Builder::new()
            .name("rdp".into())
            .stack_size(8 << 20)
            .spawn(move || {
                if let Ok(rt) = tokio::runtime::Builder::new_current_thread().enable_all().build() {
                    rt.block_on(client.run());
                }
            })
            .map_err(|e| e.to_string())?;
        let (pic, clip2, meter_err2, stop_meter2) =
            (picture.clone(), clip.clone(), meter_err.clone(), stop_meter.clone());
        crate::runtime().spawn(async move {
            while let Some(e) = events.recv().await {
                match e {
                    RdpOutputEvent::Connected => tell(json!({ "e": "connected" })),
                    RdpOutputEvent::LoginComplete => tell(json!({ "e": "login" })),
                    RdpOutputEvent::Image { buffer, width, height } => {
                        pic.lock().unwrap().put(&buffer, width.get(), height.get(), 0, 0, width.get() as usize);
                        news_there();
                    }
                    RdpOutputEvent::DesktopUpdate(u) => {
                        let (buffer, width, height, r) = u.into_parts();
                        pic.lock().unwrap().put(&buffer, width.get(), height.get(), r.left as usize, r.top as usize, (r.right - r.left) as usize + 1);
                        news_there();
                    }
                    RdpOutputEvent::PointerDefault => tell(json!({ "e": "pointer", "kind": "default" })),
                    RdpOutputEvent::PointerHidden => tell(json!({ "e": "pointer", "kind": "none" })),
                    RdpOutputEvent::PointerPosition { x, y } => tell(json!({ "e": "pointer-at", "x": x, "y": y })),
                    RdpOutputEvent::PointerBitmap(p) => tell(json!({
                        "e": "pointer", "kind": "picture", "w": p.width, "h": p.height, "x": p.hotspot_x, "y": p.hotspot_y, "rgba": STANDARD.encode(&p.bitmap_data),
                    })),
                    RdpOutputEvent::AutoReconnecting { attempt, response, .. } => {
                        clip2.stop_fetch();
                        tell(json!({ "e": "again", "attempt": attempt }));
                        response.send(AutoReconnectDecision::Continue).ok();
                    }
                    RdpOutputEvent::AutoReconnected => tell(json!({ "e": "connected" })),
                    RdpOutputEvent::NetworkCharacteristics { base_rtt_ms, bandwidth_kbps, average_rtt_ms } => {
                        tell(json!({
                            "e": "net",
                            "rtt": average_rtt_ms,
                            "base": base_rtt_ms,
                            "kbps": bandwidth_kbps,
                        }));
                    }
                    RdpOutputEvent::LogonError(i) => tell(json!({ "e": "note", "text": format!("{i:?}") })),
                    RdpOutputEvent::ConnectionFailure(e) => {
                        let (why, detail) = if let Some(err) = meter_err2.lock().unwrap().take() {
                            (reason_text(&err, None), err)
                        } else {
                            reason(&e)
                        };
                        tell(json!({ "e": "closed", "why": why, "detail": detail }));
                        break;
                    }
                    RdpOutputEvent::Terminated(r) => {
                        tell(match r {
                            Ok(r) => json!({ "e": "closed", "why": "ended", "detail": r.description() }),
                            Err(e) => json!({ "e": "closed", "why": "lost", "detail": e.to_string() }),
                        });
                        break;
                    }
                    _ => {}
                }
            }
            let _ = stop_meter2.send(true);
            clip2.stop_fetch();
        });
        Ok(Self { sender, keys: Default::default(), clip, picture, news, tx_bytes, rx_bytes, stop_meter })
    }

    pub fn traffic(&self) -> (u64, u64) {
        (self.tx_bytes.load(Ordering::Relaxed), self.rx_bytes.load(Ordering::Relaxed))
    }

    /// Everything that happened since the last time.
    pub fn news(&self) -> Vec<Value> {
        self.news.lock().unwrap().drain(..).collect()
    }

    /// Keys, the mouse and typed text, in the order in which they happened.
    pub fn input(&self, all: &Value) {
        let mut ops = vec![];
        for e in all.as_array().into_iter().flatten() {
            let n = |i: usize| e[i].as_i64().unwrap_or(0);
            match e[0].as_str().unwrap_or_default() {
                "m" => ops.push(Operation::MouseMove(MousePosition { x: n(1).clamp(0, 65535) as u16, y: n(2).clamp(0, 65535) as u16 })),
                "b" => {
                    let Some(b) = MouseButton::from_idx(n(1).clamp(0, 99) as usize) else { continue };
                    ops.push(if e[2] == true { Operation::MouseButtonPressed(b) } else { Operation::MouseButtonReleased(b) });
                }
                "w" => ops.push(Operation::WheelRotations(WheelRotations { is_vertical: e[2] != false, rotation_units: n(1).clamp(-255, 255) as i16 })),
                "k" => {
                    let k = Scancode::from_u16(n(1).clamp(0, 65535) as u16);
                    ops.push(if e[2] == true { Operation::KeyPressed(k) } else { Operation::KeyReleased(k) });
                }
                "u" => {
                    for c in e[1].as_str().unwrap_or_default().chars() {
                        ops.extend([Operation::UnicodeKeyPressed(c), Operation::UnicodeKeyReleased(c)]);
                    }
                }
                _ => {}
            }
        }
        let events = self.keys.lock().unwrap().apply(ops);
        self.send(events);
    }

    /// The window lost the keyboard: nothing stays pressed over there.
    pub fn release(&self) {
        let events = self.keys.lock().unwrap().release_all();
        self.send(events);
    }

    /// Which lock keys are on here.
    pub fn locks(&self, scroll: bool, num: bool, caps: bool) {
        self.send(smallvec::smallvec![ironrdp_input::synchronize_event(scroll, num, caps, false)]);
    }

    fn send(&self, events: smallvec::SmallVec<[ironrdp_pdu::input::fast_path::FastPathInputEvent; 2]>) {
        if !events.is_empty() {
            self.sender.try_send(RdpInputEvent::FastPath(events)).ok();
        }
    }

    pub fn resize(&self, width: u64, height: u64, scale: u64) {
        let side = |n: u64| (n.clamp(200, 8192) & !1) as u16;
        self.sender.try_send(RdpInputEvent::Resize { width: side(width), height: side(height), scale_factor: scale.clamp(100, 500) as u32, physical_size: None }).ok();
    }

    pub fn put_files(&self, v: &Value) -> bool {
        self.clip.put_files(v.as_array().into_iter().flatten().filter_map(|p| p.as_str().map(PathBuf::from)).collect())
    }

    pub fn close(&self) {
        let _ = self.stop_meter.send(true);
        self.release();
        self.clip.stop_fetch();
        self.sender.request_close();
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.sender.request_close();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_as_people_type_them() {
        for (t, want) in [
            ("pc-042", Some(("pc-042", 3389))), (" 10.20.30.40 ", Some(("10.20.30.40", 3389))), ("pc.firma.local:3390", Some(("pc.firma.local", 3390))),
            ("[fe80::1]:3391", Some(("fe80::1", 3391))), ("::1", Some(("::1", 3389))),
            ("", None), ("a b", None), ("http://x", None), ("x:0", None), ("x:99999", None), (":3389", None), ("u@x", None), ("[x]:1", None),
        ] {
            assert_eq!(address(t), want.map(|(h, p)| (h.to_owned(), p)), "{t}");
        }
    }

    #[test]
    fn accounts_as_people_type_them() {
        assert_eq!(split_user(r"FIRMA\ali"), (Some("FIRMA".into()), "ali".into()));
        assert_eq!(split_user("ali@firma.com"), (None, "ali@firma.com".into()));
        assert_eq!(split_user(r"\ali"), (None, "ali".into()));
        assert_eq!(split_user(" ali "), (None, "ali".into()));
    }

    #[test]
    fn a_part_of_the_picture_lands_where_it_belongs() {
        let mut p = Picture::default();
        p.put(&[0x112233; 12], 4, 3, 0, 0, 4);
        p.put(&[0xaabbcc, 0x010203], 4, 3, 1, 2, 2);
        assert_eq!(p.pixels.len(), 48);
        assert_eq!(p.pixels[..4], [0x33, 0x22, 0x11, 255]);
        assert_eq!(p.pixels[(2 * 4 + 1) * 4..][..8], [0xcc, 0xbb, 0xaa, 255, 3, 2, 1, 255]);
        // One that does not fit is left out.
        p.put(&[0; 4], 4, 3, 0, 3, 4);
        assert_eq!(p.pixels.len(), 48);
        p.put(&[0; 4], 65535, 65535, 0, 0, 4);
        assert_eq!(p.pixels.len(), 48);
    }
}