//! Voice messages: recording one with the microphone, and playing one, also faster without a higher voice.
//! A message is an ordinary Ogg Opus file, so every player opens it.
use cpal::{
    traits::{DeviceTrait, HostTrait, StreamTrait},
    FromSample, SizedSample,
};
use hbb_common::{
    anyhow::{anyhow, Context},
    bail, lazy_static, log, ResultType,
};
use magnum_opus::{Application, Bitrate, Channels, Decoder, Encoder};
use serde_json::{json, Value};
use std::{
    path::Path,
    sync::{
        atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering::SeqCst},
        mpsc, Arc, Mutex,
    },
    time::Duration,
};

const RATE: usize = 48_000;
const FRAME: usize = RATE / 50;
/// What Opus puts in front of the first sample.
const SKIP: usize = 312;
const LONGEST: usize = 10 * 60;
const MOST_BYTES: u64 = 20 << 20;

#[derive(Default)]
struct Recorder {
    sound: Arc<Mutex<Vec<f32>>>,
    level: Arc<AtomicU32>,
    rate: usize,
    stop: Option<mpsc::Sender<()>>,
}

#[derive(Default)]
struct Player {
    path: String,
    now: Option<Arc<Playing>>,
}

struct Playing {
    sound: Vec<f32>,
    /// In thousandths.
    speed: AtomicU32,
    /// The place in the sound, in samples.
    at: AtomicU64,
    seek: AtomicU64,
    stop: AtomicBool,
    over: AtomicBool,
}

const NO_SEEK: u64 = u64::MAX;

lazy_static::lazy_static! {
    static ref RECORDER: Mutex<Recorder> = Default::default();
    static ref PLAYER: Mutex<Player> = Default::default();
}

/// What the window asks for: `{ "do": .., .. }`.
pub fn call(request: &str) -> String {
    let v: Value = serde_json::from_str(request).unwrap_or_default();
    let text = |k: &str| v[k].as_str().unwrap_or_default().to_owned();
    let done = match v["do"].as_str().unwrap_or_default() {
        "record" => record(),
        "level" => Ok(level()),
        "stop" => finish(&text("dir"), &text("name")),
        "cancel" => {
            *RECORDER.lock().unwrap() = Default::default();
            Ok(json!({ "ok": true }))
        }
        "play" => play(&text("path"), speed_of(&v), v["at"].as_u64().unwrap_or(0)),
        "speed" => {
            if let Some(p) = &PLAYER.lock().unwrap().now {
                p.speed.store(speed_of(&v), SeqCst);
            }
            Ok(json!({ "ok": true }))
        }
        "seek" => {
            if let Some(p) = &PLAYER.lock().unwrap().now {
                p.seek.store(v["at"].as_u64().unwrap_or(0) * RATE as u64 / 1000, SeqCst);
            }
            Ok(json!({ "ok": true }))
        }
        "pause" => {
            let mut p = PLAYER.lock().unwrap();
            let at = p.now.as_ref().map_or(0, |p| ms(p.at.load(SeqCst) as usize));
            stop_playing(&mut p);
            Ok(json!({ "ok": true, "at": at }))
        }
        "state" => Ok(state()),
        "info" => read(Path::new(&text("path"))).map(|s| json!({ "ok": true, "ms": ms(s.len()), "wave": wave(&s, 40) })),
        _ => Err(anyhow!("unknown")),
    };
    done.unwrap_or_else(|e| {
        log::error!("voice message: {e:#}");
        json!({ "error": e.to_string() })
    })
    .to_string()
}

fn ms(samples: usize) -> u64 {
    samples as u64 * 1000 / RATE as u64
}

fn speed_of(v: &Value) -> u32 {
    (v["speed"].as_f64().unwrap_or(1.).clamp(0.5, 5.) * 1000.) as u32
}

