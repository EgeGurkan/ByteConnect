//! Shows the screen of this device on a TV with Chromecast. It speaks the protocol itself (Cast Streaming), so
//! no browser runs for it. One cast at a time.
mod find;
mod picture;
mod sound;
mod stream;
mod talk;

use hbb_common::{lazy_static, log, sodiumoxide};
use picture::{Canvas, Codec, Coder};
use serde_json::{json, Value};
use std::{
    net::SocketAddr,
    sync::{
        atomic::{AtomicBool, AtomicU32, Ordering::Relaxed, Ordering::SeqCst},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};
use stream::Stream;
use talk::{Talk, CONNECTION, HEARTBEAT, ME, PLATFORM, RECEIVER, WEBRTC};

/// The app on the receiver that shows a mirrored screen. Every one has it.
const APP: &str = "0F5096E8";
/// How far the TV is behind. It uses the time to ask for lost packets again.
const DELAY: u32 = 400;
const SOUND_KBPS: u32 = 256;
const SOUND_KBPS_OPTIONS: [u32; 4] = [64, 128, 256, 384];

pub(crate) fn configured_sound_kbps() -> u32 {
    hbb_common::config::LocalConfig::get_option("audio-bitrate")
        .trim()
        .parse::<u32>()
        .ok()
        .filter(|v| SOUND_KBPS_OPTIONS.contains(v))
        .unwrap_or(SOUND_KBPS)
}

fn step_down_sound_kbps(cur: u32) -> u32 {
    match cur {
        384.. => 256,
        256..=383 => 128,
        _ => 64,
    }
}

fn step_up_sound_kbps(cur: u32, max: u32) -> u32 {
    let next = match cur {
        0..=64 => 128,
        65..=128 => 256,
        _ => 384,
    };
    next.min(max.clamp(64, 384))
}

#[derive(Debug, Clone, Default, PartialEq)]
struct Wish {
    name: String,
    w: usize,
    h: usize,
    fps: u32,
    sound: bool,
    display: String,
}

/// What the window shows about the cast.
#[derive(Default)]
struct Status {
    /// "", "connecting", "live" or "ended".
    phase: &'static str,
    error: &'static str,
    wish: Wish,
    codec: &'static str,
    kbps: u32,
    /// Pictures of the last second.
    pictures: u32,
    began: Option<Instant>,
}

type Shared = Arc<Mutex<Status>>;

#[derive(Default)]
struct Now {
    status: Shared,
    stop: Arc<AtomicBool>,
}

lazy_static::lazy_static! {
    static ref NOW: Mutex<Now> = Default::default();
}

/// What the window asks for: `{ "do": .., .. }`.
pub fn call(request: &str) -> String {
    let v: Value = serde_json::from_str(request).unwrap_or_default();
    match v["do"].as_str().unwrap_or_default() {
        "find" => {
            know_card();
            let ms = v["ms"].as_u64().unwrap_or(2500).clamp(300, 8000);
            json!({
                "receivers": find::search(Duration::from_millis(ms)).iter().map(|r| r.json()).collect::<Vec<_>>(),
                "displays": picture::displays().iter().map(|d| json!({ "name": d.name, "w": d.w, "h": d.h, "primary": d.primary })).collect::<Vec<_>>(),
            })
        }
        "start" => start(&v),
        "stop" => {
            NOW.lock().unwrap().stop.store(true, SeqCst);
            json!({ "ok": true })
        }
        _ => state(),
    }
    .to_string()
}

/// The service has tried what the graphics card can encode. The window only knows it when it asks.
fn know_card() {
    #[cfg(all(windows, feature = "hwcodec"))]
    {
        if !crate::platform::is_installed() {
            scrap::hwcodec::start_check_process();
            return;
        }
        for _ in 0..4 {
            match crate::ipc::get_hwcodec_config_from_server() {
                Ok(()) => return,
                Err(e) => log::debug!("cast: the graphics card is not known yet: {e}"),
            }
            std::thread::sleep(Duration::from_millis(100));
        }
    }
}

fn state() -> Value {
    let now = NOW.lock().unwrap();
    let s = now.status.lock().unwrap();
    json!({
        "phase": s.phase, "error": s.error, "name": s.wish.name, "w": s.wish.w, "h": s.wish.h, "fps": s.wish.fps,
        "sound": s.wish.sound, "codec": s.codec, "kbps": s.kbps, "pictures": s.pictures,
        "seconds": s.began.map_or(0, |b| b.elapsed().as_secs()),
    })
}

fn wish(v: &Value) -> Wish {
    let number = |k: &str, or: u64, low: u64, high: u64| v[k].as_u64().unwrap_or(or).clamp(low, high);
    Wish {
        name: v["name"].as_str().unwrap_or_default().to_owned(),
        w: number("w", 1920, 320, 3840) as usize & !1,
        h: number("h", 1080, 180, 2160) as usize & !1,
        fps: number("fps", 30, 5, 60) as u32,
        sound: v["sound"].as_bool().unwrap_or(true),
        display: v["display"].as_str().unwrap_or_default().to_owned(),
    }
}

fn start(v: &Value) -> Value {
    let to = v["ip"].as_str().and_then(|ip| ip.parse().ok()).map(|ip| SocketAddr::new(ip, v["port"].as_u64().unwrap_or(8009) as u16));
    let Some(to) = to else { return json!({ "error": "cast-unreachable" }) };
    let mut now = NOW.lock().unwrap();
    // One that runs ends by itself.
    now.stop.store(true, SeqCst);
    let wish = wish(v);
    let status: Shared = Arc::new(Mutex::new(Status { phase: "connecting", wish: wish.clone(), ..Default::default() }));
    let stop = Arc::<AtomicBool>::default();
    *now = Now { status: status.clone(), stop: stop.clone() };
    drop(now);
    let done = std::thread::Builder::new().name("cast".into()).spawn(move || {
        let _awake = crate::platform::get_wakelock(true);
        know_card();
        let end = match Talk::open(to) {
            Ok(talk) => {
                let display = wish.display.clone();
                session(talk, to, wish, status.clone(), stop.clone(), move || Box::new(picture::Eye::new(&display)))
            }
            Err(e) => {
                log::info!("cast: the receiver cannot be reached: {e}");
                Err("cast-unreachable")
            }
        };
        stop.store(true, SeqCst);
        let mut s = status.lock().unwrap();
        s.phase = "ended";
        s.error = end.err().unwrap_or_default();
        log::info!("cast ended: {:?}", s.error);
        drop(s);
        // The next one may have begun already.
        #[cfg(target_os = "android")]
        if Arc::ptr_eq(&NOW.lock().unwrap().status, &status) {
            scrap::android::call_main_service_set_by_name("cast_over", None, None).ok();
        }
    });
    match done {
        Ok(_) => json!({ "ok": true }),
        Err(_) => json!({ "error": "cast-unreachable" }),
    }
}

/// Something that sees the screen.
trait Sight {
    /// Whether the picture is another one now.
    fn look(&mut self, canvas: &mut Canvas) -> bool;
    fn seen(&self) -> bool;
    /// There will be no more pictures.
    fn over(&self) -> bool;
}

impl Sight for picture::Eye {
    fn look(&mut self, canvas: &mut Canvas) -> bool {
        self.look(canvas)
    }
    fn seen(&self) -> bool {
        self.seen()
    }
    fn over(&self) -> bool {
        self.over()
    }
}

/// kbit/s that look good on a TV and still fit through a common Wi-Fi.
fn speed_for(w: usize, h: usize, fps: u32) -> u32 {
    let pixels = (w * h) as f64 / (1920. * 1080.);
    let more = if fps > 30 { 1.5 } else { 1. };
    (6500. * pixels.powf(0.75) * more) as u32
}

fn offer(streams: &[(Arc<Stream>, Option<Codec>)], w: &Wish, sound_kbps: u32) -> Value {
    let list: Vec<Value> = streams
        .iter()
        .enumerate()
        .map(|(i, (s, codec))| {
            let mut v = json!({
                "index": i, "rtpProfile": "cast", "rtpPayloadType": s.payload, "ssrc": s.ssrc, "targetDelay": DELAY,
                "aesKey": hex::encode(s.key), "aesIvMask": hex::encode(s.mask), "timeBase": format!("1/{}", s.clock),
                "receiverRtcpEventLog": false,
            });
            match codec {
                None => {
                    v["type"] = "audio_source".into();
                    v["codecName"] = "opus".into();
                    v["bitRate"] = (sound_kbps * 1000).into();
                    v["channels"] = 2.into();
                }
                Some(c) => {
                    v["type"] = "video_source".into();
                    v["codecName"] = c.name().into();
                    v["maxFrameRate"] = format!("{}000/1000", w.fps).into();
                    v["maxBitRate"] = (speed_for(w.w, w.h, w.fps) * 1000).into();
                    v["resolutions"] = json!([{ "width": w.w, "height": w.h }]);
                    v["errorRecoveryMode"] = "castv2".into();
                    v["protection"] = "".into();
                    if *c == Codec::H264 {
                        v["profile"] = "main".into();
                        v["level"] = level(w).into();
                    }
                }
            }
            v
        })
        .collect();
    json!({ "castMode": "mirroring", "supportedStreams": list })
}

fn level(w: &Wish) -> &'static str {
    match w.w * w.h * w.fps as usize {
        n if n <= 1280 * 720 * 30 => "3.1",
        n if n <= 1920 * 1088 * 30 => "4",
        n if n <= 1920 * 1088 * 60 => "4.2",
        n if n <= 3840 * 2160 * 30 => "5.1",
        _ => "5.2",
    }
}

