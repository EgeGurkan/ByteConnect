//! What this device plays, as Opus packets of 10 ms. They follow the clock, so silence is sent too.
use super::stream::Stream;
use hbb_common::{log, ResultType};
use magnum_opus::{Application, Bitrate, Channels, Encoder};
use std::{
    collections::VecDeque,
    net::UdpSocket,
    sync::{
        atomic::{AtomicBool, Ordering::SeqCst},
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
    start: usize,
    most: usize,
}

impl Shelf {
    fn new() -> Self {
        Self { all: VecDeque::new(), flows: false, start: PACKET * 2 * 4, most: PACKET * 2 * 16 }
    }

    fn put(&mut self, sound: &[f32]) {
        self.all.extend(sound);
        if self.all.len() > self.most {
            // The clocks of the sound card and of the computer are not the same.
            let extra = (self.all.len() - self.start) & !1;
            self.all.drain(..extra);
        }
    }

    fn take(&mut self) -> Vec<f32> {
        if !self.flows && self.all.len() >= self.start {
            self.flows = true;
        }
        if self.flows && self.all.len() >= PACKET * 2 {
            return self.all.drain(..PACKET * 2).collect();
        }
        self.flows = false;
        vec![0.; PACKET * 2]
    }
}

pub fn run(stream: Arc<Stream>, socket: Arc<UdpSocket>, stop: Arc<AtomicBool>, start: Instant) -> ResultType<()> {
    let mut encoder = Encoder::new(RATE, Channels::Stereo, Application::Audio)?;
    encoder.set_bitrate(Bitrate::Bits(160_000))?;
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

/// What the speaker of Windows plays.
#[cfg(windows)]
struct Ear {
    heard: Arc<std::sync::Mutex<Vec<f32>>>,
    lost: Arc<AtomicBool>,
    stream: Option<cpal::Stream>,
    device: String,
    looked: Option<Instant>,
}

#[cfg(windows)]
impl Ear {
    fn new() -> Self {
        Self { heard: Default::default(), lost: Default::default(), stream: None, device: String::new(), looked: None }
    }

    fn hear(&mut self) -> Vec<f32> {
        if self.looked.map_or(true, |t| t.elapsed() > Duration::from_secs(3)) {
            self.looked = Some(Instant::now());
            if let Err(e) = self.open() {
                log::debug!("cast: no sound: {e}");
                self.stream = None;
            }
        }
        std::mem::take(&mut *self.heard.lock().unwrap())
    }

    /// Follows the user to other speakers.
    fn open(&mut self) -> ResultType<()> {
        use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
        use hbb_common::anyhow::Context;
        let device = cpal::default_host().default_output_device().context("no speaker")?;
        let name = device.name().unwrap_or_default();
        if self.stream.is_some() && self.device == name && !self.lost.swap(false, SeqCst) {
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
        s.put(&vec![0.5; PACKET * 2 * 4]);
        for _ in 0..4 {
            assert_eq!(s.take(), vec![0.5; PACKET * 2]);
        }
        assert_eq!(s.take(), vec![0.; PACKET * 2]);
        // It never gets longer and longer behind the picture.
        (0..100).for_each(|_| s.put(&vec![0.5; PACKET * 2]));
        assert!(s.all.len() <= s.most);
    }
}
