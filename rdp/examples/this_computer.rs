//! Shows the screen of this computer over RDP and takes the mouse and the keyboard, to try a session without
//! another computer: `cargo run --example this_computer -- 0.0.0.0:3390 name password`
//! With `look` behind it, it only says what it gets. A session on this computer itself needs that.
//! `h264` and `clear` behind it: the screen goes out the new way, as Windows does it, and the speed is said.
#[cfg(not(windows))]
fn main() {}

#[cfg(windows)]
#[tokio::main(flavor = "current_thread")]
async fn main() {
    use ironrdp_server::*;
    let a: Vec<String> = std::env::args().collect();
    let d = std::env::temp_dir().join("byterdp-this-computer");
    std::fs::create_dir_all(&d).unwrap();
    let c = rcgen::generate_simple_self_signed(vec!["this-computer".into()]).unwrap();
    std::fs::write(d.join("c.pem"), c.cert.pem()).unwrap();
    std::fs::write(d.join("k.pem"), c.signing_key.serialize_pem()).unwrap();
    let id = TlsIdentityCtx::init_from_paths(&d.join("c.pem"), &d.join("k.pem")).unwrap();
    std::fs::remove_dir_all(&d).ok();
    let mut s = RdpServer::builder()
        .with_addr(a[1].parse::<std::net::SocketAddr>().unwrap())
        .with_hybrid(id.make_acceptor().unwrap(), id.pub_key.clone())
        .with_input_handler(here::Hands)
        .with_display_handler(here::Eyes)
        .with_cliprdr_factory(Some(Box::new(clip::Clip::default())))
        .with_sound_factory(Some(Box::new(tone::Tone::default())))
        .with_rdpeai_factory(Some(Box::new(ear::Ear::default())))
        .with_gfx_factory(["h264", "clear"].iter().find(|m| a.iter().any(|x| x == *m)).map(|m| Box::new(new::New(m)) as Box<dyn GfxServerFactory>))
        .build();
    s.set_credentials(Some(Credentials { username: a[2].clone(), password: a[3].clone(), domain: None }));
    here::LOOK.store(a.iter().any(|x| x == "look"), std::sync::atomic::Ordering::SeqCst);
    println!("ready");
    s.run().await.unwrap();
}