/// `60`, `"60"` or `"60000/1001"`.
fn rate_of(v: &Value) -> Option<f64> {
    let n = v.as_f64().or_else(|| {
        let s = v.as_str()?;
        let (a, b) = s.split_once('/').unwrap_or((s, "1"));
        Some(a.trim().parse::<f64>().ok()? / b.trim().parse::<f64>().ok()?)
    })?;
    (n.is_finite() && n >= 1.).then_some(n)
}

/// What the receiver can show: some only know 1080p, or 30 pictures per second.
fn limit(w: &mut Wish, answer: &Value, sound_kbps: u32) -> u32 {
    let video = &answer["constraints"]["video"];
    let most = &video["maxDimensions"];
    if let (Some(mw), Some(mh)) = (most["width"].as_u64(), most["height"].as_u64()) {
        let by = (mw as f64 / w.w as f64).min(mh as f64 / w.h as f64);
        if by < 1. && mw >= 320 && mh >= 180 {
            w.w = (w.w as f64 * by) as usize & !1;
            w.h = (w.h as f64 * by) as usize & !1;
        }
    }
    if let Some(fps) = rate_of(&most["frameRate"]) {
        w.fps = w.fps.min(fps.round() as u32).max(5);
    }
    if let Some(pixels) = video["maxPixelsPerSecond"].as_f64().filter(|p| *p >= 1.) {
        w.fps = w.fps.min((pixels / (w.w * w.h) as f64) as u32).max(5);
    }
    let most = video["maxBitRate"].as_u64().map_or(u32::MAX, |b| (b / 1000) as u32).max(500);
    // Keep headroom for the dedicated audio stream so higher video quality never squeezes sound.
    let audio_reserve = if w.sound { sound_kbps + 40 } else { 0 };
    let cap = if most == u32::MAX { most } else { most.saturating_sub(audio_reserve).max(500) };
    speed_for(w.w, w.h, w.fps).min(cap)
}

