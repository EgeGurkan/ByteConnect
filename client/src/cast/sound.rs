//! What this device plays, as Opus packets of 10 ms. They follow the clock, so silence is sent too.
use super::stream::Stream;
use hbb_common::{log, ResultType};
use magnum_opus::{Application, Bitrate, Channels, Encoder};
use std::{
    collections::VecDeque,
    net::UdpSocket,
    sync::{
        atomic::{AtomicBool, AtomicU32, Ordering::Relaxed, Ordering::SeqCst},
        Arc,
    },
    time::{Duration, Instant},
};

pub const RATE: u32 = 48_000;
/// Samples of one packet, for each ear.
const PACKET: usize = RATE as usize / 100;
const STEP: Duration = Duration::from_millis(10);

/// Holds a little sound back, because it comes in pieces of other lengths.
struct Shelf {
    all: VecDeque<f32>,
    flows: bool,
    misses: u8,
    start: usize,
    trim_to: usize,
    most: usize,
}

impl Shelf {
    fn new() -> Self {
        Self {
            all: VecDeque::new(),
            flows: false,
            misses: 0,
            start: PACKET * 2 * 3,
            trim_to: PACKET * 2 * 5,
            most: PACKET * 2 * 14,
        }
    }

    fn put(&mut self, sound: &[f32]) {
        self.all.extend(sound);
        if self.all.len() > self.most {
            // The clocks of the sound card and of the computer are not the same.
            let extra = (self.all.len() - self.trim_to) & !1;
            self.all.drain(..extra);
        }
    }

    fn take(&mut self) -> Vec<f32> {
        if !self.flows && self.all.len() >= self.start {
            self.flows = true;
            self.misses = 0;
        }
        if self.flows && self.all.len() >= PACKET * 2 {
            self.misses = 0;
            return self.all.drain(..PACKET * 2).collect();
        }
        if self.flows {
            self.misses = self.misses.saturating_add(1);
            if self.misses >= 2 {
                self.flows = false;
            }
        }
        vec![0.; PACKET * 2]
    }
}

pub fn run(stream: Arc<Stream>, socket: Arc<UdpSocket>, stop: Arc<AtomicBool>, start: Instant, target_kbps: Arc<AtomicU32>) -> ResultType<()> {
    let mut encoder = Encoder::new(RATE, Channels::Stereo, Application::Audio)?;
    let mut current_kbps = target_kbps.load(Relaxed).clamp(64, 384);
    encoder.set_bitrate(Bitrate::Bits((current_kbps * 1000) as i32))?;
    // Let the receiver recover a dropped packet smoothly without lowering bitrate prematurely.
    encoder.set_inband_fec(true).ok();
    encoder.set_packet_loss_perc(5).ok();
    let mut ear = Ear::new();
    let mut shelf = Shelf::new();
    let mut n = (start.elapsed().as_millis() / 10) as u32 + 1;
    while !stop.load(SeqCst) {
        let due = start + STEP * n;
        if let Some(rest) = due.checked_duration_since(Instant::now()) {
            std::thread::sleep(rest);
        } else if due.elapsed() > Duration::from_millis(500) {
            // The computer slept.
            n = (start.elapsed().as_millis() / 10) as u32;
        }
        if n % 20 == 0 {
            let want = target_kbps.load(Relaxed).clamp(64, 384);
            if want != current_kbps {
                if encoder.set_bitrate(Bitrate::Bits((want * 1000) as i32)).is_ok() {
                    log::debug!("cast: sound bitrate {current_kbps} -> {want} kbit/s");
                    current_kbps = want;
                }
            }
        }
        shelf.put(&ear.hear());
        let sound = shelf.take();
        // The receiver does not answer. The picture side ends the cast when that goes on.
        if !stream.full(100) {
            let data = encoder.encode_vec_float(&sound, 1275)?;
            stream.send(&socket, true, n.wrapping_mul(PACKET as u32), due, data, 100_000_000)?;
        }
        n += 1;
    }
    Ok(())
}

#[cfg(target_os = "android")]
struct Ear;

#[cfg(target_os = "android")]
impl Ear {
    fn new() -> Self {
        Self
    }

    fn hear(&mut self) -> Vec<f32> {
        scrap::android::ffi::take_tap_audio()
    }
}

/// What Windows plays, captured at full digital level before master speaker volume/mute whenever
/// Process Loopback is supported (Windows 10 2004+ / Windows 11), with cpal loopback as fallback.
#[cfg(windows)]
struct Ear {
    heard: Arc<std::sync::Mutex<Vec<f32>>>,
    lost: Arc<AtomicBool>,
    process: Option<win_loopback::ProcessLoopback>,
    process_unavailable: bool,
    stream: Option<cpal::Stream>,
    device: String,
    looked: Option<Instant>,
}