/// How loud each part is, between 0 and 1.
fn wave(sound: &[f32], parts: usize) -> Vec<f32> {
    if sound.is_empty() {
        return vec![0.; parts];
    }
    let all: Vec<f32> = (0..parts)
        .map(|i| {
            let part = &sound[i * sound.len() / parts..((i + 1) * sound.len() / parts).max(i * sound.len() / parts + 1).min(sound.len())];
            (part.iter().map(|s| s * s).sum::<f32>() / part.len().max(1) as f32).sqrt()
        })
        .collect();
    let most = all.iter().cloned().fold(0.001, f32::max);
    all.iter().map(|v| ((v / most) * 100.).round() / 100.).collect()
}

// ---- recording ----

/// The sounds of a stream only live in the thread that made them, so each one has its own.
fn in_thread(name: &str, start: impl FnOnce() -> ResultType<cpal::Stream> + Send + 'static, wait: impl FnOnce() + Send + 'static) -> ResultType<()> {
    let (tell, told) = mpsc::channel();
    std::thread::Builder::new().name(name.to_owned()).spawn(move || {
        let stream = start().and_then(|s| {
            s.play()?;
            Ok(s)
        });
        match stream {
            Ok(s) => {
                tell.send(Ok(())).ok();
                wait();
                drop(s);
            }
            Err(e) => {
                tell.send(Err(e)).ok();
            }
        }
    })?;
    told.recv_timeout(Duration::from_secs(8)).context("the sound device does not answer")?
}

macro_rules! each_format {
    ($format:expr, $build:ident ( $($arg:expr),* )) => {
        match $format {
            cpal::SampleFormat::I8 => $build::<i8>($($arg),*),
            cpal::SampleFormat::I16 => $build::<i16>($($arg),*),
            cpal::SampleFormat::I32 => $build::<i32>($($arg),*),
            cpal::SampleFormat::U8 => $build::<u8>($($arg),*),
            cpal::SampleFormat::U16 => $build::<u16>($($arg),*),
            cpal::SampleFormat::F32 => $build::<f32>($($arg),*),
            f => bail!("unsupported sound format {f:?}"),
        }
    };
}

fn input<T>(device: &cpal::Device, config: &cpal::StreamConfig, sound: Arc<Mutex<Vec<f32>>>, level: Arc<AtomicU32>) -> ResultType<cpal::Stream>
where
    T: SizedSample,
    f32: FromSample<T>,
{
    let (channels, most) = (config.channels.max(1) as usize, LONGEST * config.sample_rate.0 as usize);
    Ok(device.build_input_stream(
        config,
        move |data: &[T], _: &cpal::InputCallbackInfo| {
            let mut all = sound.lock().unwrap();
            let mut loud = 0f32;
            for f in data.chunks(channels) {
                let v = f.iter().map(|s| f32::from_sample_(*s)).sum::<f32>() / f.len() as f32;
                loud = loud.max(v.abs());
                if all.len() < most {
                    all.push(v);
                }
            }
            level.store((loud * 1000.) as u32, SeqCst);
        },
        |e| log::error!("microphone: {e}"),
        None,
    )?)
}

fn record() -> ResultType<Value> {
    stop_playing(&mut PLAYER.lock().unwrap());
    let mut r = RECORDER.lock().unwrap();
    *r = Default::default();
    let host = cpal::default_host();
    #[cfg(windows)]
    let chosen = crate::common::chosen_sound_device("sound-input", host.input_devices().ok());
    #[cfg(not(windows))]
    let chosen = None;
    let device =
        chosen.or_else(|| host.default_input_device()).context("no-microphone")?;
    let config = device.default_input_config().map_err(|_| anyhow!("no-microphone"))?;
    let (format, config): (_, cpal::StreamConfig) = (config.sample_format(), config.into());
    let rate = config.sample_rate.0 as usize;
    let (sound, level) = (Arc::<Mutex<Vec<f32>>>::default(), Arc::<AtomicU32>::default());
    let (stop, stopped) = mpsc::channel::<()>();
    let (s, l) = (sound.clone(), level.clone());
    in_thread("voice-record", move || each_format!(format, input(&device, &config, s, l)), move || {
        // Ends when the recorder is gone too.
        stopped.recv().ok();
    })?;
    *r = Recorder { sound, level, rate, stop: Some(stop) };
    Ok(json!({ "ok": true }))
}