type End = Result<(), &'static str>;

struct Control {
    talk: Talk,
    stop: Arc<AtomicBool>,
    heard: Instant,
    asked: Instant,
    /// Of the app on the receiver.
    session: String,
    address: String,
    me: String,
}

impl Control {
    fn say(&mut self, to_app: bool, space: &str, body: Value) -> End {
        let (from, to) = if to_app { (self.me.clone(), self.address.clone()) } else { (ME.to_owned(), PLATFORM.to_owned()) };
        self.talk.say(&from, &to, space, body).map_err(|e| {
            log::info!("cast: {e}");
            "cast-lost"
        })
    }

    /// The next message. `Err("")` when the user has stopped it.
    fn hear(&mut self) -> Result<Option<talk::Message>, &'static str> {
        if self.stop.load(SeqCst) {
            return Err("");
        }
        if self.asked.elapsed() > Duration::from_secs(5) {
            self.asked = Instant::now();
            self.say(false, HEARTBEAT, json!({ "type": "PING" }))?;
        }
        if self.heard.elapsed() > Duration::from_secs(16) {
            return Err("cast-lost");
        }
        let m = self.talk.hear().map_err(|e| {
            log::info!("cast: {e}");
            "cast-lost"
        })?;
        if m.is_some() {
            self.heard = Instant::now();
        }
        Ok(m)
    }

    fn launch(&mut self) -> End {
        self.say(false, CONNECTION, json!({ "type": "CONNECT", "origin": {} }))?;
        self.say(false, RECEIVER, json!({ "type": "LAUNCH", "requestId": 1, "appId": APP, "language": "en-US", "supportedAppTypes": ["WEB"] }))?;
        let since = Instant::now();
        while since.elapsed() < Duration::from_secs(40) {
            let Some(m) = self.hear()? else { continue };
            if m.space != RECEIVER {
                continue;
            }
            match m.kind() {
                "RECEIVER_STATUS" => {
                    if let Some(app) = app_in(&m.body) {
                        let get = |k: &str| app[k].as_str().unwrap_or_default().to_owned();
                        (self.session, self.address) = (get("sessionId"), get("transportId"));
                        if !self.session.is_empty() && !self.address.is_empty() {
                            return self.say(true, CONNECTION, json!({ "type": "CONNECT", "origin": {} }));
                        }
                    }
                }
                "LAUNCH_ERROR" | "INVALID_REQUEST" => {
                    log::info!("cast: refused: {}", m.body);
                    return Err("cast-refused");
                }
                _ => {}
            }
        }
        Err("cast-no-answer")
    }

    fn agree(&mut self, offer: Value) -> Result<Value, &'static str> {
        self.say(true, WEBRTC, json!({ "type": "OFFER", "seqNum": 2, "offer": offer }))?;
        let since = Instant::now();
        while since.elapsed() < Duration::from_secs(15) {
            let Some(m) = self.hear()? else { continue };
            self.gone(&m)?;
            if m.space == WEBRTC && m.kind() == "ANSWER" {
                if m.body["result"] != "ok" || !m.body["answer"].is_object() {
                    log::info!("cast: refused: {}", m.body);
                    return Err("cast-refused");
                }
                return Ok(m.body["answer"].clone());
            }
        }
        Err("cast-no-answer")
    }

    /// Somebody has ended it on the TV, or something else is shown there now.
    fn gone(&self, m: &talk::Message) -> End {
        let closed = m.space == CONNECTION && m.kind() == "CLOSE" && m.from == self.address;
        let other = m.space == RECEIVER && m.kind() == "RECEIVER_STATUS" && app_in(&m.body).map_or(true, |a| a["sessionId"] != self.session.as_str());
        if closed || other {
            return Err("cast-ended-there");
        }
        Ok(())
    }

    /// The TV goes back to what it showed before.
    fn leave(&mut self) {
        if self.session.is_empty() {
            return;
        }
        let session = self.session.clone();
        self.say(false, RECEIVER, json!({ "type": "STOP", "requestId": 3, "sessionId": session })).ok();
        self.say(true, CONNECTION, json!({ "type": "CLOSE" })).ok();
        // It should get there before the line is cut.
        let since = Instant::now();
        while since.elapsed() < Duration::from_millis(400) && self.talk.hear().is_ok() {}
    }
}