#[cfg(windows)]
mod here {
    use ironrdp_server::*;
    use std::{num::{NonZeroU16, NonZeroUsize}, time::Duration};
    use windows_sys::Win32::{Graphics::Gdi::*, UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*}};

    pub static LOOK: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

    pub fn size() -> (i32, i32) {
        unsafe { (GetSystemMetrics(SM_CXSCREEN) & !1, GetSystemMetrics(SM_CYSCREEN) & !1) }
    }

    pub fn picture() -> Vec<u8> {
        let (w, h) = size();
        let mut b = vec![0u8; (w * h * 4) as usize];
        unsafe {
            let screen = GetDC(std::ptr::null_mut());
            let (dc, bmp) = (CreateCompatibleDC(screen), CreateCompatibleBitmap(screen, w, h));
            let old = SelectObject(dc, bmp as _);
            BitBlt(dc, 0, 0, w, h, screen, 0, 0, SRCCOPY);
            SelectObject(dc, old);
            let mut i: BITMAPINFO = std::mem::zeroed();
            i.bmiHeader = BITMAPINFOHEADER { biSize: 40, biWidth: w, biHeight: -h, biPlanes: 1, biBitCount: 32, ..std::mem::zeroed() };
            GetDIBits(dc, bmp, 0, h as u32, b.as_mut_ptr() as _, &mut i, DIB_RGB_COLORS);
            DeleteObject(bmp as _);
            DeleteDC(dc);
            ReleaseDC(std::ptr::null_mut(), screen);
        }
        b
    }

    pub struct Eyes;
    /// When the next picture is due. A sound in between stops the waiting, but does not start it anew.
    struct Updates(tokio::time::Instant);
    /// The pictures go another way.
    struct Nothing;

    #[async_trait::async_trait]
    impl RdpServerDisplayUpdates for Nothing {
        async fn next_update(&mut self) -> ServerResult<Option<DisplayUpdate>> {
            std::future::pending().await
        }
    }

    #[async_trait::async_trait]
    impl RdpServerDisplayUpdates for Updates {
        async fn next_update(&mut self) -> ServerResult<Option<DisplayUpdate>> {
            tokio::time::sleep_until(self.0).await;
            self.0 = tokio::time::Instant::now() + Duration::from_millis(40);
            let (w, h) = size();
            let n = |x: i32| NonZeroU16::new(x as u16).unwrap();
            Ok(Some(DisplayUpdate::Bitmap(BitmapUpdate {
                x: 0, y: 0, width: n(w), height: n(h), format: PixelFormat::BgrX32, data: picture().into(), stride: NonZeroUsize::new(w as usize * 4).unwrap(),
            })))
        }
    }

    #[async_trait::async_trait]
    impl RdpServerDisplay for Eyes {
        async fn size(&mut self) -> DesktopSize {
            let (w, h) = size();
            DesktopSize { width: w as u16, height: h as u16 }
        }
        async fn updates(&mut self, c: DisplayContext) -> ServerResult<Box<dyn RdpServerDisplayUpdates>> {
            println!("somebody connected");
            if let Some(h) = c.gfx_handle {
                crate::new::start(h);
                return Ok(Box::new(Nothing));
            }
            Ok(Box::new(Updates(tokio::time::Instant::now())))
        }
    }

    pub struct Hands;

    fn look() -> bool {
        LOOK.load(std::sync::atomic::Ordering::SeqCst)
    }

    fn send(i: INPUT) {
        if look() {
            return;
        }
        unsafe { SendInput(1, &i, std::mem::size_of::<INPUT>() as i32) };
    }

    fn key(scan: u16, flags: u32) {
        let ki = KEYBDINPUT { wVk: 0, wScan: scan, dwFlags: flags, time: 0, dwExtraInfo: 0 };
        send(INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki } });
    }

    fn mouse(flags: u32, data: i32) {
        let mi = MOUSEINPUT { dx: 0, dy: 0, mouseData: data as u32, dwFlags: flags, time: 0, dwExtraInfo: 0 };
        send(INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi } });
    }

    impl RdpServerInputHandler for Hands {
        fn keyboard(&mut self, e: KeyboardEvent) {
            println!("{e:?}");
            let ext = |x: bool| if x { KEYEVENTF_EXTENDEDKEY } else { 0 };
            match e {
                KeyboardEvent::Pressed { code, extended, .. } => key(code as u16, KEYEVENTF_SCANCODE | ext(extended)),
                KeyboardEvent::Released { code, extended, .. } => key(code as u16, KEYEVENTF_SCANCODE | KEYEVENTF_KEYUP | ext(extended)),
                KeyboardEvent::UnicodePressed(c) => key(c, KEYEVENTF_UNICODE),
                KeyboardEvent::UnicodeReleased(c) => key(c, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP),
                _ => {}
            }
        }

        fn mouse(&mut self, e: MouseEvent) {
            match e {
                MouseEvent::Move { x, y } if !look() => unsafe {
                    SetCursorPos(x as i32, y as i32);
                },
                MouseEvent::Button { button, pressed, .. } => {
                    println!("{e:?}");
                    let (down, up) = match button {
                        MouseButton::Left => (MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP),
                        MouseButton::Right => (MOUSEEVENTF_RIGHTDOWN, MOUSEEVENTF_RIGHTUP),
                        _ => (MOUSEEVENTF_MIDDLEDOWN, MOUSEEVENTF_MIDDLEUP),
                    };
                    mouse(if pressed { down } else { up }, 0);
                }
                MouseEvent::VerticalScroll { value } => {
                    println!("{e:?}");
                    mouse(MOUSEEVENTF_WHEEL, value as i32);
                }
                _ => {}
            }
        }
    }
}

/// The screen as video or as pieces that changed.
#[cfg(windows)]
mod new {
    use ironrdp_egfx::{encode::*, pdu::*, server::GraphicsPipelineHandler};
    use ironrdp_pdu::geometry::ExclusiveRectangle;
    use ironrdp_server::*;
    use std::{sync::{atomic::{AtomicU32, Ordering::SeqCst}, Mutex}, time::{Duration, Instant}};
    use tokio::sync::mpsc::UnboundedSender;