#[cfg(windows)]
impl Ear {
    fn new() -> Self {
        Self {
            heard: Default::default(),
            lost: Default::default(),
            process: None,
            process_unavailable: false,
            stream: None,
            device: String::new(),
            looked: None,
        }
    }

    fn hear(&mut self) -> Vec<f32> {
        if self.lost.swap(false, SeqCst) {
            self.process = None;
            self.stream = None;
            self.looked = None;
        }
        if self.process.is_none()
            && self.looked.map_or(true, |t| t.elapsed() > Duration::from_secs(3))
        {
            self.looked = Some(Instant::now());
            if !self.process_unavailable {
                match win_loopback::ProcessLoopback::start(self.heard.clone(), self.lost.clone()) {
                    Ok(p) => {
                        self.stream = None;
                        self.process = Some(p);
                    }
                    Err(e) => {
                        log::info!("cast: process loopback unavailable, using speaker loopback: {e}");
                        self.process_unavailable = true;
                    }
                }
            }
            if self.process.is_none() {
                if let Err(e) = self.open_cpal() {
                    log::debug!("cast: no sound: {e}");
                    self.stream = None;
                }
            }
        }
        std::mem::take(&mut *self.heard.lock().unwrap())
    }

    /// Fallback for older Windows: follows the user to other speakers.
    fn open_cpal(&mut self) -> ResultType<()> {
        use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
        use hbb_common::anyhow::Context;
        let device = cpal::default_host().default_output_device().context("no speaker")?;
        let name = device.name().unwrap_or_default();
        if self.stream.is_some() && self.device == name {
            return Ok(());
        }
        self.stream = None;
        let config = device.default_output_config()?;
        let (format, config): (_, cpal::StreamConfig) = (config.sample_format(), config.into());
        let (h, l) = (self.heard.clone(), self.lost.clone());
        let stream = match format {
            cpal::SampleFormat::F32 => listen::<f32>(&device, &config, h, l),
            cpal::SampleFormat::I16 => listen::<i16>(&device, &config, h, l),
            cpal::SampleFormat::I32 => listen::<i32>(&device, &config, h, l),
            f => hbb_common::bail!("unsupported sound format {f:?}"),
        }?;
        stream.play()?;
        self.device = name;
        self.stream = Some(stream);
        Ok(())
    }
}

#[cfg(windows)]
mod win_loopback {
    use super::RATE;
    use hbb_common::{anyhow::Result, bail, log};
    use std::{
        ffi::c_void,
        mem::{size_of, ManuallyDrop},
        sync::{
            atomic::{AtomicBool, AtomicU32, Ordering, Ordering::SeqCst},
            Arc, Mutex,
        },
        thread::JoinHandle,
    };
    use windows::{
        core::{GUID, HRESULT, IUnknown, IUnknown_Vtbl, Interface},
        Win32::{
            Foundation::{CloseHandle, E_NOINTERFACE, HANDLE, S_OK, WAIT_OBJECT_0},
            Media::Audio::{
                ActivateAudioInterfaceAsync, IActivateAudioInterfaceCompletionHandler,
                IActivateAudioInterfaceCompletionHandler_Vtbl, IAudioCaptureClient, IAudioClient,
                AUDCLNT_BUFFERFLAGS_SILENT, AUDCLNT_SHAREMODE_SHARED,
                AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM, AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
                AUDCLNT_STREAMFLAGS_LOOPBACK, AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                AUDIOCLIENT_ACTIVATION_PARAMS, AUDIOCLIENT_ACTIVATION_PARAMS_0,
                AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK, AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS,
                PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE,
                VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK, WAVEFORMATEX,
            },
            System::{
                Com::{
                    CoInitializeEx, CoUninitialize, IAgileObject, StructuredStorage::{
                        PROPVARIANT, PROPVARIANT_0, PROPVARIANT_0_0, PROPVARIANT_0_0_0,
                    }, BLOB, COINIT_MULTITHREADED,
                },
                Threading::{CreateEventW, GetCurrentProcessId, SetEvent, WaitForSingleObject},
                Variant::VT_BLOB,
            },
        },
    };

    const WAVE_FORMAT_IEEE_FLOAT: u16 = 3;
    /// Cap buffered samples (~0.5 s) so audio memory stays bounded if consumer pauses.
    const MAX_BUFFERED_SAMPLES: usize = RATE as usize;