fn level() -> Value {
    let r = RECORDER.lock().unwrap();
    let n = r.sound.lock().unwrap().len();
    json!({ "ok": r.stop.is_some(), "ms": n as u64 * 1000 / r.rate.max(1) as u64, "level": r.level.load(SeqCst) as f32 / 1000. })
}

fn finish(dir: &str, name: &str) -> ResultType<Value> {
    let r = std::mem::take(&mut *RECORDER.lock().unwrap());
    if r.stop.is_none() {
        bail!("not recording");
    }
    let sound = std::mem::take(&mut *r.sound.lock().unwrap());
    let mut sound = to_our_rate(sound, r.rate);
    if sound.len() < RATE / 4 {
        bail!("too short");
    }
    louder(&mut sound);
    let path = Path::new(dir).join(format!("{name}-{}s.ogg", (sound.len() + RATE / 2) / RATE));
    std::fs::create_dir_all(dir)?;
    std::fs::write(&path, encode(&sound)?)?;
    Ok(json!({ "ok": true, "path": path.to_string_lossy(), "ms": ms(sound.len()) }))
}

fn to_our_rate(sound: Vec<f32>, rate: usize) -> Vec<f32> {
    if rate == RATE || sound.is_empty() {
        return sound;
    }
    let step = rate as f64 / RATE as f64;
    (0..(sound.len() as f64 / step) as usize)
        .map(|i| {
            let at = i as f64 * step;
            let (a, b) = (sound[at as usize], sound[(at as usize + 1).min(sound.len() - 1)]);
            a + (b - a) * at.fract() as f32
        })
        .collect()
}

/// Many microphones are quiet. The loudest part gets close to the limit, and noise is not blown up.
fn louder(sound: &mut [f32]) {
    let most = sound.iter().fold(0f32, |m, s| m.max(s.abs()));
    if most > 0.01 && most < 0.8 {
        let by = (0.8 / most).min(8.);
        sound.iter_mut().for_each(|s| *s *= by);
    }
}

// ---- the file ----

fn crc(data: &[u8]) -> u32 {
    data.iter().fold(0u32, |mut c, b| {
        c ^= (*b as u32) << 24;
        for _ in 0..8 {
            c = if c & 0x8000_0000 != 0 { (c << 1) ^ 0x04c1_1db7 } else { c << 1 };
        }
        c
    })
}

/// One page of an Ogg file with whole packets in it.
fn page(kind: u8, position: u64, number: u32, packets: &[Vec<u8>]) -> Vec<u8> {
    let mut laces = vec![];
    for p in packets {
        laces.extend(std::iter::repeat(255u8).take(p.len() / 255));
        laces.push((p.len() % 255) as u8);
    }
    let mut b = b"OggS\0".to_vec();
    b.push(kind);
    b.extend(position.to_le_bytes());
    b.extend(0x4263_5631u32.to_le_bytes());
    b.extend(number.to_le_bytes());
    b.extend([0; 4]);
    b.push(laces.len() as u8);
    b.extend(laces);
    packets.iter().for_each(|p| b.extend(p));
    let sum = crc(&b);
    b[22..26].copy_from_slice(&sum.to_le_bytes());
    b
}

fn encode(sound: &[f32]) -> ResultType<Vec<u8>> {
    let mut e = Encoder::new(RATE as u32, Channels::Mono, Application::Voip)?;
    e.set_bitrate(Bitrate::Bits(32_000))?;
    let mut head = b"OpusHead\x01\x01".to_vec();
    head.extend((SKIP as u16).to_le_bytes());
    head.extend((RATE as u32).to_le_bytes());
    head.extend([0, 0, 0]);
    let mut tags = b"OpusTags".to_vec();
    tags.extend(12u32.to_le_bytes());
    tags.extend(b"Byte Connect");
    tags.extend(0u32.to_le_bytes());
    let mut out = page(2, 0, 0, &[head]);
    out.extend(page(0, 0, 1, &[tags]));
    let whole = sound.len() + SKIP;
    let frames = (whole + FRAME - 1) / FRAME;
    let (mut packets, mut number) = (vec![], 2);
    for i in 0..frames {
        let mut f = vec![0f32; FRAME];
        let from = (i * FRAME).min(sound.len());
        let part = &sound[from..(from + FRAME).min(sound.len())];
        f[..part.len()].copy_from_slice(part);
        packets.push(e.encode_vec_float(&f, 1275)?);
        let last = i + 1 == frames;
        if packets.len() == 40 || last {
            let position = ((i + 1) * FRAME).min(whole) as u64;
            out.extend(page(if last { 4 } else { 0 }, position, number, &packets));
            packets.clear();
            number += 1;
        }
    }
    Ok(out)
}