    static SENDER: Mutex<Option<(UnboundedSender<ServerEvent>, &str)>> = Mutex::new(None);
    static DONE: AtomicU32 = AtomicU32::new(0);

    pub struct New(pub &'static str);
    struct Told;

    impl ServerEventSender for New {
        fn set_sender(&mut self, s: UnboundedSender<ServerEvent>) {
            *SENDER.lock().unwrap() = Some((s, self.0));
        }
    }

    impl GfxServerFactory for New {
        fn build_gfx_handler(&self, _: GfxContext) -> Box<dyn GraphicsPipelineHandler> {
            Box::new(Told)
        }
    }

    impl GraphicsPipelineHandler for Told {
        fn capabilities_advertise(&mut self, _: &CapabilitiesAdvertisePdu) {}
        fn on_ready(&mut self, c: &CapabilitySet) {
            println!("new way: {c:?}");
        }
        fn on_frame_ack(&mut self, _: u32, _: u32, _: u32) {
            DONE.fetch_add(1, SeqCst);
        }
    }

    pub fn start(h: GfxServerHandle) {
        let (to, how) = SENDER.lock().unwrap().clone().unwrap();
        std::thread::spawn(move || {
            let (w, hh) = crate::here::size();
            let (w16, h16) = (w as u16, hh as u16);
            while !h.lock().unwrap().is_ready() {
                if to.is_closed() {
                    return;
                }
                std::thread::sleep(Duration::from_millis(20));
            }
            let send = |h: &GfxServerHandle| {
                let mut s = h.lock().unwrap();
                let Some(channel) = s.channel_id() else { return false };
                let all = s.drain_output();
                let Ok(messages) = ironrdp_dvc::encode_dvc_messages(channel, all, ironrdp_svc::ChannelFlags::SHOW_PROTOCOL) else { return false };
                to.send(ServerEvent::Egfx(EgfxServerMessage::SendMessages { messages })).is_ok()
            };
            let surface = {
                let mut s = h.lock().unwrap();
                s.resize(w16, h16);
                let id = s.create_surface(w16, h16).unwrap();
                s.map_surface_to_output(id, 0, 0);
                id
            };
            send(&h);
            let how = if how == "h264" && !h.lock().unwrap().supports_avc420() { "clear" } else { how };
            println!("sends {how}");
            let mut video = OpenH264Encoder::new().unwrap();
            let mut pieces = ironrdp_graphics::clearcodec::ClearCodecEncoder::new();
            let (begin, mut said, mut old) = (Instant::now(), Instant::now(), vec![]);
            let mut sent = 0;
            loop {
                if said.elapsed() >= Duration::from_secs(2) {
                    println!("{sent} sent, {} shown in {} ms", DONE.swap(0, SeqCst), said.elapsed().as_millis());
                    (said, sent) = (Instant::now(), 0);
                }
                if h.lock().unwrap().should_backpressure() {
                    std::thread::sleep(Duration::from_millis(2));
                    continue;
                }
                let time = begin.elapsed().as_millis() as u32;
                let mut p = crate::here::picture();
                if how == "h264" {
                    p.chunks_exact_mut(4).for_each(|p| p.swap(0, 2));
                    let Ok(data) = video.encode(EncodeFrame { data: &p, width: w as u32, height: hh as u32 }) else { continue };
                    if data.is_empty() {
                        continue;
                    }
                    if h.lock().unwrap().try_send_avc420_frame(surface, &data, &[Avc420Region::full_frame(w16, h16, 22)], time).is_ok() {
                        sent += 1;
                    }
                } else {
                    let band = w as usize * 4 * 64;
                    let mut any = false;
                    for (i, b) in p.chunks(band).enumerate() {
                        if old.get(i * band..i * band + b.len()) == Some(b) {
                            continue;
                        }
                        let rows = (b.len() / (w as usize * 4)) as u16;
                        let top = i as u16 * 64;
                        let data = pieces.encode(b, w16, rows);
                        let to = ExclusiveRectangle { left: 0, top, right: w16, bottom: top + rows };
                        while h.lock().unwrap().send_clearcodec_frame(surface, to.clone(), data.clone(), time).is_none() {
                            if !send(&h) {
                                return;
                            }
                            std::thread::sleep(Duration::from_millis(1));
                        }
                        any = true;
                    }
                    sent += any as u32;
                    old = p;
                }
                if !send(&h) {
                    println!("gone");
                    return;
                }
            }
        });
    }
}

/// A quiet tone.
#[cfg(windows)]
mod tone {
    use ironrdp_rdpsnd::{pdu::{AudioFormat, WaveFormat}, server::*};
    use ironrdp_server::{ServerEvent, ServerEventSender, SoundServerFactory};
    use tokio::sync::mpsc::UnboundedSender;

