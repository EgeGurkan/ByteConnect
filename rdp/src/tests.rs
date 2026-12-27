//! Whole sessions with a made-up remote computer on this device.
use crate::call;
use ironrdp_cliprdr::{
    backend::{ClipboardMessage, CliprdrBackend, CliprdrBackendFactory},
    pdu::*,
};
use ironrdp_server::{
    BitmapUpdate, CliprdrServerFactory, Credentials, DesktopSize, DisplayContext, DisplayUpdate, KeyboardEvent, MouseEvent, PixelFormat,
    RdpServer, RdpServerDisplay, RdpServerDisplayUpdates, RdpServerInputHandler, ServerEvent, ServerEventSender, ServerResult, TlsIdentityCtx,
};
use serde_json::{json, Value};
use std::{
    num::{NonZeroU16, NonZeroUsize},
    path::PathBuf,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tokio::sync::mpsc::UnboundedSender;

#[derive(Default)]
struct Seen {
    input: Vec<String>,
    text: Option<String>,
    files: Vec<FileDescriptor>,
    piece: Vec<u8>,
    to_client: Option<UnboundedSender<ServerEvent>>,
}

/// The remote computer. Its screen is red, and on its clipboard is what the test puts there.
#[derive(Clone)]
struct There {
    seen: Arc<Mutex<Seen>>,
    file: Arc<Vec<u8>>,
}

impl RdpServerInputHandler for There {
    fn keyboard(&mut self, e: KeyboardEvent) {
        self.seen.lock().unwrap().input.push(format!("{e:?}"));
    }
    fn mouse(&mut self, e: MouseEvent) {
        self.seen.lock().unwrap().input.push(format!("{e:?}"));
    }
}

/// Another shade each time, because what did not change is not sent.
struct Red(u8);

#[async_trait::async_trait]
impl RdpServerDisplayUpdates for Red {
    async fn next_update(&mut self) -> ServerResult<Option<DisplayUpdate>> {
        if self.0 > 0 {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        self.0 = self.0 % 8 + 1;
        let (w, h) = (NonZeroU16::new(800).unwrap(), NonZeroU16::new(600).unwrap());
        let data: Vec<u8> = [0, 0, 255 - self.0, 255].repeat(800 * 600);
        Ok(Some(DisplayUpdate::Bitmap(BitmapUpdate { x: 0, y: 0, width: w, height: h, format: PixelFormat::BgrA32, data: data.into(), stride: NonZeroUsize::new(3200).unwrap() })))
    }
}

#[async_trait::async_trait]
impl RdpServerDisplay for There {
    async fn size(&mut self) -> DesktopSize {
        DesktopSize { width: 800, height: 600 }
    }
    async fn updates(&mut self, _: DisplayContext) -> ServerResult<Box<dyn RdpServerDisplayUpdates>> {
        Ok(Box::new(Red(0)))
    }
}

ironrdp_core::impl_as_any!(TheirClip);
#[derive(Clone)]
struct TheirClip(There);
impl std::fmt::Debug for TheirClip {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("TheirClip")
    }
}
impl TheirClip {
    fn send(&self, m: ClipboardMessage) {
        if let Some(s) = &self.0.seen.lock().unwrap().to_client {
            s.send(ServerEvent::Clipboard(m)).ok();
        }
    }
}
impl CliprdrBackendFactory for TheirClip {
    fn build_cliprdr_backend(&self) -> Box<dyn CliprdrBackend> {
        Box::new(self.clone())
    }
}
impl ServerEventSender for TheirClip {
    fn set_sender(&mut self, s: UnboundedSender<ServerEvent>) {
        self.0.seen.lock().unwrap().to_client = Some(s);
    }
}
impl CliprdrServerFactory for TheirClip {}
impl CliprdrBackend for TheirClip {
    fn temporary_directory(&self) -> &str {
        "."
    }
    fn client_capabilities(&self) -> ClipboardGeneralCapabilityFlags {
        ClipboardGeneralCapabilityFlags::all()
    }
    fn on_ready(&mut self) {}
    fn on_request_format_list(&mut self) {}
    fn on_process_negotiated_capabilities(&mut self, _: ClipboardGeneralCapabilityFlags) {}
    fn on_remote_copy(&mut self, f: &[ClipboardFormat]) {
        let files = f.iter().find(|f| f.name().map_or(false, |n| *n == ClipboardFormatName::FILE_LIST)).map(|f| f.id());
        let text = f.iter().find(|f| f.id() == ClipboardFormatId::CF_UNICODETEXT).map(|f| f.id());
        if let Some(id) = files.or(text) {
            self.send(ClipboardMessage::SendInitiatePaste(id));
        }
    }
    fn on_format_data_request(&mut self, _: FormatDataRequest) {
        self.send(ClipboardMessage::SendFormatData(FormatDataResponse::new_unicode_string("uzaktan\r\nmerhaba")));
    }
    fn on_format_data_response(&mut self, r: FormatDataResponse<'_>) {
        self.0.seen.lock().unwrap().text = r.to_unicode_string().ok();
    }
    fn on_file_contents_request(&mut self, r: FileContentsRequest) {
        let from = r.position as usize;
        let to = (from + r.requested_size as usize).min(self.0.file.len());
        self.send(ClipboardMessage::SendFileContentsResponse(FileContentsResponse::new_data_response(r.stream_id, self.0.file[from..to].to_vec())));
    }
    fn on_file_contents_response(&mut self, r: FileContentsResponse<'_>) {
        self.0.seen.lock().unwrap().piece = r.data().to_vec();
    }
    fn on_lock(&mut self, _: LockDataId) {}
    fn on_unlock(&mut self, _: LockDataId) {}
    fn on_remote_file_list(&mut self, f: &[FileDescriptor], _: Option<u32>) {
        self.0.seen.lock().unwrap().files = f.to_vec();
        self.send(ClipboardMessage::SendFileContentsRequest(FileContentsRequest { stream_id: 9, index: 0, flags: FileContentsFlags::RANGE, position: 2, requested_size: 5, data_id: None }));
    }
}

fn folder(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("byterdp-{name}-{}", std::process::id()));
    std::fs::remove_dir_all(&d).ok();
    std::fs::create_dir_all(&d).unwrap();
    d
}