fn app_in(body: &Value) -> Option<&Value> {
    body["status"]["applications"].as_array()?.iter().find(|a| a["appId"] == APP)
}

fn session(talk: Talk, to: SocketAddr, wish: Wish, status: Shared, stop: Arc<AtomicBool>, sight: impl FnOnce() -> Box<dyn Sight> + Send + 'static) -> End {
    let me = format!("sender-{}", sodiumoxide::randombytes::randombytes_uniform(1_000_000));
    let now = Instant::now();
    let mut c = Control { talk, stop, heard: now, asked: now, session: String::new(), address: String::new(), me };
    let done = c.launch().and_then(|_| cast(&mut c, to, wish, status, sight));
    c.leave();
    match done {
        Err("") => Ok(()),
        other => other,
    }
}

fn cast(c: &mut Control, to: SocketAddr, mut wish: Wish, status: Shared, sight: impl FnOnce() -> Box<dyn Sight> + Send + 'static) -> End {
    // The smaller number is the more important one.
    let number = |from: u32| from + sodiumoxide::randombytes::randombytes_uniform(40_000);
    let mut streams: Vec<(Arc<Stream>, Option<Codec>)> = vec![];
    // Android TV wants these payload types, whatever is in them. The others do not care.
    if wish.sound {
        streams.push((Arc::new(Stream::new(number(1), 127, sound::RATE).with_nudge(Duration::from_millis(40))), None));
    }
    let first = number(50_001);
    for (i, codec) in picture::codecs(wish.w, wish.h, wish.fps).into_iter().enumerate() {
        streams.push((Arc::new(Stream::new(first + i as u32, 96, 90_000)), Some(codec)));
    }
    let sound_kbps = configured_sound_kbps();
    let answer = c.agree(offer(&streams, &wish, sound_kbps))?;
    let list = |k: &str| answer[k].as_array().map_or(vec![], |a| a.iter().filter_map(|v| v.as_u64()).collect::<Vec<_>>());
    let mut chosen = vec![];
    for (index, theirs) in list("sendIndexes").into_iter().zip(list("ssrcs")) {
        if let Some((s, codec)) = streams.get(index as usize) {
            s.starts(theirs as u32);
            chosen.push((s.clone(), *codec));
        }
    }
    let port = answer["udpPort"].as_u64().and_then(|p| u16::try_from(p).ok()).filter(|p| *p != 0);
    let (Some(port), Some((video, Some(codec)))) = (port, chosen.iter().find(|(_, c)| c.is_some()).cloned()) else {
        return Err("cast-refused");
    };
    let audio = chosen.iter().find(|(_, c)| c.is_none()).map(|(s, _)| s.clone());
    let kbps = limit(&mut wish, &answer, sound_kbps);
    wish.sound = audio.is_some();
    log::info!("cast: {}x{} {} fps, {}, {kbps} kbit/s, sound: {} ({sound_kbps} kbit/s)", wish.w, wish.h, wish.fps, codec.name(), wish.sound);
    let socket = Arc::new(stream::socket(SocketAddr::new(to.ip(), port)).map_err(|_| "cast-unreachable")?);
    {
        let mut s = status.lock().unwrap();
        s.wish = wish.clone();
        s.codec = codec.name();
    }
    let over = Arc::<AtomicBool>::default();
    let why = Arc::new(Mutex::new(None::<&'static str>));
    let start = Instant::now();
    let mut threads = vec![];
    let mut spawn = |name: &str, f: Box<dyn FnOnce() + Send>| threads.extend(std::thread::Builder::new().name(name.into()).spawn(f).ok());
    let all: Vec<_> = chosen.iter().map(|(s, _)| s.clone()).collect();
    spawn("cast-listen", Box::new({ let (s, o) = (socket.clone(), over.clone()); move || stream::listen(s, all, o) }));
    let sound_target = Arc::new(AtomicU32::new(sound_kbps));
    if let Some(audio) = audio.clone() {
        let (s, o, target) = (socket.clone(), over.clone(), sound_target.clone());
        spawn("cast-sound", Box::new(move || {
            if let Err(e) = sound::run(audio, s, o, start, target) {
                // The picture goes on without it.
                log::error!("cast: no sound: {e}");
            }
        }));
    }
    spawn("cast-picture", Box::new({
        let (o, why, status, video, audio, target) = (over.clone(), why.clone(), status.clone(), video.clone(), audio.clone(), sound_target.clone());
        move || {
            let mut eye = sight();
            if let Err(e) = pictures(&mut *eye, codec, &wish, kbps, &video, audio.as_deref(), sound_kbps, &target, &socket, &o, start, &status) {
                *why.lock().unwrap() = Some(e);
            }
        }
    }));
    let end = loop {
        match c.hear() {
            Err(e) => break Err(e),
            Ok(Some(m)) => {
                if let Err(e) = c.gone(&m) {
                    break Err(e);
                }
            }
            Ok(None) => {}
        }
        if let Some(e) = *why.lock().unwrap() {
            break Err(e);
        }
    };
    over.store(true, SeqCst);
    threads.into_iter().for_each(|t| {
        t.join().ok();
    });
    end
}

fn pictures(eye: &mut dyn Sight, codec: Codec, w: &Wish, kbps: u32, video: &Stream, audio: Option<&Stream>, sound_cap_kbps: u32, sound_target: &AtomicU32, socket: &std::net::UdpSocket, over: &AtomicBool, start: Instant, status: &Shared) -> End {
    let step = Duration::from_secs_f64(1. / w.fps as f64);
    // As many pictures as the TV holds back, and a few on their way.
    let room = (w.fps * DELAY / 1000 + 4) as i64;
    let mut canvas = Canvas::new(w.w, w.h);
    let (mut yuv, mut spare) = (vec![], vec![]);
    let mut coder: Option<Coder> = None;
    let (mut now_kbps, mut calm, mut jam) = (kbps, 0, 0);
    let mut audio_again = audio.map_or(0, |a| a.sent().1);
    let (mut sound_now, mut sound_bad, mut sound_calm) = (sound_cap_kbps, 0u32, 0u32);
    let (mut fresh, mut sent_at, mut last_ms, mut fails, mut clear) = (false, Instant::now(), -1i64, 0, Instant::now());
    // A picture that did not come out of the encoder yet, and small repairs after a change.
    let mut owed = 0;
    let mut next = Instant::now();
    let (mut second, mut count, mut octets) = (Instant::now(), 0, 0u32);
    while !over.load(SeqCst) {
        next += step;
        match next.checked_duration_since(Instant::now()) {
            Some(rest) => std::thread::sleep(rest),
            // It cannot follow. The missing ones are left out.
            None if next.elapsed() > step * 3 => next = Instant::now(),
            // Windows sometimes wakes up late. The next one comes sooner for that.
            None => {}
        }
        fresh |= eye.look(&mut canvas);
        if eye.over() || !eye.seen() && start.elapsed() > Duration::from_secs(20) {
            return Err("cast-no-picture");
        }
        if !eye.seen() {
            continue;
        }
        if second.elapsed() >= Duration::from_secs(1) {
            let bytes = video.sent().0;
            {
                let mut s = status.lock().unwrap();
                (s.pictures, s.kbps) = (count, (bytes.wrapping_sub(octets) as f64 / 125. / second.elapsed().as_secs_f64()) as u32);
            }
            (second, count, octets) = (Instant::now(), 0, bytes);
            // Audio always has priority: if audio queues up or retransmits, video yields bandwidth first.
            let (audio_stressed, audio_severe) = audio.map_or((false, false), |a| {
                let again = a.sent().1;
                let lost = again.saturating_sub(audio_again);
                audio_again = again;
                let open = a.open();
                (open > 15 || lost > 0, open > 25 || lost >= 3)
            });
            // The network decides how much fits.
            let was = now_kbps;
            let video_jammed = jam > w.fps / 10;
            if video_jammed || audio_stressed {
                (now_kbps, calm) = ((now_kbps * 7 / 10).max(kbps / 6).max(300), 0);
            } else {
                calm += 1;
                if calm >= 5 && now_kbps < kbps {
                    (now_kbps, calm) = ((now_kbps * 6 / 5).min(kbps), 2);
                }
            }
            if audio.is_some() {
                // Only lower audio bitrate once video has already yielded or audio itself is heavily backed up.
                if audio_severe || (audio_stressed && now_kbps <= kbps / 2) {
                    sound_bad += 1;
                    sound_calm = 0;
                    if sound_bad >= 2 {
                        let next_sound = step_down_sound_kbps(sound_now);
                        if next_sound != sound_now {
                            sound_now = next_sound;
                            sound_target.store(sound_now, Relaxed);
                        }
                        sound_bad = 0;
                    }
                } else if !video_jammed && !audio_stressed {
                    sound_bad = 0;
                    sound_calm += 1;
                    if sound_calm >= 6 && sound_now < sound_cap_kbps {
                        sound_now = step_up_sound_kbps(sound_now, sound_cap_kbps);
                        sound_target.store(sound_now, Relaxed);
                        sound_calm = 0;
                    }
                }
            }
            jam = 0;
            if was != now_kbps {
                log::debug!("cast: {now_kbps} kbit/s");
                if let Some(c) = &mut coder {
                    c.set_kbps(now_kbps);
                }
            }
        }
        // A still picture is repeated now and then: it gets sharper, and the TV sees that this side is there.
        let still = sent_at.elapsed() > Duration::from_millis(if owed > 0 { 0 } else { 400 });
        if !fresh && !still && coder.is_some() {
            continue;
        }
        if video.full(room) {
            jam += 1;
            if clear.elapsed() > Duration::from_secs(12) {
                return Err("cast-lost");
            }
            continue;
        }
        clear = Instant::now();
        if video.take_wants_key() {
            // A new encoder begins with a whole picture.
            coder = None;
        }
        if coder.is_none() {
            match Coder::new(codec, w.w, w.h, now_kbps, w.fps) {
                Ok(c) => coder = Some(c),
                Err(e) => {
                    log::error!("cast: {e}");
                    return Err("cast-encoder");
                }
            }
        }
        let Some(c) = &mut coder else { continue };
        let ms = (start.elapsed().as_millis() as i64).max(last_ms + 1);
        last_ms = ms;
        let out = match c.encode(&canvas, &mut yuv, &mut spare, ms) {
            Ok(out) => out,
            Err(e) => {
                log::error!("cast: {e}");
                fails += 1;
                if fails > 5 {
                    return Err("cast-encoder");
                }
                coder = None;
                continue;
            }
        };
        owed = if out.is_empty() { (owed + 1).min(5) } else if fresh { 2 } else { (owed - 1).max(0) };
        fresh = false;
        sent_at = Instant::now();
        for (whole, at, data) in out {
            fails = 0;
            count += 1;
            let seen = start + Duration::from_millis(at.max(0) as u64);
            // Pace video smoothly so large keyframes never flood Wi-Fi queues or delay audio packets.
            let rate = (now_kbps as usize * 125 * 5 / 2).max(2_500_000);
            video.send(socket, whole, (at as u64 * 90) as u32, seen, data, rate).map_err(|_| "cast-lost")?;
            let mut s = status.lock().unwrap();
            if s.phase != "live" {
                (s.phase, s.began) = ("live", Some(Instant::now()));
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::{TcpListener, TcpStream, UdpSocket};

    #[test]
    fn the_wish_stays_in_what_the_tv_can_do() {
        let mut w = wish(&json!({ "w": 3840, "h": 2160, "fps": 60 }));
        let kbps = limit(&mut w, &json!({ "constraints": { "video": { "maxDimensions": { "width": 1920, "height": 1080, "frameRate": "60000/1001" }, "maxBitRate": 5_000_000 } } }), SOUND_KBPS);
        assert_eq!((w.w, w.h, w.fps, kbps), (1920, 1080, 60, 5000 - SOUND_KBPS - 40));
        let mut w = wish(&json!({ "w": 1920, "h": 1080, "fps": 60 }));
        limit(&mut w, &json!({ "constraints": { "video": { "maxPixelsPerSecond": 1920 * 1080 * 30, "maxDimensions": { "width": 0, "height": 0 } } } }), SOUND_KBPS);
        assert_eq!((w.w, w.h, w.fps), (1920, 1080, 30));
        // Many say nothing about it.
        let mut w = wish(&json!({ "w": 1280, "h": 720, "fps": 30 }));
        assert_eq!(limit(&mut w, &json!({}), SOUND_KBPS), speed_for(1280, 720, 30));
        assert_eq!((w.w, w.h, w.fps), (1280, 720, 30));
    }

    /// A TV made of three sockets. It loses packets and gives back what it has seen.
    struct Tv {
        name: SocketAddr,
        run: std::thread::JoinHandle<Seen>,
    }

    #[derive(Default)]
    struct Seen {
        video: Vec<(bool, u32, Vec<u8>)>,
        audio: Vec<(bool, u32, Vec<u8>)>,
        codec: String,
        kinds: Vec<String>,
    }

    fn tv(pick: &'static str, end_after: usize) -> Tv {
        let door = TcpListener::bind("127.0.0.1:0").unwrap();
        let name = door.local_addr().unwrap();
        let run = std::thread::spawn(move || {
            let (mut line, _) = door.accept().unwrap();
            let mut seen = Seen::default();
            let next = |line: &mut TcpStream, kinds: &mut Vec<String>| -> Option<talk::Message> {
                let mut n = [0u8; 4];
                line.read_exact(&mut n).ok()?;
                let mut b = vec![0; u32::from_be_bytes(n) as usize];
                line.read_exact(&mut b).ok()?;
                let m = talk::Message::unpack(&b).unwrap();
                kinds.push(m.kind().to_owned());
                Some(m)
            };
            let answer = |line: &mut TcpStream, m: &talk::Message, body: Value| {
                line.write_all(&talk::Message::new(&m.to, &m.from, &m.space, body).pack()).unwrap();
            };
            assert_eq!(next(&mut line, &mut seen.kinds).unwrap().kind(), "CONNECT");
            let m = next(&mut line, &mut seen.kinds).unwrap();
            assert_eq!((m.kind(), m.body["appId"].as_str()), ("LAUNCH", Some(APP)));
            // First something else runs there.
            answer(&mut line, &m, json!({ "type": "RECEIVER_STATUS", "status": { "applications": [{ "appId": "E8C28D3C", "sessionId": "x", "transportId": "y" }] } }));
            answer(&mut line, &m, json!({ "type": "RECEIVER_STATUS", "status": { "applications": [{ "appId": APP, "sessionId": "s1", "transportId": "t1" }] } }));
            let m = next(&mut line, &mut seen.kinds).unwrap();
            assert_eq!((m.kind(), m.to.as_str()), ("CONNECT", "t1"));
            let m = next(&mut line, &mut seen.kinds).unwrap();
            assert_eq!((m.kind(), m.to.as_str(), m.space.as_str()), ("OFFER", "t1", WEBRTC));
            let offered = m.body["offer"]["supportedStreams"].as_array().unwrap().clone();
            let of = |codec: &str| offered.iter().find(|s| s["codecName"] == codec);
            let video = of(pick).or(of("vp8")).unwrap();
            let audio = of("opus").unwrap();
            seen.codec = video["codecName"].as_str().unwrap().to_owned();
            let udp = UdpSocket::bind("127.0.0.1:0").unwrap();
            udp.set_read_timeout(Some(Duration::from_millis(5))).unwrap();
            answer(&mut line, &m, json!({ "type": "ANSWER", "seqNum": m.body["seqNum"], "result": "ok", "answer": {
                "udpPort": udp.local_addr().unwrap().port(), "sendIndexes": [audio["index"], video["index"]], "ssrcs": [7, 8],
            } }));
            let made = |s: &Value| {
                let ssrc = s["ssrc"].as_u64().unwrap() as u32;
                let mut st = Stream::new(ssrc, s["rtpPayloadType"].as_u64().unwrap() as u8, 0);
                st.key = hex::decode(s["aesKey"].as_str().unwrap()).unwrap().try_into().unwrap();
                st.mask = hex::decode(s["aesIvMask"].as_str().unwrap()).unwrap().try_into().unwrap();
                st
            };
            let (a, v) = (made(audio), made(video));
            let (mut sa, mut sv) = (stream::tests::Screen::new(), stream::tests::Screen::new());
            let (mut b, mut n, mut told, start, mut asked) = ([0u8; 2048], 0, Instant::now(), Instant::now(), false);
            while seen.video.len() < end_after {
                assert!(start.elapsed() < Duration::from_secs(40), "{} pictures", seen.video.len());
                let Ok((len, from)) = udp.recv_from(&mut b) else { continue };
                n += 1;
                if b[1] != 200 && n % 10 != 0 {
                    if b[8..12] == a.ssrc.to_be_bytes() {
                        seen.audio.extend(sa.take(&a, &b[..len]));
                    } else {
                        seen.video.extend(sv.take(&v, &b[..len]));
                    }
                }
                if told.elapsed() > Duration::from_millis(10) {
                    told = Instant::now();
                    udp.send_to(&sa.feedback(7, a.ssrc), from).unwrap();
                    udp.send_to(&sv.feedback(8, v.ssrc), from).unwrap();
                    if !asked && seen.video.len() > end_after / 2 {
                        asked = true;
                        let mut p = vec![0x81, 206, 0, 2, 0, 0, 0, 8];
                        p.extend(v.ssrc.to_be_bytes());
                        udp.send_to(&p, from).unwrap();
                    }
                }
            }
            // Somebody takes the remote control.
            line.write_all(&talk::Message::new(PLATFORM, "*", RECEIVER, json!({ "type": "RECEIVER_STATUS", "status": {} })).pack()).unwrap();
            while let Some(m) = next(&mut line, &mut seen.kinds) {
                if m.kind() == "STOP" {
                    assert_eq!(m.body["sessionId"], "s1");
                }
            }
            seen
        });
        Tv { name, run }
    }

    /// A screen with a bar that moves.
    struct Bar(usize);

    impl Sight for Bar {
        fn look(&mut self, canvas: &mut Canvas) -> bool {
            self.0 += 1;
            let mut b = vec![40u8; 640 * 360 * 4];
            for line in b.chunks_exact_mut(640 * 4) {
                line[self.0 % 600 * 4..][..160].fill(250);
            }
            canvas.show(&b, 640 * 4, 640, 360).unwrap();
            true
        }
        fn seen(&self) -> bool {
            true
        }
        fn over(&self) -> bool {
            false
        }
    }

    fn play(pick: &'static str) -> Seen {
        let tv = tv(pick, 60);
        let line = TcpStream::connect(tv.name).unwrap();
        line.set_read_timeout(Some(Duration::from_millis(20))).unwrap();
        let status = Shared::default();
        let wish = wish(&json!({ "name": "TV", "w": 1280, "h": 720, "fps": 30 }));
        let end = session(Talk::over(line), tv.name, wish, status.clone(), Default::default(), || Box::new(Bar(0)));
        assert_eq!(end, Err("cast-ended-there"));
        assert_eq!(status.lock().unwrap().phase, "live");
        let seen = tv.run.join().unwrap();
        assert!(seen.kinds.contains(&"STOP".to_owned()), "{:?}", seen.kinds);
        assert!(seen.video[0].0 && seen.video[1..].iter().any(|v| v.0), "no new whole picture after the TV asked for one");
        assert!(seen.video.windows(2).all(|w| w[0].1 < w[1].1));
        // The sound is whole and in step.
        assert!(seen.audio.len() > 100 && seen.audio.windows(2).all(|w| w[1].1 - w[0].1 == 480));
        let mut ear = magnum_opus::Decoder::new(48_000, magnum_opus::Channels::Stereo).unwrap();
        let mut b = vec![0f32; 960];
        assert!(seen.audio.iter().all(|a| ear.decode_float(&a.2, &mut b, false).unwrap() == 480));
        seen
    }

    #[test]
    fn a_tv_gets_picture_and_sound() {
        use scrap::{GoogleImage, VpxDecoder, VpxDecoderConfig};
        let seen = play("vp8");
        assert_eq!(seen.codec, "vp8");
        let mut d = VpxDecoder::new(VpxDecoderConfig { codec: scrap::VpxVideoCodecId::VP8 }).unwrap();
        for (_, _, data) in &seen.video {
            let img = d.decode(data).unwrap().next().expect("no picture");
            assert_eq!((img.width(), img.height()), (1280, 720));
            let (y, _, _) = img.data();
            // A bright bar on dark ground.
            let line = &y[img.stride()[0] as usize * 300..][..1280];
            let bright = line.iter().filter(|v| **v > 180).count();
            assert!((60..=100).contains(&bright), "{bright}");
        }
    }

    /// Needs a graphics card that encodes: `cargo test cast_with_the_card -- --ignored --nocapture`.
    #[cfg(feature = "hwcodec")]
    #[test]
    #[ignore]
    fn cast_with_the_card() {
        scrap::hwcodec::HwCodecConfig::set(scrap::hwcodec::check_available_hwcodec());
        let seen = play("h264");
        assert_eq!(seen.codec, "h264");
        let file = std::env::temp_dir().join("bc-cast.h264");
        std::fs::write(&file, seen.video.iter().flat_map(|v| v.2.clone()).collect::<Vec<_>>()).unwrap();
        println!("{} pictures in {}", seen.video.len(), file.display());
    }

    /// Only looks: which TVs are there, and whether their control line answers. Nothing is shown on them.
    #[test]
    #[ignore]
    fn look_around() {
        for r in find::search(Duration::from_secs(3)) {
            let mut t = Talk::open((r.ip, r.port).into()).unwrap();
            t.say(ME, PLATFORM, CONNECTION, json!({ "type": "CONNECT", "origin": {} })).unwrap();
            t.say(ME, PLATFORM, RECEIVER, json!({ "type": "GET_APP_AVAILABILITY", "requestId": 1, "appId": [APP] })).unwrap();
            let since = Instant::now();
            let mut heard = None;
            while heard.is_none() && since.elapsed() < Duration::from_secs(5) {
                heard = t.hear().unwrap().filter(|m| m.space == RECEIVER);
            }
            println!("{r:?}: {}", heard.expect("no answer").body);
        }
    }

    /// Something has to move on the screen for this one.
    #[cfg(windows)]
    #[test]
    #[ignore]
    fn sixty_a_second() {
        #[cfg(feature = "hwcodec")]
        scrap::hwcodec::HwCodecConfig::set(scrap::hwcodec::check_available_hwcodec());
        for pick in ["h264", "vp8"] {
            let tv = tv(pick, 400);
            let line = TcpStream::connect(tv.name).unwrap();
            line.set_read_timeout(Some(Duration::from_millis(20))).unwrap();
            let wish = wish(&json!({ "name": "TV", "w": 1920, "h": 1080, "fps": 60 }));
            session(Talk::over(line), tv.name, wish, Default::default(), Default::default(), || Box::new(picture::Eye::new(""))).ok();
            let seen = tv.run.join().unwrap();
            let ticks = (seen.video.last().unwrap().1 - seen.video[0].1) as f64 / 90_000.;
            println!("{}: {:.1} a second", seen.codec, seen.video.len() as f64 / ticks);
        }
    }

    /// How much the screen of this computer costs, without a TV: `-- --ignored --nocapture`.
    #[cfg(windows)]
    #[test]
    #[ignore]
    fn the_real_screen() {
        #[cfg(feature = "hwcodec")]
        scrap::hwcodec::HwCodecConfig::set(scrap::hwcodec::check_available_hwcodec());
        for d in picture::displays() {
            println!("{d:?}");
        }
        for (w, h, fps) in [(1920, 1080, 60), (3840, 2160, 60), (1280, 720, 30)] {
            for codec in picture::codecs(w, h, fps) {
                let (mut eye, mut canvas) = (picture::Eye::new(""), Canvas::new(w, h));
                let mut coder = Coder::new(codec, w, h, speed_for(w, h, fps), fps).unwrap();
                let (mut yuv, mut spare, mut look, mut code, mut n, mut size) = (vec![], vec![], 0u128, 0u128, 0u128, 0);
                let start = Instant::now();
                while start.elapsed() < Duration::from_secs(3) {
                    let t = Instant::now();
                    eye.look(&mut canvas);
                    look += t.elapsed().as_micros();
                    let t = Instant::now();
                    let out = coder.encode(&canvas, &mut yuv, &mut spare, start.elapsed().as_millis() as i64).unwrap();
                    code += t.elapsed().as_micros();
                    size += out.iter().map(|o| o.2.len()).sum::<usize>();
                    n += 1;
                    std::thread::sleep(Duration::from_millis(1000 / fps as u64).saturating_sub(t.elapsed()));
                }
                println!("{w}x{h} {fps} {codec:?}: seen {}, look {} us, encode {} us, {} kbit/s", eye.seen(), look / n, code / n, size / 375);
                if w == 1920 {
                    let bmp: Vec<u8> = canvas.data.clone();
                    std::fs::write(std::env::temp_dir().join("bc-cast.bgra"), bmp).unwrap();
                }
            }
        }
    }

    #[test]
    fn sound_bitrate_steps_between_64_and_cap() {
        assert_eq!(step_down_sound_kbps(384), 256);
        assert_eq!(step_down_sound_kbps(256), 128);
        assert_eq!(step_down_sound_kbps(128), 64);
        assert_eq!(step_down_sound_kbps(64), 64);

        assert_eq!(step_up_sound_kbps(64, 384), 128);
        assert_eq!(step_up_sound_kbps(128, 384), 256);
        assert_eq!(step_up_sound_kbps(256, 384), 384);
        assert_eq!(step_up_sound_kbps(256, 256), 256);
        assert_eq!(step_up_sound_kbps(64, 64), 64);
    }
}