    #[derive(Clone, Default, Debug)]
    pub struct Tone(Option<UnboundedSender<ServerEvent>>, std::sync::Arc<std::sync::Mutex<Option<tokio::task::AbortHandle>>>);

    impl ServerEventSender for Tone {
        fn set_sender(&mut self, s: UnboundedSender<ServerEvent>) {
            self.0 = Some(s);
        }
    }

    impl SoundServerFactory for Tone {
        fn build_backend(&self) -> Box<dyn RdpsndServerHandler> {
            Box::new(self.clone())
        }
    }

    impl RdpsndServerHandler for Tone {
        fn get_formats(&self) -> &[AudioFormat] {
            &[AudioFormat { format: WaveFormat::PCM, n_channels: 2, n_samples_per_sec: 44100, n_avg_bytes_per_sec: 176400, n_block_align: 4, bits_per_sample: 16, data: None }]
        }
        fn choose_format<'a>(&mut self, common: &'a [NegotiatedFormat]) -> Option<&'a NegotiatedFormat> {
            common.first()
        }
        fn start(&mut self, _: &NegotiatedFormat) -> Result<(), Box<dyn RdpsndError>> {
            println!("sound starts");
            let to = self.0.clone();
            let task = tokio::spawn(async move {
                let mut every = tokio::time::interval(std::time::Duration::from_millis(20));
                let mut at = 0u32;
                loop {
                    every.tick().await;
                    let mut wave = vec![];
                    for _ in 0..882 {
                        let v = ((at as f32 * 440.0 * std::f32::consts::TAU / 44100.0).sin() * 1500.0) as i16;
                        at = (at + 1) % 44100;
                        wave.extend_from_slice(&v.to_le_bytes());
                        wave.extend_from_slice(&v.to_le_bytes());
                    }
                    if let Some(s) = &to {
                        s.send(ServerEvent::Rdpsnd(RdpsndServerMessage::Wave(wave, 0))).ok();
                    }
                }
            });
            *self.1.lock().unwrap() = Some(task.abort_handle());
            Ok(())
        }
        fn stop(&mut self) {
            if let Some(t) = self.1.lock().unwrap().take() {
                t.abort();
            }
        }
    }
}

/// Takes the microphone of the other side and says how loud it is.
#[cfg(windows)]
mod ear {
    use ironrdp_rdpsnd::pdu::{AudioFormat, WaveFormat};
    use ironrdp_server::*;
    use tokio::sync::mpsc::UnboundedSender;

    #[derive(Clone, Default)]
    pub struct Ear(Option<UnboundedSender<ServerEvent>>, usize, i16);

    fn pcm() -> AudioFormat {
        AudioFormat { format: WaveFormat::PCM, n_channels: 1, n_samples_per_sec: 44100, n_avg_bytes_per_sec: 88200, n_block_align: 2, bits_per_sample: 16, data: None }
    }

    impl ServerEventSender for Ear {
        fn set_sender(&mut self, s: UnboundedSender<ServerEvent>) {
            self.0 = Some(s);
        }
    }

    impl RdpeaiServerFactory for Ear {
        fn build_backend(&self) -> Box<dyn RdpeaiServerBackend> {
            Box::new(self.clone())
        }
    }