/// The sound of an Ogg Opus file as one voice. It may come from another device, so nothing is believed.
fn decode(data: &[u8]) -> ResultType<Vec<f32>> {
    let (mut packets, mut half, mut at, mut end) = (Vec::<Vec<u8>>::new(), vec![], 0, 0u64);
    while let Some(h) = data.get(at..at + 27) {
        if &h[..4] != b"OggS" {
            bail!("not a voice message");
        }
        end = u64::from_le_bytes(h[6..14].try_into().unwrap());
        let n = h[26] as usize;
        let laces = data.get(at + 27..at + 27 + n).context("cut off")?;
        at += 27 + n;
        for l in laces {
            half.extend_from_slice(data.get(at..at + *l as usize).context("cut off")?);
            at += *l as usize;
            if *l < 255 {
                packets.push(std::mem::take(&mut half));
            }
        }
    }
    let head = packets.first().filter(|h| h.len() >= 19 && h.starts_with(b"OpusHead")).context("not a voice message")?;
    let (channels, skip) = (head[9], u16::from_le_bytes([head[10], head[11]]) as usize);
    if !(1..=2).contains(&channels) {
        bail!("not a voice message");
    }
    let c = channels as usize;
    let mut d = Decoder::new(RATE as u32, if c == 2 { Channels::Stereo } else { Channels::Mono })?;
    let (mut out, mut b) = (vec![], vec![0f32; RATE * 120 / 1000 * c]);
    for p in packets.iter().skip(2) {
        // A lost one is not the end.
        let Ok(n) = d.decode_float(p, &mut b, false) else { continue };
        out.extend(b[..n * c].chunks(c).map(|f| f.iter().sum::<f32>() / c as f32));
        if out.len() > LONGEST * 6 * RATE {
            break;
        }
    }
    out.truncate(usize::try_from(end).unwrap_or(usize::MAX));
    Ok(out.split_off(skip.min(out.len())))
}

fn read(path: &Path) -> ResultType<Vec<f32>> {
    if std::fs::metadata(path)?.len() > MOST_BYTES {
        bail!("too long");
    }
    decode(&std::fs::read(path)?)
}

// ---- playing ----

/// Plays a sound faster without making it higher: it leaves out short pieces and joins the rest where the
/// waves fit (WSOLA).
struct Stretch {
    /// Where the next piece would be read.
    at: f64,
    /// How the last piece would go on.
    tail: Vec<f32>,
    ready: Vec<f32>,
    given: usize,
}

const PIECE: usize = RATE * 24 / 1000;
const LOOK: usize = RATE * 9 / 1000;

impl Stretch {
    fn new(at: usize) -> Self {
        Self { at: at as f64, tail: vec![], ready: vec![], given: 0 }
    }

    fn next(&mut self, sound: &[f32], speed: f64) -> Option<f32> {
        if self.given >= self.ready.len() && !self.fill(sound, speed) {
            return None;
        }
        self.given += 1;
        Some(self.ready[self.given - 1])
    }

