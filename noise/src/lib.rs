//! Takes the noise out of the microphone during a call. The WebRTC plugin of the app gives every ten
//! milliseconds of the voice to `process`, behind the echo canceller. Everything works at 48 kHz.

mod gate;
mod gru;
mod gtcrn;
mod resample;

use std::collections::VecDeque;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicI32, Ordering};
use std::sync::Mutex;
use std::time::Instant;

use resample::Resampler;

const RATE: usize = 48000;

/// The numbers that the app uses. Without noise suppression, and with the one of WebRTC itself, there is
/// nothing to do here.
pub const GATE: i32 = 2;
pub const RNNOISE: i32 = 3;
pub const GTCRN: i32 = 4;
pub const DEEP: i32 = 5;

pub trait Engine: Send {
    /// How many samples it wants at a time.
    fn hop(&self) -> usize;
    /// The voice between -1 and 1.
    fn run(&mut self, noisy: &[f32], clean: &mut [f32]) -> anyhow::Result<()>;
}

struct RnNoise(Box<nnnoiseless::DenoiseState<'static>>, Vec<f32>);

impl Engine for RnNoise {
    fn hop(&self) -> usize {
        480
    }
    fn run(&mut self, noisy: &[f32], clean: &mut [f32]) -> anyhow::Result<()> {
        self.1.clear();
        self.1.extend(noisy.iter().map(|v| v * 32768.0));
        self.0.process_frame(clean, &self.1);
        clean.iter_mut().for_each(|v| *v /= 32768.0);
        Ok(())
    }
}

/// DeepFilterNet3.
struct Deep(Box<df::tract::DfTract>);
// Everything in it belongs to it alone.
unsafe impl Send for Deep {}

impl Engine for Deep {
    fn hop(&self) -> usize {
        self.0.hop_size
    }
    fn run(&mut self, noisy: &[f32], clean: &mut [f32]) -> anyhow::Result<()> {
        let n = noisy.len();
        self.0.process(
            ndarray::ArrayView2::from_shape((1, n), noisy)?,
            ndarray::ArrayViewMut2::from_shape((1, n), clean)?,
        )?;
        Ok(())
    }
}

pub fn make(mode: i32) -> anyhow::Result<Option<Box<dyn Engine>>> {
    Ok(match mode {
        GATE => Some(Box::new(gate::Gate::default())),
        RNNOISE => Some(Box::new(RnNoise(nnnoiseless::DenoiseState::new(), Vec::new()))),
        GTCRN => Some(Box::new(gtcrn::Gtcrn::new()?)),
        DEEP => {
            let how = df::tract::RuntimeParams::default_with_ch(1)
                .with_thresholds(-15.0, 35.0, 35.0)
                .with_mask_reduce(df::tract::ReduceMask::MAX);
            Some(Box::new(Deep(Box::new(df::tract::DfTract::new(
                df::tract::DfParams::default(),
                &how,
            )?))))
        }
        _ => None,
    })
}

/// Fits the pieces of the call to those of the engine.
pub struct Voice {
    engine: Box<dyn Engine>,
    rate: usize,
    up: Option<Resampler>,
    down: Option<Resampler>,
    waiting: Vec<f32>,
    ready: VecDeque<f32>,
    clean: Vec<f32>,
    spent: f64,
    heard: f64,
}

impl Voice {
    pub fn new(engine: Box<dyn Engine>, rate: usize) -> Self {
        let hop = engine.hop();
        // What is not a whole number of pieces has to wait for the next one.
        let ahead = if rate != RATE { (hop + 240) * rate / RATE } else if hop % 480 == 0 { 0 } else { hop };
        Self {
            up: (rate != RATE).then(|| Resampler::new(rate, RATE)),
            down: (rate != RATE).then(|| Resampler::new(RATE, rate)),
            waiting: Vec::new(),
            ready: std::iter::repeat(0.0).take(ahead).collect(),
            clean: vec![0.0; hop],
            engine,
            rate,
            spent: 0.0,
            heard: 0.0,
        }
    }

    /// The sound between -1 and 1.
    pub fn process(&mut self, sound: &mut [f32]) -> anyhow::Result<()> {
        let start = Instant::now();
        match &mut self.up {
            Some(r) => r.run(sound, &mut self.waiting),
            None => self.waiting.extend_from_slice(sound),
        }
        let hop = self.clean.len();
        let mut from = 0;
        let mut made = Vec::new();
        while self.waiting.len() - from >= hop {
            self.engine.run(&self.waiting[from..from + hop], &mut self.clean)?;
            from += hop;
            match &mut self.down {
                Some(r) => r.run(&self.clean, &mut made),
                None => made.extend_from_slice(&self.clean),
            }
        }
        self.waiting.drain(..from);
        self.ready.extend(made);
        for v in sound.iter_mut() {
            *v = self.ready.pop_front().unwrap_or(0.0);
        }
        self.spent += start.elapsed().as_secs_f64();
        self.heard += sound.len() as f64 / self.rate as f64;
        Ok(())
    }

    /// Whether this device is not fast enough for it. The sound would break up.
    fn too_slow(&mut self) -> bool {
        if self.heard < 3.0 {
            return false;
        }
        let slow = self.spent > self.heard * 0.6;
        (self.spent, self.heard) = (0.0, 0.0);
        slow
    }
}

static MODE: AtomicI32 = AtomicI32::new(0);
/// What works in truth: it takes a moment to load, and a slow device gets an easier one.
static WORKS: AtomicI32 = AtomicI32::new(0);
static NEXT: Mutex<Option<(i32, Box<dyn Engine>)>> = Mutex::new(None);
static VOICE: Mutex<Option<Voice>> = Mutex::new(None);

pub fn set(mode: i32) {
    if MODE.swap(mode, Ordering::SeqCst) == mode {
        return;
    }
    if mode < GATE {
        *NEXT.lock().unwrap_or_else(|e| e.into_inner()) = None;
        *VOICE.lock().unwrap_or_else(|e| e.into_inner()) = None;
        WORKS.store(0, Ordering::SeqCst);
        return;
    }
    std::thread::spawn(move || {
        let made = catch_unwind(|| make(mode)).ok().and_then(|m| m.ok()).flatten();
        if MODE.load(Ordering::SeqCst) != mode {
            return;
        }
        match made {
            Some(e) => *NEXT.lock().unwrap_or_else(|e| e.into_inner()) = Some((mode, e)),
            None => {
                *NEXT.lock().unwrap_or_else(|e| e.into_inner()) = None;
                *VOICE.lock().unwrap_or_else(|e| e.into_inner()) = None;
                WORKS.store(0, Ordering::SeqCst);
            }
        }
    });
}

pub fn works() -> i32 {
    WORKS.load(Ordering::SeqCst)
}

/// Below this many dB the others hear nothing. `OFF` lets everything through.
static LIMIT: AtomicI32 = AtomicI32::new(OFF);
pub const OFF: i32 = -100;
/// In percent.
static GAIN: AtomicI32 = AtomicI32::new(100);
/// How loud the voice was just now, in dB, before the limit.
static LEVEL: AtomicI32 = AtomicI32::new(OFF);
static DOOR: Mutex<Option<gate::Gate>> = Mutex::new(None);

pub fn tune(limit: i32, gain: i32) {
    LIMIT.store(limit, Ordering::SeqCst);
    GAIN.store(gain.clamp(0, 400), Ordering::SeqCst);
    if limit <= OFF {
        if let Ok(mut door) = DOOR.lock() {
            *door = None;
        }
    }
}

pub fn level() -> i32 {
    LEVEL.load(Ordering::SeqCst)
}

/// Samples as WebRTC has them here: numbers of the size of 16 bits.
pub fn process(sound: &mut [f32], rate: usize) {
    if rate < 8000 || sound.is_empty() {
        return;
    }
    suppress(sound, rate);
    let gain = GAIN.load(Ordering::SeqCst) as f32 / 100.0;
    if gain != 1.0 {
        sound.iter_mut().for_each(|s| *s = (*s * gain).clamp(-32768.0, 32767.0));
    }
    let loud = gate::loudness(sound) - 90.3;
    LEVEL.store(loud.max(OFF as f32).round() as i32, Ordering::SeqCst);
    let limit = LIMIT.load(Ordering::SeqCst);
    let Ok(mut door) = DOOR.try_lock() else {
        return;
    };
    if limit <= OFF {
        *door = None;
    } else {
        door.get_or_insert_with(Default::default).pass(sound, loud, limit as f32);
    }
}

fn suppress(sound: &mut [f32], rate: usize) {
    if MODE.load(Ordering::SeqCst) < GATE {
        return;
    }
    let Ok(mut voice) = VOICE.try_lock() else {
        return;
    };
    if let Ok(mut next) = NEXT.try_lock() {
        if let Some((mode, e)) = next.take() {
            *voice = Some(Voice::new(e, rate));
            WORKS.store(mode, Ordering::SeqCst);
        }
    }
    let Some(v) = voice.as_mut() else {
        return;
    };
    if v.rate != rate {
        // Another microphone. The engine goes on as it is.
        if let Some(old) = voice.take() {
            *voice = Some(Voice::new(old.engine, rate));
        }
        return;
    }
    sound.iter_mut().for_each(|s| *s /= 32768.0);
    let good = catch_unwind(AssertUnwindSafe(|| v.process(sound))).map_or(false, |r| r.is_ok());
    sound.iter_mut().for_each(|s| *s = (*s * 32768.0).clamp(-32768.0, 32767.0));
    let slow = good && works() > RNNOISE && v.too_slow();
    if !good || slow {
        *voice = slow.then(|| make(RNNOISE).ok().flatten()).flatten().map(|e| Voice::new(e, rate));
        WORKS.store(if voice.is_some() { RNNOISE } else { 0 }, Ordering::SeqCst);
    }
}

// ---- for Windows ----

#[no_mangle]
pub extern "C" fn byte_noise_set(mode: i32) {
    set(mode);
}

#[no_mangle]
pub extern "C" fn byte_noise_tune(limit: i32, gain: i32) {
    tune(limit, gain);
}

#[no_mangle]
pub extern "C" fn byte_noise_works() -> i32 {
    works()
}

#[no_mangle]
pub extern "C" fn byte_noise_level() -> i32 {
    level()
}

/// # Safety
/// `sound` has `count` samples.
#[no_mangle]
pub unsafe extern "C" fn byte_noise_process(sound: *mut f32, count: i32, rate: i32) {
    if !sound.is_null() && count > 0 && rate > 0 {
        process(std::slice::from_raw_parts_mut(sound, count as usize), rate as usize);
    }
}

// ---- for Android ----

#[cfg(target_os = "android")]
mod android {
    use jni::objects::{JByteBuffer, JClass};
    use jni::sys::jint;
    use jni::JNIEnv;

    #[no_mangle]
    pub extern "system" fn Java_com_cloudwebrtc_webrtc_audio_VoiceCleaner_set(
        _: JNIEnv,
        _: JClass,
        mode: jint,
    ) {
        super::set(mode);
    }

    #[no_mangle]
    pub extern "system" fn Java_com_cloudwebrtc_webrtc_audio_VoiceCleaner_tune(
        _: JNIEnv,
        _: JClass,
        limit: jint,
        gain: jint,
    ) {
        super::tune(limit, gain);
    }

    #[no_mangle]
    pub extern "system" fn Java_com_cloudwebrtc_webrtc_audio_VoiceCleaner_level(
        _: JNIEnv,
        _: JClass,
    ) -> jint {
        super::level()
    }

    #[no_mangle]
    pub extern "system" fn Java_com_cloudwebrtc_webrtc_audio_VoiceCleaner_works(
        _: JNIEnv,
        _: JClass,
    ) -> jint {
        super::works()
    }

    #[no_mangle]
    pub extern "system" fn Java_com_cloudwebrtc_webrtc_audio_VoiceCleaner_clean(
        env: JNIEnv,
        _: JClass,
        sound: JByteBuffer,
        count: jint,
        rate: jint,
    ) {
        let (Ok(at), Ok(size)) =
            (env.get_direct_buffer_address(&sound), env.get_direct_buffer_capacity(&sound))
        else {
            return;
        };
        let count = (count.max(0) as usize).min(size / 4);
        if at.is_null() || at as usize % 4 != 0 || count == 0 || rate <= 0 {
            return;
        }
        super::process(
            unsafe { std::slice::from_raw_parts_mut(at as *mut f32, count) },
            rate as usize,
        );
    }
}

#[cfg(test)]
mod tests;