    impl RdpeaiServerBackend for Ear {
        fn supported_formats(&self) -> &[AudioFormat] {
            static ALL: std::sync::OnceLock<Vec<AudioFormat>> = std::sync::OnceLock::new();
            ALL.get_or_init(|| vec![pcm()])
        }
        fn on_formats_negotiated(&mut self, f: &[AudioFormat]) {
            println!("microphone: {} formats", f.len());
            if let (Some(s), false) = (&self.0, f.is_empty()) {
                s.send(ServerEvent::Rdpeai(RdpeaiServerMessage::Open { frames_per_packet: 882, initial_format: 0, capture_format: pcm() })).ok();
            }
        }
        fn on_open_reply(&mut self, r: i32) {
            println!("microphone opens: {r}");
        }
        fn on_audio_data(&mut self, _: &AudioFormat, d: &[u8]) {
            self.1 += d.len();
            self.2 = d.chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]]).saturating_abs()).fold(self.2, i16::max);
            if self.1 > 88200 {
                println!("microphone: {} bytes, loudest {}", self.1, self.2);
                (self.1, self.2) = (0, 0);
            }
        }
    }
}

/// A clipboard with a text and a file on it, which says what it gets.
#[cfg(windows)]
mod clip {
    use ironrdp_cliprdr::{backend::*, pdu::*};
    use ironrdp_server::{CliprdrServerFactory, ServerEvent, ServerEventSender};
    use tokio::sync::mpsc::UnboundedSender;

    #[derive(Clone, Default, Debug)]
    pub struct Clip(Option<UnboundedSender<ServerEvent>>);

    const FILE: &[u8] = b"Bu dosya bilgisayardan geldi.";

    impl Clip {
        fn send(&self, m: ClipboardMessage) {
            if let Some(s) = &self.0 {
                s.send(ServerEvent::Clipboard(m)).ok();
            }
        }
    }

    ironrdp_core::impl_as_any!(Clip);

    impl CliprdrBackendFactory for Clip {
        fn build_cliprdr_backend(&self) -> Box<dyn CliprdrBackend> {
            // First the text, then the file.
            let me = self.clone();
            std::thread::spawn(move || {
                std::thread::sleep(std::time::Duration::from_secs(8));
                me.send(ClipboardMessage::SendInitiateCopy(vec![ClipboardFormat::new(ClipboardFormatId::CF_UNICODETEXT)]));
                std::thread::sleep(std::time::Duration::from_secs(4));
                me.send(ClipboardMessage::SendInitiateFileCopy(vec![FileDescriptor::new("rapor.txt").with_file_size(FILE.len() as u64)]));
            });
            Box::new(self.clone())
        }
    }

    impl ServerEventSender for Clip {
        fn set_sender(&mut self, s: UnboundedSender<ServerEvent>) {
            self.0 = Some(s);
        }
    }

    impl CliprdrServerFactory for Clip {}

    impl CliprdrBackend for Clip {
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
            self.send(ClipboardMessage::SendFormatData(FormatDataResponse::new_unicode_string("PC'den kopyalanan yazı")));
        }
        fn on_format_data_response(&mut self, r: FormatDataResponse<'_>) {
            println!("text from there: {:?}", r.to_unicode_string().ok());
        }
        fn on_file_contents_request(&mut self, r: FileContentsRequest) {
            let from = (r.position as usize).min(FILE.len());
            let to = (from + r.requested_size as usize).min(FILE.len());
            self.send(ClipboardMessage::SendFileContentsResponse(FileContentsResponse::new_data_response(r.stream_id, &FILE[from..to])));
        }
        fn on_file_contents_response(&mut self, r: FileContentsResponse<'_>) {
            println!("file from there: {} bytes, error {}", r.data().len(), r.is_error());
        }
        fn on_lock(&mut self, _: LockDataId) {}
        fn on_unlock(&mut self, _: LockDataId) {}
        fn on_remote_file_list(&mut self, f: &[FileDescriptor], _: Option<u32>) {
            println!("files from there: {:?}", f.iter().map(|f| (&f.name, f.file_size)).collect::<Vec<_>>());
            let size = f[0].file_size.unwrap_or(0).min(100_000) as u32;
            self.send(ClipboardMessage::SendFileContentsRequest(FileContentsRequest {
                stream_id: 9, index: 0, flags: FileContentsFlags::RANGE, position: 0, requested_size: size, data_id: None,
            }));
        }
    }
}