/// Returns its address. It ends with the test.
fn computer(name: &str, file: Vec<u8>) -> (String, There) {
    let there = There { seen: Default::default(), file: Arc::new(file) };
    let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let d = folder(&format!("key-{name}"));
    let c = rcgen::generate_simple_self_signed(vec!["made-up".into()]).unwrap();
    std::fs::write(d.join("c.pem"), c.cert.pem()).unwrap();
    std::fs::write(d.join("k.pem"), c.signing_key.serialize_pem()).unwrap();
    let t = there.clone();
    std::thread::spawn(move || {
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        rt.block_on(async move {
            let id = TlsIdentityCtx::init_from_paths(&d.join("c.pem"), &d.join("k.pem")).unwrap();
            let mut s = RdpServer::builder()
                .with_addr(([127, 0, 0, 1], port))
                .with_hybrid(id.make_acceptor().unwrap(), id.pub_key.clone())
                .with_input_handler(t.clone())
                .with_display_handler(t.clone())
                .with_cliprdr_factory(Some(Box::new(TheirClip(t))))
                .build();
            s.set_credentials(Some(Credentials { username: "ali".into(), password: "parola".into(), domain: None }));
            s.run().await.ok();
        });
    });
    std::thread::sleep(Duration::from_millis(400));
    (format!("127.0.0.1:{port}"), there)
}

struct App {
    id: Value,
    news: Vec<Value>,
}

impl App {
    fn open(more: Value) -> Self {
        let mut v = json!({ "op": "open", "user": "ali", "password": "parola", "width": 800, "height": 600, "text": true, "files": true });
        v.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        let r = call(&v, None);
        assert_eq!(r["ok"], true, "{r}");
        Self { id: r["id"].clone(), news: vec![] }
    }

    fn ask(&self, op: &str, more: Value) -> Value {
        let mut v = json!({ "op": op, "id": self.id });
        v.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        call(&v, None)
    }