    #[repr(C)]
    struct CompletionObj {
        vtbl: *const IActivateAudioInterfaceCompletionHandler_Vtbl,
        refs: AtomicU32,
        event: isize,
    }

    static COMPLETION_VTBL: IActivateAudioInterfaceCompletionHandler_Vtbl =
        IActivateAudioInterfaceCompletionHandler_Vtbl {
            base__: IUnknown_Vtbl {
                QueryInterface: completion_qi,
                AddRef: completion_add_ref,
                Release: completion_release,
            },
            ActivateCompleted: completion_activate_completed,
        };

    unsafe extern "system" fn completion_qi(
        this: *mut c_void,
        iid: *const GUID,
        interface: *mut *mut c_void,
    ) -> HRESULT {
        if interface.is_null() || iid.is_null() {
            return E_NOINTERFACE;
        }
        let id = *iid;
        if id == IUnknown::IID
            || id == IActivateAudioInterfaceCompletionHandler::IID
            || id == IAgileObject::IID
        {
            completion_add_ref(this);
            *interface = this;
            S_OK
        } else {
            *interface = std::ptr::null_mut();
            E_NOINTERFACE
        }
    }

    unsafe extern "system" fn completion_add_ref(this: *mut c_void) -> u32 {
        let obj = &*(this as *const CompletionObj);
        obj.refs.fetch_add(1, Ordering::Relaxed) + 1
    }

    unsafe extern "system" fn completion_release(this: *mut c_void) -> u32 {
        let obj = &*(this as *const CompletionObj);
        let prev = obj.refs.fetch_sub(1, Ordering::Release);
        if prev == 1 {
            std::sync::atomic::fence(Ordering::Acquire);
            drop(Box::from_raw(this as *mut CompletionObj));
        }
        prev - 1
    }

    unsafe extern "system" fn completion_activate_completed(
        this: *mut c_void,
        _operation: *mut c_void,
    ) -> HRESULT {
        let obj = &*(this as *const CompletionObj);
        let _ = SetEvent(HANDLE(obj.event as _));
        S_OK
    }

    unsafe fn make_completion(event: HANDLE) -> IActivateAudioInterfaceCompletionHandler {
        let ptr = Box::into_raw(Box::new(CompletionObj {
            vtbl: &COMPLETION_VTBL,
            refs: AtomicU32::new(1),
            event: event.0 as isize,
        }));
        IActivateAudioInterfaceCompletionHandler::from_raw(ptr as *mut c_void)
    }

    struct OwnedHandle(HANDLE);
    impl Drop for OwnedHandle {
        fn drop(&mut self) {
            unsafe {
                let _ = CloseHandle(self.0);
            }
        }
    }

    struct ComInit(bool);
    impl ComInit {
        fn enter() -> Self {
            let hr = unsafe { CoInitializeEx(None, COINIT_MULTITHREADED) };
            Self(hr.is_ok())
        }
    }
    impl Drop for ComInit {
        fn drop(&mut self) {
            if self.0 {
                unsafe { CoUninitialize() };
            }
        }
    }

    pub struct ProcessLoopback {
        stop: Arc<AtomicBool>,
        thread: Option<JoinHandle<()>>,
    }

    impl Drop for ProcessLoopback {
        fn drop(&mut self) {
            self.stop.store(true, SeqCst);
            if let Some(t) = self.thread.take() {
                t.join().ok();
            }
        }
    }

    impl ProcessLoopback {
        pub fn start(heard: Arc<Mutex<Vec<f32>>>, lost: Arc<AtomicBool>) -> Result<Self> {
            let stop = Arc::new(AtomicBool::new(false));
            let (tx, rx) = std::sync::mpsc::sync_channel::<Result<()>>(1);
            let stop_c = stop.clone();
            let thread = std::thread::Builder::new()
                .name("cast-sound-cap".into())
                .spawn(move || {
                    let _com = ComInit::enter();
                    match open_client() {
                        Ok((client, capture, event)) => {
                            let _ = tx.send(Ok(()));
                            pump(&client, &capture, &event, &heard, &stop_c, &lost);
                        }
                        Err(e) => {
                            let _ = tx.send(Err(e));
                        }
                    }
                })?;
            match rx.recv() {
                Ok(Ok(())) => Ok(Self { stop, thread: Some(thread) }),
                Ok(Err(e)) => {
                    thread.join().ok();
                    Err(e)
                }
                Err(_) => {
                    thread.join().ok();
                    bail!("process loopback thread exited before starting")
                }
            }
        }
    }