    fn fill(&mut self, sound: &[f32], speed: f64) -> bool {
        let want = self.at as usize;
        if want >= sound.len() {
            return false;
        }
        let get = |i: usize| sound.get(i).copied().unwrap_or(0.);
        let start = if self.tail.is_empty() || (speed - 1.).abs() < 0.01 && self.ready.is_empty() { want } else { self.fits(sound, want) };
        self.ready.clear();
        self.given = 0;
        for i in 0..PIECE {
            let v = get(start + i);
            let k = i as f32 / PIECE as f32;
            self.ready.push(if self.tail.is_empty() { v } else { self.tail[i] * (1. - k) + v * k });
        }
        self.tail = (0..PIECE).map(|i| get(start + PIECE + i)).collect();
        self.at += PIECE as f64 * speed;
        true
    }

    /// The place near `want` that goes on like the last piece.
    fn fits(&self, sound: &[f32], want: usize) -> usize {
        let (mut best, mut most) = (want, f32::MIN);
        let mut try_at = |s: usize, step: usize| {
            let (mut sum, mut power) = (0f32, 1e-6f32);
            for i in (0..PIECE).step_by(step) {
                let v = sound.get(s + i).copied().unwrap_or(0.);
                sum += v * self.tail[i];
                power += v * v;
            }
            let fit = sum / power.sqrt();
            if fit > most {
                (best, most) = (s, fit);
            }
        };
        for s in (want.saturating_sub(LOOK)..=want + LOOK).step_by(8) {
            try_at(s, 8);
        }
        drop(try_at);
        let (near, mut most) = (best, f32::MIN);
        for s in near.saturating_sub(8)..=near + 8 {
            let fit: f32 = (0..PIECE).step_by(3).map(|i| sound.get(s + i).copied().unwrap_or(0.) * self.tail[i]).sum();
            if fit > most {
                (best, most) = (s, fit);
            }
        }
        best
    }
}

fn output<T>(device: &cpal::Device, config: &cpal::StreamConfig, p: Arc<Playing>) -> ResultType<cpal::Stream>
where
    T: SizedSample + FromSample<f32>,
{
    let channels = config.channels.max(1) as usize;
    let step = RATE as f64 / config.sample_rate.0 as f64;
    let mut s = Stretch::new(p.at.load(SeqCst) as usize);
    let (mut a, mut b, mut between) = (0f32, 0f32, 1f64);
    Ok(device.build_output_stream(
        config,
        move |data: &mut [T], _: &cpal::OutputCallbackInfo| {
            let speed = p.speed.load(SeqCst) as f64 / 1000.;
            let to = p.seek.swap(NO_SEEK, SeqCst);
            if to != NO_SEEK {
                s = Stretch::new(to as usize);
            }
            for f in data.chunks_mut(channels) {
                while between >= 1. {
                    between -= 1.;
                    a = b;
                    b = s.next(&p.sound, speed).unwrap_or_else(|| {
                        p.over.store(true, SeqCst);
                        0.
                    });
                }
                let v = a + (b - a) * between as f32;
                between += step;
                f.iter_mut().for_each(|o| *o = T::from_sample_(v));
            }
            p.at.store((s.at as u64).min(p.sound.len() as u64), SeqCst);
        },
        |e| log::error!("speaker: {e}"),
        None,
    )?)
}

fn stop_playing(p: &mut Player) {
    if let Some(now) = p.now.take() {
        now.stop.store(true, SeqCst);
    }
}

fn play(path: &str, speed: u32, at: u64) -> ResultType<Value> {
    let sound = read(Path::new(path))?;
    let from = (at * RATE as u64 / 1000).min(sound.len() as u64);
    let mut player = PLAYER.lock().unwrap();
    stop_playing(&mut player);
    let host = cpal::default_host();
    #[cfg(windows)]
    let chosen = crate::common::chosen_sound_device("sound-output", host.output_devices().ok());
    #[cfg(not(windows))]
    let chosen = None;
    let device = chosen.or_else(|| host.default_output_device()).context("no-speaker")?;
    let config = device.default_output_config().map_err(|_| anyhow!("no-speaker"))?;
    let (format, config): (_, cpal::StreamConfig) = (config.sample_format(), config.into());
    let now = Arc::new(Playing {
        speed: AtomicU32::new(speed),
        at: AtomicU64::new(from),
        seek: AtomicU64::new(NO_SEEK),
        stop: AtomicBool::new(false),
        over: AtomicBool::new(false),
        sound,
    });
    let (p, w) = (now.clone(), now.clone());
    in_thread("voice-play", move || each_format!(format, output(&device, &config, p)), move || {
        while !w.stop.load(SeqCst) && !w.over.load(SeqCst) {
            std::thread::sleep(Duration::from_millis(20));
        }
        if !w.stop.load(SeqCst) {
            // The last of it is still on its way to the speaker.
            std::thread::sleep(Duration::from_millis(250));
        }
    })?;
    let total = ms(now.sound.len());
    *player = Player { path: path.to_owned(), now: Some(now) };
    Ok(json!({ "ok": true, "ms": total }))
}