    fn wait(&mut self, what: &str) -> Value {
        let t = Instant::now();
        loop {
            if let Some(i) = self.news.iter().position(|n| n["e"] == what) {
                return self.news.remove(i);
            }
            assert!(t.elapsed() < Duration::from_secs(20), "never: {what}, but {:?}", self.news);
            std::thread::sleep(Duration::from_millis(20));
            self.news.extend(self.ask("news", json!({}))["news"].as_array().cloned().unwrap_or_default());
        }
    }

    /// The user looks at the certificate and says yes.
    fn trusted(host: &str, more: Value) -> Self {
        let mut a = Self::open(json!({ "host": host }));
        let c = a.wait("certificate");
        assert_eq!((c["changed"].clone(), c["print"].as_str().unwrap().len()), (json!(false), 64));
        a.ask("close", json!({}));
        let mut v = json!({ "host": host, "trusted": c["print"] });
        v.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        Self::open(v)
    }
}

fn until(what: &str, f: impl Fn() -> bool) {
    let t = Instant::now();
    while !f() {
        assert!(t.elapsed() < Duration::from_secs(15), "never: {what}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn a_session_shows_the_picture_and_takes_keys() {
    let (host, there) = computer("whole", vec![]);
    let mut a = App::trusted(&host, json!({}));
    a.wait("connected");
    until("the picture", || a.ask("news", json!({}))["picture"] == true);
    let mut b = vec![0; 800 * 600 * 4];
    let id = a.id.as_i64().unwrap() as i32;
    assert_eq!(unsafe { crate::byterdp_picture(id, b.as_mut_ptr(), 100) }, 0, "it does not fit");
    // The screen is black until the first piece of it comes.
    let red = |b: &mut Vec<u8>| {
        assert_eq!(unsafe { crate::byterdp_picture(id, b.as_mut_ptr(), b.len()) }, b.len());
        let p = &b[(300 * 800 + 400) * 4..][..4];
        assert_eq!(p[3], 255);
        p[2] > 240 && p[0] < 16 && p[1] < 16
    };
    let t = Instant::now();
    while !red(&mut b) {
        assert!(t.elapsed() < Duration::from_secs(10), "never red");
        std::thread::sleep(Duration::from_millis(50));
    }
    // Alt+Tab, a click, the wheel and a letter that no key has.
    a.ask("input", json!({ "events": [["k", 0x38, true], ["k", 0x0f, true], ["k", 0x0f, false], ["k", 0x38, false], ["m", 10, 20], ["b", 0, true], ["b", 0, false], ["w", 120], ["u", "ş"], ["k", 0xe05b, true]] }));
    until("the keys", || there.seen.lock().unwrap().input.len() >= 10);
    let all = there.seen.lock().unwrap().input.join("\n");
    for want in ["Pressed { code: 56, extended: false", "Pressed { code: 15", "Released { code: 56", "Move { x: 10, y: 20 }", "button: Left, pressed: true", "VerticalScroll { value: 120 }", "UnicodePressed(351)", "Pressed { code: 91, extended: true"] {
        assert!(all.contains(want), "{want} in {all}");
    }
    // The key that is still held is let go when the window loses the keyboard.
    a.ask("release", json!({}));
    until("the key is up", || there.seen.lock().unwrap().input.iter().any(|i| i.contains("Released { code: 91, extended: true")));
    assert_eq!(a.ask("close", json!({}))["ok"], true);
    assert_eq!(a.ask("news", json!({}))["error"], "closed");
}

#[test]
fn a_wrong_password_and_another_certificate_are_said() {
    let (host, _t) = computer("wrong", vec![]);
    let mut a = App::trusted(&host, json!({ "password": "yanlis" }));
    let c = a.wait("closed");
    assert_eq!(c["why"], "wrong-password", "{c}");
    let mut a = App::open(json!({ "host": host, "trusted": "0".repeat(64) }));
    assert_eq!(a.wait("certificate")["changed"], true);
    let mut a = App::open(json!({ "host": "127.0.0.1:1" }));
    let c = a.wait("closed");
    assert_eq!(c["why"], "unreachable", "{c}");
    for (v, want) in [(json!({ "host": "a b", "user": "x" }), "bad-address"), (json!({ "host": "x", "user": " " }), "no-user")] {
        let mut v = v;
        v["op"] = json!("open");
        assert_eq!(call(&v, None)["error"], want);
    }
}

#[test]
fn text_and_files_go_both_ways() {
    let file: Vec<u8> = (0..700_000u32).map(|i| (i.wrapping_mul(2654435761) >> 24) as u8).collect();
    let (host, there) = computer("copy", file.clone());
    let mut a = App::trusted(&host, json!({}));
    a.wait("connected");
    until("the clipboard is ready", || {
        a.ask("put-text", json!({ "text": "yerel\nşöyle" }));
        std::thread::sleep(Duration::from_millis(100));
        there.seen.lock().unwrap().text.is_some()
    });
    assert_eq!(there.seen.lock().unwrap().text.as_deref().map(|t| t.trim_end_matches('\0')), Some("yerel\r\nşöyle"));
    let copy = |m| there.seen.lock().unwrap().to_client.as_ref().unwrap().send(ServerEvent::Clipboard(m)).unwrap();
    copy(ClipboardMessage::SendInitiateCopy(vec![ClipboardFormat::new(ClipboardFormatId::CF_UNICODETEXT)]));
    assert_eq!(a.wait("text")["text"], "uzaktan\nmerhaba");
    // A file from here.
    let d = folder("files");
    std::fs::write(d.join("not.txt"), "0123456789").unwrap();
    assert_eq!(a.ask("put-files", json!({ "paths": [d.join("not.txt")] }))["ok"], true);
    until("a piece of the file", || there.seen.lock().unwrap().piece == b"23456");
    let f = there.seen.lock().unwrap().files[0].clone();
    assert_eq!((f.name.as_str(), f.file_size), ("not.txt", Some(10)));
    // A file from there, in several pieces, with a name that wants to leave the folder.
    copy(ClipboardMessage::SendInitiateFileCopy(vec![FileDescriptor::new("rapor.bin").with_file_size(file.len() as u64), FileDescriptor::new("bos.txt").with_file_size(0)]));
    let f = a.wait("files");
    assert_eq!((f["count"].clone(), f["size"].clone()), (json!(2), json!(file.len())));
    let to = d.join("in");
    assert_eq!(a.ask("fetch-files", json!({ "dir": to }))["ok"], true);
    let s = a.wait("files-saved");
    assert_eq!(s["paths"].as_array().unwrap().len(), 2, "{s}");
    assert!(std::fs::read(to.join("rapor.bin")).unwrap() == file);
    assert_eq!(std::fs::read_dir(&to).unwrap().count(), 2, "nothing half is left");
    std::fs::remove_dir_all(d).unwrap();
}

#[test]
fn what_the_user_switched_off_does_not_pass() {
    let (host, there) = computer("off", vec![1; 10]);
    let mut a = App::trusted(&host, json!({ "text": false, "files": false }));
    a.wait("connected");
    std::thread::sleep(Duration::from_millis(500));
    assert_eq!(a.ask("put-text", json!({ "text": "x" }))["ok"], false);
    let d = folder("off");
    std::fs::write(d.join("a"), "x").unwrap();
    assert_eq!(a.ask("put-files", json!({ "paths": [d.join("a")] }))["ok"], false);
    if let Some(s) = &there.seen.lock().unwrap().to_client {
        s.send(ServerEvent::Clipboard(ClipboardMessage::SendInitiateCopy(vec![ClipboardFormat::new(ClipboardFormatId::CF_UNICODETEXT)]))).ok();
    }
    std::thread::sleep(Duration::from_millis(700));
    a.news.extend(a.ask("news", json!({}))["news"].as_array().cloned().unwrap_or_default());
    assert!(a.news.iter().all(|n| n["e"] != "text" && n["e"] != "files"), "{:?}", a.news);
    std::fs::remove_dir_all(d).unwrap();
}