    fn open_client() -> Result<(IAudioClient, IAudioCaptureClient, OwnedHandle)> {
        unsafe {
            let done_event = OwnedHandle(CreateEventW(None, true, false, None)?);
            let mut params = AUDIOCLIENT_ACTIVATION_PARAMS {
                ActivationType: AUDIOCLIENT_ACTIVATION_TYPE_PROCESS_LOOPBACK,
                Anonymous: AUDIOCLIENT_ACTIVATION_PARAMS_0 {
                    ProcessLoopbackParams: AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS {
                        TargetProcessId: GetCurrentProcessId(),
                        ProcessLoopbackMode: PROCESS_LOOPBACK_MODE_EXCLUDE_TARGET_PROCESS_TREE,
                    },
                },
            };
            let prop = PROPVARIANT {
                Anonymous: PROPVARIANT_0 {
                    Anonymous: ManuallyDrop::new(PROPVARIANT_0_0 {
                        vt: VT_BLOB,
                        wReserved1: 0,
                        wReserved2: 0,
                        wReserved3: 0,
                        Anonymous: PROPVARIANT_0_0_0 {
                            blob: BLOB {
                                cbSize: size_of::<AUDIOCLIENT_ACTIVATION_PARAMS>() as u32,
                                pBlobData: &mut params as *mut _ as *mut u8,
                            },
                        },
                    }),
                },
            };
            let handler = make_completion(done_event.0);
            let op = ActivateAudioInterfaceAsync(
                VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK,
                &IAudioClient::IID,
                Some(&prop),
                &handler,
            )?;
            // Never run PropVariantClear on `prop` because `pBlobData` points to stack `params`.
            std::mem::forget(prop);
            if WaitForSingleObject(done_event.0, 5000) != WAIT_OBJECT_0 {
                bail!("ActivateAudioInterfaceAsync timed out");
            }
            let mut hr = windows::core::HRESULT(0);
            let mut unk: Option<IUnknown> = None;
            op.GetActivateResult(&mut hr, &mut unk)?;
            hr.ok()?;
            let client: IAudioClient = unk
                .ok_or_else(|| hbb_common::anyhow::anyhow!("no IAudioClient returned"))?
                .cast()?;
            let format = WAVEFORMATEX {
                wFormatTag: WAVE_FORMAT_IEEE_FLOAT,
                nChannels: 2,
                nSamplesPerSec: RATE,
                nAvgBytesPerSec: RATE * 8,
                nBlockAlign: 8,
                wBitsPerSample: 32,
                cbSize: 0,
            };
            let flags = AUDCLNT_STREAMFLAGS_LOOPBACK
                | AUDCLNT_STREAMFLAGS_EVENTCALLBACK
                | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM
                | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY;
            client.Initialize(AUDCLNT_SHAREMODE_SHARED, flags, 0, 0, &format, None)?;
            let ready_event = OwnedHandle(CreateEventW(None, false, false, None)?);
            client.SetEventHandle(ready_event.0)?;
            let capture: IAudioCaptureClient = client.GetService()?;
            client.Start()?;
            Ok((client, capture, ready_event))
        }
    }

    fn pump(
        client: &IAudioClient,
        capture: &IAudioCaptureClient,
        event: &OwnedHandle,
        heard: &Arc<Mutex<Vec<f32>>>,
        stop: &AtomicBool,
        lost: &AtomicBool,
    ) {
        while !stop.load(SeqCst) {
            unsafe {
                let _ = WaitForSingleObject(event.0, 20);
                if stop.load(SeqCst) {
                    break;
                }
                loop {
                    let next = match capture.GetNextPacketSize() {
                        Ok(n) => n,
                        Err(e) => {
                            log::debug!("cast: process loopback ended: {e}");
                            lost.store(true, SeqCst);
                            let _ = client.Stop();
                            return;
                        }
                    };
                    if next == 0 {
                        break;
                    }
                    let mut ptr = std::ptr::null_mut();
                    let mut frames = 0u32;
                    let mut flags = 0u32;
                    if let Err(e) = capture.GetBuffer(&mut ptr, &mut frames, &mut flags, None, None)
                    {
                        log::debug!("cast: process loopback buffer: {e}");
                        lost.store(true, SeqCst);
                        let _ = client.Stop();
                        return;
                    }
                    let samples = frames as usize * 2;
                    if samples > 0 {
                        let mut out = heard.lock().unwrap();
                        if flags & (AUDCLNT_BUFFERFLAGS_SILENT.0 as u32) != 0 || ptr.is_null() {
                            out.extend(std::iter::repeat(0.0f32).take(samples));
                        } else {
                            let slice = std::slice::from_raw_parts(ptr as *const f32, samples);
                            out.extend(slice.iter().map(|s| s.clamp(-1.0, 1.0)));
                        }
                        if out.len() > MAX_BUFFERED_SAMPLES {
                            let drop_n = (out.len() - MAX_BUFFERED_SAMPLES) & !1;
                            out.drain(..drop_n);
                        }
                    }
                    let _ = capture.ReleaseBuffer(frames);
                }
            }
        }
        unsafe {
            let _ = client.Stop();
        }
    }
}