fn state() -> Value {
    let p = PLAYER.lock().unwrap();
    match &p.now {
        Some(n) => json!({ "ok": true, "playing": !n.over.load(SeqCst), "path": p.path, "at": ms(n.at.load(SeqCst) as usize), "ms": ms(n.sound.len()) }),
        None => json!({ "ok": true, "playing": false, "path": "" }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tone(hz: f32, secs: f32) -> Vec<f32> {
        (0..(RATE as f32 * secs) as usize).map(|i| (i as f32 * hz * std::f32::consts::TAU / RATE as f32).sin() * 0.5).collect()
    }

    /// How often the wave goes up through zero in a second.
    fn pitch(s: &[f32]) -> f32 {
        let n = s.windows(2).filter(|w| w[0] <= 0. && w[1] > 0.).count();
        n as f32 * RATE as f32 / s.len() as f32
    }

    #[test]
    fn a_message_comes_out_as_it_went_in() {
        for secs in [0.3, 1., 3.37] {
            let s = tone(300., secs);
            let file = encode(&s).unwrap();
            assert!(file.len() < (secs * 8000.) as usize + 600, "{} bytes", file.len());
            let back = decode(&file).unwrap();
            assert_eq!(back.len(), s.len());
            assert!((pitch(&back) - 300.).abs() < 8., "{}", pitch(&back));
        }
    }

    #[test]
    fn nonsense_from_another_device_is_refused() {
        let good = encode(&tone(300., 0.5)).unwrap();
        for bad in [&b""[..], b"OggS", b"RIFF0000WAVEfmt 0000000000000000", &good[..good.len() / 2], &good[..40]] {
            let _ = decode(bad);
        }
        assert!(decode(b"RIFF0000WAVEfmt 0000000000000000").is_err());
        let mut b = good.clone();
        for i in (30..b.len()).step_by(7) {
            b[i] ^= 0x55;
            let _ = decode(&b);
        }
    }

    #[test]
    fn faster_is_shorter_but_not_higher() {
        let s = tone(220., 4.);
        for speed in [1., 2., 3., 4., 5.] {
            let mut st = Stretch::new(0);
            let mut out = vec![];
            while let Some(v) = st.next(&s, speed) {
                out.push(v);
            }
            let ratio = s.len() as f64 / out.len() as f64;
            assert!((ratio / speed - 1.).abs() < 0.06, "x{speed} became x{ratio}");
            let body = &out[PIECE..out.len() - 2 * PIECE];
            assert!((pitch(body) - 220.).abs() < 12., "x{speed}: {} Hz", pitch(body));
        }
    }

    #[test]
    fn another_rate_changes_neither_length_nor_pitch() {
        let s: Vec<f32> = (0..44_100).map(|i| (i as f32 * 300. * std::f32::consts::TAU / 44_100.).sin()).collect();
        let out = to_our_rate(s, 44_100);
        assert!((out.len() as i64 - RATE as i64).abs() < 3 && (pitch(&out) - 300.).abs() < 3.);
    }

    #[test]
    fn the_wave_has_as_many_parts_as_asked() {
        assert_eq!(wave(&[], 40).len(), 40);
        assert_eq!(wave(&[0.5; 7], 40).len(), 40);
        let w = wave(&[tone(200., 0.5), vec![0.; RATE / 2]].concat(), 10);
        assert!(w[0] > 0.9 && w[9] < 0.05);
    }
}