#[cfg(windows)]
fn listen<T>(device: &cpal::Device, config: &cpal::StreamConfig, heard: Arc<std::sync::Mutex<Vec<f32>>>, lost: Arc<AtomicBool>) -> ResultType<cpal::Stream>
where
    T: cpal::SizedSample,
    f32: cpal::FromSample<T>,
{
    use cpal::{traits::DeviceTrait, FromSample};
    let channels = config.channels.max(1) as usize;
    let mut rate = Rate::new(config.sample_rate.0);
    Ok(device.build_input_stream(
        config,
        move |data: &[T], _: &cpal::InputCallbackInfo| {
            let mut out = heard.lock().unwrap();
            for f in data.chunks_exact(channels) {
                let of = |i: usize| f32::from_sample_(f[i]);
                // The middle of a surround sound has the voices.
                let middle = if channels >= 6 { of(2) * 0.7 } else { 0. };
                rate.put([of(0) + middle, of(1.min(channels - 1)) + middle], &mut out);
            }
        },
        move |e| {
            log::debug!("cast: sound: {e}");
            lost.store(true, SeqCst);
        },
        None,
    )?)
}

/// Another sample rate becomes ours.
#[cfg(any(windows, test))]
struct Rate {
    step: f64,
    at: f64,
    before: [f32; 2],
}

#[cfg(any(windows, test))]
impl Rate {
    fn new(from: u32) -> Self {
        Self { step: from as f64 / RATE as f64, at: 1., before: [0.; 2] }
    }

    fn put(&mut self, now: [f32; 2], out: &mut Vec<f32>) {
        while self.at <= 1. {
            let k = self.at as f32;
            out.extend([0, 1].map(|i| (self.before[i] + (now[i] - self.before[i]) * k).clamp(-1., 1.)));
            self.at += self.step;
        }
        self.at -= 1.;
        self.before = now;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn another_rate_becomes_ours() {
        for from in [44_100, 48_000, 96_000, 192_000] {
            let (mut r, mut out) = (Rate::new(from), vec![]);
            (0..from).for_each(|i| r.put([(i as f32 * 440. * std::f32::consts::TAU / from as f32).sin(), 0.5], &mut out));
            assert!((out.len() as i64 / 2 - RATE as i64).abs() < 3, "{from}: {}", out.len());
            let ups = out.chunks(2).map(|c| c[0]).collect::<Vec<_>>().windows(2).filter(|w| w[0] <= 0. && w[1] > 0.).count();
            assert!((438..=442).contains(&ups), "{from}: {ups} Hz");
        }
    }

    #[test]
    fn a_gap_becomes_silence() {
        let mut s = Shelf::new();
        assert_eq!(s.take(), vec![0.; PACKET * 2]);
        s.put(&vec![0.5; PACKET * 2 * 3]);
        for _ in 0..3 {
            assert_eq!(s.take(), vec![0.5; PACKET * 2]);
        }
        // One missed packet outputs silence but keeps flowing immediately when the next arrives.
        assert_eq!(s.take(), vec![0.; PACKET * 2]);
        s.put(&vec![0.25; PACKET * 2]);
        assert_eq!(s.take(), vec![0.25; PACKET * 2]);
        // Two missed packets reset to refill before flowing again.
        assert_eq!(s.take(), vec![0.; PACKET * 2]);
        assert_eq!(s.take(), vec![0.; PACKET * 2]);
        s.put(&vec![0.5; PACKET * 2]);
        assert_eq!(s.take(), vec![0.; PACKET * 2]);
        // It never gets longer and longer behind the picture.
        (0..100).for_each(|_| s.put(&vec![0.5; PACKET * 2]));
        assert!(s.all.len() <= s.most);
    }

    #[cfg(windows)]
    #[test]
    fn process_loopback_opens_on_windows() {
        let heard = Arc::new(std::sync::Mutex::new(Vec::new()));
        let lost = Arc::new(AtomicBool::new(false));
        let cap = win_loopback::ProcessLoopback::start(heard.clone(), lost.clone())
            .expect("Windows Process Loopback should open on Win10 2004+ / Win11");
        std::thread::sleep(Duration::from_millis(60));
        assert!(!lost.load(SeqCst));
        drop(cap);
    }
}
