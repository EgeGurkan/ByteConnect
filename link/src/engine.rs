//! The connections of this device to the others, and what they ask of each other. There is no server:
//! a device leaves a note with its public key at the place of its ID (see `keys.rs`). The two sides
//! talk directly where their networks allow it. The shared relays of iroh introduce them to each other
//! and carry the packets where they do not. Everything is encrypted from device to device.
//!
//! Anybody may call. Whether somebody gets in is decided by the app, which asks for the password.
//! Messages, invitations and wake packets are taken from friends only (see `book.rs`).
use crate::{
    book::{Book, Card, Change, Note, ARRIVED, LOST, READ, REFUSED, TOO_OLD},
    files::Files,
    keys::{canonical, digest, place_of_id, random_hex, seal, unseal},
    nearest, punch, rooms::Mine, wake, wire,
};
use anyhow::{anyhow, bail, Context, Result};
use iroh::{
    address_lookup::{EndpointData, EndpointInfo, PkarrRelayClient, UserData, N0_DNS_PKARR_RELAY_PROD},
    endpoint::{presets, Connection, QuicTransportConfig, RecvStream, SendStream, VarInt},
    Endpoint, EndpointAddr, EndpointId, RelayMode, RelayUrl, SecretKey, TransportAddr, Watcher,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4},
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, AtomicU64, Ordering::SeqCst},
        Arc, Mutex,
    },
    time::Duration,
};
use tokio::{
    net::{TcpListener, TcpStream},
    sync::Notify,
    task::JoinHandle,
    time::{sleep, timeout, Instant},
};

/// Older versions, where all devices of an owner shared a key, speak another language.
pub const ALPN: &[u8] = b"byteconnect/2";
/// Always the same where it is free, so that a device is found on the home network without the internet.
pub const PORT: u16 = 21287;
/// The question about the state of the network was seen to stay without an answer on Android.
const OPEN: Duration = Duration::from_secs(4);
const DIAL: Duration = Duration::from_secs(9);
/// After this time without a relay another one gets its turn.
const RELAY_GONE: Duration = Duration::from_secs(8);
const ANSWER: Duration = Duration::from_secs(5);
/// How long the picture may wait for a direct way before it starts over the relay.
const WAIT_FOR_DIRECT: Duration = Duration::from_millis(1200);
const TICK: Duration = Duration::from_secs(3);
/// A note is written again after this time, also if nothing changed (must stay well below NOTE_TTL).
const NOTE_AGAIN: Duration = Duration::from_secs(240);
/// 15-minute TTL gives a wide safety margin over Android Doze / PC lock-screen heartbeats.
const NOTE_TTL: u32 = 900;
/// Wall-clock ceiling without a successful note publish before probing for a half-open relay socket.
const NOTE_STALE: Duration = Duration::from_secs(600);
/// The pause after a note that could not be written: after the first time, and after the next ones.
const NOTE_RETRY: (Duration, Duration) = (Duration::from_secs(4), Duration::from_secs(15));
/// How long the network is left alone when a fresh start of it did not help to write the note. Twice as
/// long every time, up to 16 minutes. Real changes of the network never wait for this.
const NUDGE_AGAIN: Duration = Duration::from_secs(60);
/// A wall-clock jump this large means the device slept or exited Android Doze.
const SLEEP_GAP: Duration = Duration::from_secs(15);
/// In front of the public key in a note.
const NOTE: &str = "bc2 ";
const LOOK: Duration = Duration::from_secs(5);
/// How long the answer to a look counts: when there was a note, and when there was none.
const FOUND: Duration = Duration::from_secs(300);
const NOT_FOUND: Duration = Duration::from_secs(4);
const NEAR: Duration = Duration::from_secs(100);
/// A connection that nobody needs any more.
const IDLE: Duration = Duration::from_secs(120);
/// Connections of devices that this one does not know.
const MAX_STRANGERS: usize = 64;
/// So many devices at most send the wake packet at the same time.
const MOST_WAKERS: usize = 5;
/// Connections that one of them may have at the same time. After a restart of it the old ones still
/// look alive for some seconds.
const MAX_OF_ONE_STRANGER: usize = 4;
/// What a connection may hold here before anybody read it, and how many streams it may have open. A
/// device that nobody knows needs little. Without a limit it could fill the memory of this one.
const FROM_STRANGER: (u32, u32) = (2 << 20, 32);
const FROM_KNOWN: (u32, u32) = (32 << 20, 200);
/// When a device that did not answer is tried again, in seconds.
const TRY_AGAIN: [u64; 6] = [5, 15, 30, 60, 120, 300];
const STUN: [&str; 3] = ["stun.cloudflare.com:3478", "stun.l.google.com:19302", "stun.nextcloud.com:3478"];

pub type Res<T> = Result<T, String>;

#[derive(Deserialize, Clone, PartialEq, Default, Debug)]
#[serde(default)]
pub struct Settings {
    pub id: String,
    pub name: String,
    pub user: String,
    pub os: String,
    pub macs: Vec<String>,
    /// Physical local networks of this device as CIDR strings (e.g. `192.168.1.55/24`).
    /// `Some([])` means the OS confirmed there is no local Wi-Fi/Ethernet network (e.g. cellular only).
    /// `None` falls back to private IPv4 addresses reported by iroh.
    pub lan_nets: Option<Vec<String>>,
    /// Where the files are, and what makes them useless on another machine.
    pub dir: String,
    pub file_key: String,
    /// Where the app takes connections for remote control, 0 while it takes none.
    pub desk: u16,
    pub desk_token: String,
    /// The rooms of the LAN bridge use the 254 ports after this one.
    pub lan: u16,
    pub port: u16,
    /// Empty for the shared relays of iroh, `none` for no relay at all.
    pub relays: Vec<String>,
    pub stun: Vec<String>,
    /// Whether the app has to know if the ID of a caller is true.
    pub check_ids: bool,
    /// What this device is made of, for the ones that know it. Null until the app looked.
    pub specs: Value,
}

/// What one device asks of another one.
#[derive(Serialize, Deserialize, Default)]
#[serde(default)]
struct Call {
    from: String,
    s: String,
    v: Value,
}

#[derive(Default)]
struct Slot {
    dial: tokio::sync::Mutex<()>,
    came: Notify,
    conns: Mutex<Vec<Connection>>,
    failed: Mutex<Option<Instant>>,
    /// The addresses of the current or last try.
    tried: Mutex<Vec<String>>,
}

impl Slot {
    fn live(&self) -> Option<Connection> {
        let mut all = self.conns.lock().unwrap();
        all.retain(|c| c.close_reason().is_none());
        // The newest one: after a restart of the other side the old one is dead, but nobody said so.
        all.iter().rev().find(|c| wire::way(c).0).or(all.last()).cloned()
    }
}

#[derive(Clone)]
pub struct Net {
    pub ep: Endpoint,
    /// Where the notes are. Not without the internet.
    pub(crate) notes: Option<PkarrRelayClient>,
    accept: Arc<JoinHandle<()>>,
}

/// A device under some ID: its public key and where it is.
pub(crate) type Found = (EndpointId, Vec<String>);

#[derive(Default)]
pub struct Touch {
    pub fails: usize,
    pub next: Option<Instant>,
    pub busy: bool,
    /// The digest that both sides had.
    pub synced: String,
    pub at: Option<Instant>,
}

impl Touch {
    pub fn due(&self) -> bool {
        !self.busy && self.next.map_or(true, |n| n <= Instant::now())
    }

    pub fn done(&mut self, ok: bool) {
        self.busy = false;
        self.at = Some(Instant::now());
        self.fails = if ok { 0 } else { self.fails + 1 };
        let wait = if ok { 1 } else { TRY_AGAIN[(self.fails - 1).min(TRY_AGAIN.len() - 1)] };
        self.next = Some(Instant::now() + Duration::from_secs(wait));
    }
}

/// In front of the address of a relay among other addresses.
const RELAY: &str = "relay ";

/// Counts a session on its connection for as long as it runs.
pub(crate) struct Load(Arc<Engine>, usize);

impl Drop for Load {
    fn drop(&mut self) {
        let mut all = self.0.loads.lock().unwrap();
        if let Some((_, n)) = all.get_mut(&self.1) {
            *n -= 1;
            if *n == 0 {
                all.remove(&self.1);
            }
        }
    }
}

pub struct Engine {
    settings: Mutex<Settings>,
    /// The connections that carry sessions and rooms of the app at the moment, and how many.
    pub(crate) loads: Mutex<HashMap<usize, (Connection, usize)>>,
    net: Mutex<Option<Net>>,
    opening: tokio::sync::Mutex<()>,
    slots: Mutex<HashMap<EndpointId, Arc<Slot>>>,
    /// When somebody last needed a connection to these.
    used: Mutex<HashMap<EndpointId, Instant>>,
    looked: Mutex<HashMap<String, (Option<Found>, Instant)>>,
    places: Mutex<HashMap<String, SecretKey>>,
    /// Devices on the home network.
    near: Mutex<HashMap<String, (Found, Card, Instant)>>,
    /// Where the sessions of the app led.
    dialed: Mutex<HashMap<String, EndpointId>>,
    /// The last note, and when it was written (wall-clock so sleep/Doze cannot freeze elapsed time).
    noted: Mutex<(String, Option<std::time::SystemTime>)>,
    /// Last wall-clock time a pkarr note publish succeeded.
    last_note_ok: Mutex<Option<std::time::SystemTime>>,
    /// Consecutive pkarr note publish failures while relay appears up.
    note_fails: AtomicU64,
    /// When the network was last started afresh because of the note, and how often in a row.
    nudged: Mutex<(Option<std::time::SystemTime>, u32)>,
    pub(crate) book: Mutex<Book>,
    pub(crate) mine: Mutex<Mine>,
    touch: Mutex<HashMap<String, Touch>>,
    asked_for: Mutex<HashMap<String, Instant>>,
    version: AtomicU64,
    unsaved: AtomicBool,
    stopped: AtomicBool,
    stir: Notify,
    entry: (u16, String),
    pub(crate) doors: Mutex<HashMap<String, (u16, JoinHandle<()>)>>,
    punched: Mutex<HashSet<usize>>,
    /// The relay in use, and since when it is gone (wall-clock).
    relay: Mutex<(Option<RelayUrl>, Option<std::time::SystemTime>)>,
    /// Whether the home relay was connected on the previous tend tick.
    relay_up: AtomicBool,
    /// Consecutive recovery cycles where internet answered but the existing endpoint stayed off-relay.
    relay_lost_cycles: AtomicU64,
    /// Prevents concurrent network-change storms while coalescing follow-up events (`VALIDATED`).
    network_busy: AtomicBool,
    network_pending: AtomicBool,
    /// Last time we cleanly rebound the endpoint due to a wedged socket (wall-clock, rate-limited).
    last_rebind: Mutex<Option<std::time::SystemTime>>,
    /// Wall clock of the previous tend tick to detect OS sleep / Android Doze wakeups.
    last_wall: Mutex<std::time::SystemTime>,
    pub(crate) wrong: Mutex<HashMap<String, Vec<Instant>>>,
    pub(crate) files: Files,
    pub(crate) calls: crate::calls::Calls,
}

/// Reads a file, or its second copy when the first one is damaged. Without that a broken disk or a power
/// cut would make another device out of this one, which nobody knows.
fn load<T: serde::de::DeserializeOwned + Default>(s: &Settings, file: &str) -> T {
    let read = |name: String| {
        let text = std::fs::read_to_string(PathBuf::from(&s.dir).join(name)).ok()?;
        serde_json::from_slice(&unseal(&s.file_key, &text)?).ok()
    };
    read(file.to_owned()).or_else(|| read(format!("{file}.bak"))).unwrap_or_default()
}

fn store(s: &Settings, file: &str, what: &[u8]) {
    use std::io::Write;
    let sealed = seal(&s.file_key, what);
    let new = PathBuf::from(&s.dir).join(format!("{file}.new"));
    for name in [file.to_owned(), format!("{file}.bak")] {
        // A power cut leaves the old file or the new one, never half of one.
        let written = std::fs::File::create(&new).and_then(|mut f| f.write_all(sealed.as_bytes()).and_then(|_| f.sync_all()));
        if written.is_ok() {
            std::fs::rename(&new, PathBuf::from(&s.dir).join(name)).ok();
        }
    }
}

pub fn is_private(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            let [a, b, ..] = ip.octets();
            ip.is_private() || a == 100 && (64..128).contains(&b)
        }
        IpAddr::V6(_) => false,
    }
}

pub(crate) fn transport() -> QuicTransportConfig {
    QuicTransportConfig::builder()
        .max_idle_timeout(Some(VarInt::from_u32(20_000).into()))
        .max_concurrent_bidi_streams(FROM_STRANGER.1.into())
        .max_concurrent_uni_streams(0u32.into())
        .stream_receive_window((8u32 << 20).into())
        .receive_window(FROM_STRANGER.0.into())
        .send_window(8 << 20)
        // What a call sends has to be fresh. On a slow way the oldest goes, instead of a long queue.
        .datagram_send_buffer_size(crate::calls::QUEUE)
        .build()
}

/// A device that is known, or that this one called, may do more at the same time.
fn trust(c: &Connection) {
    c.set_receive_window(FROM_KNOWN.0.into());
    c.set_max_concurrent_bi_streams(FROM_KNOWN.1.into());
}

pub fn no(e: &str) -> Value {
    json!({ "e": e })
}

impl Engine {
    pub async fn start(s: Settings) -> Result<Arc<Self>> {
        std::fs::create_dir_all(&s.dir).ok();
        let entry = TcpListener::bind("127.0.0.1:0").await?;
        let mut mine = load::<Mine>(&s, "room.dat").brought_up();
        let fresh = mine.key.is_empty();
        if fresh {
            mine.key = crate::keys::hex(&SecretKey::generate().to_bytes());
        }
        let me = Arc::new(Self {
            book: Mutex::new(load::<Book>(&s, "devices.dat").brought_up()),
            mine: Mutex::new(mine),
            settings: Mutex::new(s),
            loads: Default::default(),
            net: Default::default(),
            opening: Default::default(),
            slots: Default::default(),
            used: Default::default(),
            looked: Default::default(),
            places: Default::default(),
            near: Default::default(),
            dialed: Default::default(),
            noted: Default::default(),
            last_note_ok: Mutex::new(None),
            note_fails: AtomicU64::new(0),
            nudged: Default::default(),
            touch: Default::default(),
            asked_for: Default::default(),
            version: AtomicU64::new(1),
            unsaved: AtomicBool::new(fresh),
            stopped: AtomicBool::new(false),
            stir: Notify::new(),
            entry: (entry.local_addr()?.port(), random_hex(16)),
            doors: Default::default(),
            punched: Default::default(),
            relay: Default::default(),
            relay_up: AtomicBool::new(false),
            relay_lost_cycles: AtomicU64::new(0),
            network_busy: AtomicBool::new(false),
            network_pending: AtomicBool::new(false),
            last_rebind: Mutex::new(None),
            last_wall: Mutex::new(std::time::SystemTime::now()),
            wrong: Default::default(),
            files: Default::default(),
            calls: Default::default(),
        });
        let weak = Arc::downgrade(&me);
        tokio::spawn(async move {
            while let Ok((tcp, _)) = entry.accept().await {
                let Some(me) = weak.upgrade() else { break };
                tokio::spawn(async move { me.enter(tcp).await });
            }
        });
        me.open_net().await?;
        let weak = Arc::downgrade(&me);
        tokio::spawn(async move {
            while let Some(me) = weak.upgrade().filter(|e| !e.stopped.load(SeqCst)) {
                me.tend().await;
                tokio::select! {
                    _ = sleep(TICK) => {}
                    // Several changes at once make one meeting.
                    _ = me.stir.notified() => sleep(Duration::from_millis(120)).await,
                }
            }
        });
        Ok(me)
    }

    pub fn settings(&self) -> Settings {
        self.settings.lock().unwrap().clone()
    }

    /// New settings of the app. Another ID needs no new start, only another note.
    pub async fn update(self: &Arc<Self>, s: Settings) -> Result<()> {
        let old = std::mem::replace(&mut *self.settings.lock().unwrap(), s.clone());
        let same = (&old.relays, old.port) == (&s.relays, s.port);
        if !same || self.net().is_none() {
            self.open_net().await?;
        }
        if old != s {
            self.stir.notify_one();
        }
        Ok(())
    }

    async fn open_net(self: &Arc<Self>) -> Result<()> {
        let _one = self.opening.lock().await;
        self.close_net().await;
        let s = self.settings();
        let secret = self.room_key();
        self.look_for_relay(Duration::from_millis(700)).await;
        let build = |port: u16| -> Result<_> {
            let b = if s.relays.iter().any(|r| r == "none") {
                Endpoint::builder(presets::Minimal).relay_mode(RelayMode::Disabled)
            } else if s.relays.is_empty() {
                Endpoint::builder(presets::N0)
            } else {
                let own = s.relays.iter().map(|r| Ok(r.parse::<RelayUrl>()?)).collect::<Result<Vec<_>>>()?;
                Endpoint::builder(presets::N0).relay_mode(RelayMode::custom(own))
            };
            let b = b.secret_key(secret.clone()).alpns(vec![ALPN.to_vec()]).transport_config(transport());
            Ok(b.bind_addr(SocketAddr::from((Ipv4Addr::UNSPECIFIED, port)))?)
        };
        let (mut port, mut taken, mut stuck) = (if s.port == 0 { PORT } else { s.port }, 0, 0);
        let ep = loop {
            match timeout(OPEN, build(port)?.bind()).await {
                Ok(Ok(e)) => break e,
                // The network that was open until now gives its port back a moment after it closed.
                Ok(Err(_)) if port != 0 && taken < 5 => {
                    taken += 1;
                    sleep(Duration::from_millis(50)).await;
                }
                // Another program has that port.
                Ok(Err(_)) if port != 0 => port = 0,
                Err(_) if stuck < 3 => stuck += 1,
                _ => bail!("no way into the network"),
            }
        };
        let (weak, e) = (Arc::downgrade(self), ep.clone());
        let accept = tokio::spawn(async move {
            while let Some(i) = e.accept().await {
                // Another device had this address before. Whoever is meant answers under its new one.
                if i.is_for_another() {
                    i.ignore();
                    continue;
                }
                let Some(me) = weak.upgrade() else { break };
                tokio::spawn(async move {
                    let Ok(Ok(c)) = timeout(Duration::from_secs(10), async { i.accept()?.await.map_err(|e| anyhow!("{e:?}")) }).await else { return };
                    if me.adopt(&c) {
                        me.serve(c).await;
                    }
                });
            }
        });
        let notes = if s.relays.iter().any(|r| r == "none") {
            None
        } else {
            let dns = ep.dns_resolver().map_err(|e| anyhow!("{e:?}"))?.clone();
            let at = N0_DNS_PKARR_RELAY_PROD.to_owned();
            #[cfg(test)]
            let at = std::env::var("BYTELINK_NOTES").unwrap_or(at);
            Some(PkarrRelayClient::new(at.parse()?, ep.tls_config().clone(), dns))
        };
        *self.net.lock().unwrap() = Some(Net { ep, notes, accept: Arc::new(accept) });
        self.touch.lock().unwrap().clear();
        self.noted.lock().unwrap().1 = None;
        self.changed();
        self.stir.notify_one();
        Ok(())
    }

    fn relays(&self) -> Vec<RelayUrl> {
        use iroh::defaults::prod::*;
        let own = self.settings().relays;
        let shared = [EU_RELAY_HOSTNAME, NA_EAST_RELAY_HOSTNAME, NA_WEST_RELAY_HOSTNAME, AP_RELAY_HOSTNAME];
        let all = if own.is_empty() { shared.map(|h| format!("https://{h}")).to_vec() } else { own };
        all.iter().filter(|r| *r != "none").filter_map(|r| r.parse().ok()).collect()
    }

    /// Finds out which relay is the nearest one from here. Returns whether any relay answered.
    async fn look_for_relay(&self, patience: Duration) -> bool {
        let (last, gone) = self.relay.lock().unwrap().clone();
        let mut all = self.relays();
        if gone.is_some() && all.len() > 1 {
            // It takes connections, but it does not work.
            all.retain(|r| Some(r) != last.as_ref());
        }
        let found = nearest::find(all, patience).await;
        let answered = found.is_some();
        let mut r = self.relay.lock().unwrap();
        // No answer at all means no internet, which says nothing about the relay.
        // Keep `r.1` intact until `has_relay` actually becomes true so recovery never resets its own timer.
        if found.is_some() {
            r.0 = found.clone();
            if let Ok(mut n) = iroh::NEAREST_RELAY.write() {
                *n = found;
            }
        }
        answered
    }

    fn has_relay(net: &Net) -> bool {
        net.ep.home_relay_status().get().iter().any(|r| r.is_connected())
    }

    fn has_live_loads(&self) -> bool {
        self.loads.lock().unwrap().values().any(|(c, _)| c.close_reason().is_none())
    }

    fn rebind_cooldown_ok(&self, min_gap: Duration) -> bool {
        self.last_rebind
            .lock()
            .unwrap()
            .map_or(true, |t| std::time::SystemTime::now().duration_since(t).unwrap_or(Duration::ZERO) >= min_gap)
    }

    /// Whether a note that cannot be written is a reason to start the network afresh. The first time at
    /// once. When that does not help the place of the notes is down, and starting again and again would
    /// only disturb the connections that work.
    pub(crate) fn may_nudge(&self) -> bool {
        let now = std::time::SystemTime::now();
        let mut n = self.nudged.lock().unwrap();
        let wait = NUDGE_AGAIN * (1 << n.1.saturating_sub(1).min(4));
        if n.0.map_or(false, |t| now.duration_since(t).unwrap_or(wait) < wait) {
            return false;
        }
        *n = (Some(now), n.1 + 1);
        true
    }

    /// As if somebody had left a note under this ID that leads to `node`.
    #[cfg(test)]
    pub(crate) fn forged_note(&self, id: &str, node: EndpointId) {
        self.looked.lock().unwrap().insert(canonical(id), (Some((node, vec![])), Instant::now()));
    }

    #[cfg(test)]
    pub(crate) fn nudges(&self) -> u32 {
        self.nudged.lock().unwrap().1
    }

    /// A relay that stays away is replaced by the next one; when the relay comes back, reconnect at once.
    async fn tend_relay(self: &Arc<Self>, net: &Net) {
        if Self::has_relay(net) {
            self.relay.lock().unwrap().1 = None;
            self.relay_lost_cycles.store(0, SeqCst);
            if !self.relay_up.swap(true, SeqCst) {
                // Just recovered from an outage: republish our note and retry all friends/rooms immediately.
                self.noted.lock().unwrap().1 = None;
                self.note_fails.store(0, SeqCst);
                self.looked.lock().unwrap().retain(|_, (f, _)| f.is_some());
                self.hurry();
                return;
            }
            // Watchdog for silent half-open / NAT-dropped sockets after 10-12h lock screen or ISP hiccup.
            let note_stale = self
                .last_note_ok
                .lock()
                .unwrap()
                .map_or(false, |t| std::time::SystemTime::now().duration_since(t).unwrap_or(Duration::ZERO) >= NOTE_STALE);
            if (self.note_fails.load(SeqCst) >= 2 || note_stale) && !self.relays().is_empty() && self.may_nudge() {
                self.note_fails.store(0, SeqCst);
                self.on_network_changed().await;
            }
            return;
        }
        self.relay_up.store(false, SeqCst);
        let gone_elapsed = {
            let mut r = self.relay.lock().unwrap();
            let since = *r.1.get_or_insert_with(std::time::SystemTime::now);
            std::time::SystemTime::now().duration_since(since).unwrap_or(Duration::ZERO)
        };
        if gone_elapsed >= RELAY_GONE && !self.relays().is_empty() {
            let internet_ok = self.look_for_relay(Duration::from_secs(2)).await;
            net.ep.network_change().await;
            if internet_ok {
                for _ in 0..6 {
                    sleep(Duration::from_millis(250)).await;
                    if Self::has_relay(net) {
                        return;
                    }
                }
                let cycles = self.relay_lost_cycles.fetch_add(1, SeqCst) + 1;
                // Internet is back, yet the existing socket did not recover:
                // cleanly rebind when no live session is active (or after extended loss) respecting cooldown.
                let can_rebind = (!self.has_live_loads() || gone_elapsed >= Duration::from_secs(30))
                    && self.rebind_cooldown_ok(Duration::from_secs(45));
                if (cycles >= 2 || gone_elapsed >= Duration::from_secs(20)) && can_rebind {
                    self.relay_lost_cycles.store(0, SeqCst);
                    *self.last_rebind.lock().unwrap() = Some(std::time::SystemTime::now());
                    self.open_net().await.ok();
                }
            } else {
                self.relay_lost_cycles.store(0, SeqCst);
            }
        }
    }

    /// Publishes our pkarr discovery note now and returns whether it succeeded.
    async fn publish_note_now(self: &Arc<Self>, net: &Net, force: bool) -> bool {
        let id = canonical(&self.settings().id);
        let relay = net.ep.addr().relay_urls().next().cloned();
        if id.is_empty() || net.notes.is_none() || relay.is_none() {
            return false;
        }
        let (node, now_key) = (net.ep.id().to_string(), format!("{id} {relay:?}"));
        let now_wall = std::time::SystemTime::now();
        if !force {
            let n = self.noted.lock().unwrap();
            if n.0 == now_key
                && n.1.map_or(false, |t| now_wall.duration_since(t).unwrap_or(Duration::ZERO) < NOTE_AGAIN)
            {
                return true;
            }
        }
        *self.noted.lock().unwrap() = (now_key, Some(now_wall));
        let at = self.place(&id).await;
        if self.write_note(&at, &node, relay).await.is_ok() {
            *self.last_note_ok.lock().unwrap() = Some(std::time::SystemTime::now());
            self.note_fails.store(0, SeqCst);
            *self.nudged.lock().unwrap() = (None, 0);
            true
        } else {
            let pause = if self.note_fails.fetch_add(1, SeqCst) == 0 { NOTE_RETRY.0 } else { NOTE_RETRY.1 };
            // As if the note were old enough to be written again after the pause.
            self.noted.lock().unwrap().1 = Some(std::time::SystemTime::now() - (NOTE_AGAIN - pause));
            false
        }
    }

    /// Refreshes sockets, relay choice, lookup cache, note publication, and reconnect timers
    /// after an OS network transition, sleep/wake, or Android Doze exit.
    /// Coalesces rapid burst events (`onAvailable` followed by `VALIDATED`) without dropping them.
    async fn on_network_changed(self: &Arc<Self>) {
        if self.network_busy.swap(true, SeqCst) {
            self.network_pending.store(true, SeqCst);
            self.hurry();
            return;
        }
        struct Reset<'a>(&'a AtomicBool);
        impl Drop for Reset<'_> {
            fn drop(&mut self) {
                self.0.store(false, SeqCst);
            }
        }
        let _guard = Reset(&self.network_busy);

        for _pass in 0..3 {
            self.network_pending.store(false, SeqCst);
            self.looked.lock().unwrap().retain(|_, (f, _)| f.is_some());
            self.noted.lock().unwrap().1 = None;

            // Pick the best reachable relay FIRST so iroh's `network_change()` dials it right away.
            let internet_ok = if !self.relays().is_empty() {
                self.look_for_relay(Duration::from_secs(2)).await
            } else {
                false
            };

            if let Some(n) = self.net() {
                n.ep.network_change().await;
                if internet_ok {
                    for _ in 0..10 {
                        if Self::has_relay(&n) {
                            break;
                        }
                        sleep(Duration::from_millis(250)).await;
                    }
                    if !Self::has_relay(&n)
                        && !self.has_live_loads()
                        && self.rebind_cooldown_ok(Duration::from_secs(35))
                    {
                        self.relay_lost_cycles.store(0, SeqCst);
                        *self.last_rebind.lock().unwrap() = Some(std::time::SystemTime::now());
                        if self.open_net().await.is_ok() {
                            if let Some(fresh) = self.net() {
                                for _ in 0..8 {
                                    if Self::has_relay(&fresh) {
                                        break;
                                    }
                                    sleep(Duration::from_millis(250)).await;
                                }
                            }
                        }
                    }
                }
            } else {
                self.open_net().await.ok();
            }

            if let Some(n) = self.net() {
                if Self::has_relay(&n) {
                    self.relay.lock().unwrap().1 = None;
                    self.relay_up.store(true, SeqCst);
                    self.publish_note_now(&n, true).await;
                }
            }

            // Running sessions need a new direct way from here.
            self.punched.lock().unwrap().clear();
            let loaded: Vec<Connection> = self.loads.lock().unwrap().values().map(|l| l.0.clone()).collect();
            for c in loaded {
                tokio::spawn(self.clone().punch(c));
            }
            self.hurry();

            if !self.network_pending.swap(false, SeqCst) {
                break;
            }
        }
    }

    /// Periodic low-power health check invoked by Android Doze-safe alarms and Windows lock-screen
    /// watchdog to keep the relay alive and the pkarr discovery note fresh across 10-12h idle periods.
    async fn heartbeat(self: &Arc<Self>) -> Value {
        if self.net().is_none() {
            self.open_net().await.ok();
        }
        if let Some(n) = self.net() {
            if !Self::has_relay(&n) {
                self.on_network_changed().await;
            } else {
                // After a failure at once, without the usual pause.
                let ok = self.publish_note_now(&n, self.note_fails.load(SeqCst) > 0).await;
                if !ok && !self.relays().is_empty() && self.look_for_relay(Duration::from_secs(2)).await {
                    self.on_network_changed().await;
                } else {
                    self.hurry();
                }
            }
        }
        let online = self.net().as_ref().map_or(false, Self::has_relay);
        json!({ "ok": true, "online": online })
    }

    async fn close_net(&self) {
        let old = self.net.lock().unwrap().take();
        self.slots.lock().unwrap().clear();
        if let Some(n) = old {
            n.accept.abort();
            timeout(Duration::from_secs(2), n.ep.close()).await.ok();
        }
    }

    pub async fn stop(&self) {
        self.stopped.store(true, SeqCst);
        self.save();
        self.close_net().await;
        for (_, (_, door)) in self.doors.lock().unwrap().drain() {
            door.abort();
        }
    }

    pub fn net(&self) -> Option<Net> {
        self.net.lock().unwrap().clone()
    }

    pub(crate) fn changed(&self) {
        self.version.fetch_add(1, SeqCst);
    }

    /// Something that the others should know and that should survive a restart.
    pub(crate) fn news(&self) {
        self.unsaved.store(true, SeqCst);
        self.changed();
        self.stir.notify_one();
    }

    fn save(&self) {
        if self.unsaved.swap(false, SeqCst) {
            let s = self.settings();
            // Nobody waits for the disk: the locks are free again before it is written.
            let book = serde_json::to_vec(&*self.book.lock().unwrap());
            let mine = serde_json::to_vec(&*self.mine.lock().unwrap());
            for (file, what) in [("devices.dat", book), ("room.dat", mine)] {
                if let Ok(what) = what {
                    store(&s, file, &what);
                }
            }
            self.sweep_files();
        }
    }

    // ---- where a device is ----

    async fn place(&self, id: &str) -> SecretKey {
        let known = self.places.lock().unwrap().get(id).cloned();
        if let Some(k) = known {
            return k;
        }
        let text = id.to_owned();
        let k = tokio::task::spawn_blocking(move || place_of_id(&text)).await.expect("no panic in there");
        let mut all = self.places.lock().unwrap();
        if all.len() > 500 {
            all.clear();
        }
        all.insert(id.into(), k.clone());
        k
    }

    /// Leaves a note at a place. The newest one counts.
    pub(crate) async fn write_note(&self, at: &SecretKey, text: &str, relay: Option<RelayUrl>) -> Result<()> {
        let notes = self.net().context("closed")?.notes.context("no internet")?;
        let ways = relay.into_iter().map(TransportAddr::Relay).collect();
        let text = UserData::try_from(format!("{NOTE}{text}")).map_err(|_| anyhow!("too long"))?;
        let info = EndpointInfo::from_parts(at.public(), EndpointData::new(ways).with_user_data(text));
        let signed = info.to_pkarr_signed_packet(at, NOTE_TTL).map_err(|e| anyhow!("{e:?}"))?;
        timeout(LOOK, notes.publish(&signed)).await?.map_err(|e| anyhow!("{e:?}"))
    }

    /// Reads the note at a place: its text, and a relay.
    pub(crate) async fn read_note(&self, at: EndpointId) -> Option<(String, Option<String>)> {
        let notes = self.net()?.notes?;
        let signed = timeout(LOOK, notes.resolve(at)).await.ok()?.ok()?;
        let info = EndpointInfo::from_pkarr_signed_packet(&signed).ok()?;
        let text = info.user_data()?.as_ref().strip_prefix(NOTE)?.to_owned();
        let relay = info.relay_urls().next().map(|u| u.to_string());
        Some((text, relay))
    }

    /// Asks where the device with this ID is.
    async fn look_up(&self, id: &str) -> Option<Found> {
        if let Some((found, at)) = self.looked.lock().unwrap().get(id) {
            if at.elapsed() < if found.is_some() { FOUND } else { NOT_FOUND } {
                return found.clone();
            }
        }
        self.net()?.notes?;
        let at = self.place(id).await.public();
        let note = self.read_note(at).await;
        let found = note.and_then(|(text, relay)| Some((text.parse().ok()?, relay.map(|r| format!("{RELAY}{r}")).into_iter().collect())));
        let mut all = self.looked.lock().unwrap();
        if all.len() > 500 {
            all.clear();
        }
        all.insert(id.into(), (found.clone(), Instant::now()));
        found
    }

    fn near(&self, id: &str) -> Option<Found> {
        self.near.lock().unwrap().get(id).filter(|n| n.2.elapsed() < NEAR).map(|n| n.0.clone())
    }

    pub(crate) fn neighbours(&self) -> Vec<Found> {
        self.near.lock().unwrap().values().filter(|n| n.2.elapsed() < NEAR).map(|n| n.0.clone()).collect()
    }

    pub(crate) fn is_neighbour(&self, node: &str) -> bool {
        self.near.lock().unwrap().values().any(|n| n.2.elapsed() < NEAR && n.0 .0.to_string() == node)
    }

    /// Best known addresses (LAN + saved + relay) for reaching [node].
    pub(crate) fn peer_hints(&self, node: &EndpointId) -> Vec<String> {
        let mut hints = Vec::new();
        for n in self.near.lock().unwrap().values() {
            if n.2.elapsed() < NEAR && n.0 .0 == *node {
                hints.extend(n.0 .1.iter().cloned());
            }
        }
        if let Some(d) = self.book.lock().unwrap().by_node(&node.to_string()) {
            hints.extend(d.card.addrs.iter().cloned());
            if !d.card.relay.is_empty() {
                hints.push(format!("{RELAY}{}", d.card.relay));
            }
        }
        hints.sort();
        hints.dedup();
        hints
    }

    /// Tells the others where this device is, at first and whenever that changes (wall-clock aware).
    fn tend_note(self: &Arc<Self>, net: &Net) {
        let id = canonical(&self.settings().id);
        let relay = net.ep.addr().relay_urls().next().cloned();
        if id.is_empty() || net.notes.is_none() || relay.is_none() {
            return;
        }
        let now_key = format!("{id} {relay:?}");
        let now_wall = std::time::SystemTime::now();
        {
            let n = self.noted.lock().unwrap();
            if n.0 == now_key
                && n.1.map_or(false, |t| now_wall.duration_since(t).unwrap_or(Duration::ZERO) < NOTE_AGAIN)
            {
                return;
            }
        }
        let (me, net) = (self.clone(), net.clone());
        tokio::spawn(async move {
            me.publish_note_now(&net, false).await;
        });
    }

    pub(crate) fn node(&self) -> String {
        self.net().map(|n| n.ep.id().to_string()).unwrap_or_default()
    }

    fn slot(&self, node: EndpointId) -> Arc<Slot> {
        self.slots.lock().unwrap().entry(node).or_default().clone()
    }

    pub fn live(&self, node: EndpointId) -> Option<Connection> {
        let slot = self.slots.lock().unwrap().get(&node).cloned();
        slot?.live()
    }

    pub fn live_device(&self, id: &str) -> Option<Connection> {
        let id = canonical(id);
        let known = self.book.lock().unwrap().device(&id).and_then(|d| d.node.parse().ok());
        if let Some(c) = known.and_then(|n| self.live(n)) {
            return Some(c);
        }
        // A copy, because the other lock may not be taken while this one is held.
        let looked = self.looked.lock().unwrap().get(&id).and_then(|(f, _)| f.clone());
        let dialed = self.dialed.lock().unwrap().get(&id).copied();
        [dialed, looked.map(|f| f.0), self.near(&id).map(|f| f.0)].into_iter().flatten().find_map(|n| self.live(n))
    }

    /// A connection to the device with this ID.
    pub async fn link(self: &Arc<Self>, id: &str, addrs: &[String]) -> Res<Connection> {
        let id = canonical(id);
        if id.is_empty() || id == canonical(&self.settings().id) {
            return Err("self".into());
        }
        let c = self.find(&id, addrs).await?;
        if self.book.lock().unwrap().found(&id, &c.remote_id().to_string()) {
            self.news();
        }
        Ok(c)
    }

    async fn find(self: &Arc<Self>, id: &str, addrs: &[String]) -> Res<Connection> {
        let mut hints = addrs.to_vec();
        let mut first: Option<EndpointId> = None;
        if let Some(d) = self.book.lock().unwrap().device(id) {
            first = d.node.parse().ok();
            hints.extend(d.card.addrs.iter().cloned());
            hints.extend((!d.card.relay.is_empty()).then(|| format!("{RELAY}{}", d.card.relay)));
        }
        if let Some((node, at)) = self.near(id) {
            if *first.get_or_insert(node) == node {
                hints.extend(at);
            }
        }
        let Some(first) = first else {
            let (node, at) = self.look_up(id).await.ok_or("offline")?;
            hints.extend(at);
            return self.reach(node, &hints).await;
        };
        if let Some(c) = self.live(first) {
            return Ok(c);
        }
        let (dial, look) = (self.reach(first, &hints), self.look_up(id));
        tokio::pin!(dial, look);
        let found = tokio::select! {
            c = &mut dial => match c {
                Ok(c) => return Ok(c),
                Err(e) => {
                    let Some((node, at)) = look.await.filter(|(n, at)| *n != first || at.iter().any(|a| !hints.contains(a))) else { return Err(e) };
                    return self.reach(node, &at).await;
                }
            },
            f = &mut look => f,
        };
        match found {
            Some((node, at)) if node == first => {
                // It may be at another relay by now.
                let more = [&hints[..], &at].concat();
                let again = self.reach(first, &more);
                tokio::pin!(again);
                tokio::select! {
                    c = &mut dial => match c {
                        Ok(c) => Ok(c),
                        Err(_) => again.await,
                    },
                    c = &mut again => match c {
                        Ok(c) => Ok(c),
                        Err(_) => dial.await,
                    },
                }
            }
            // The ID leads to another device now, such as a computer that was set up again.
            Some((node, at)) => match timeout(Duration::from_secs(4), &mut dial).await {
                Ok(Ok(c)) => Ok(c),
                _ => self.reach(node, &at).await,
            },
            None => dial.await,
        }
    }

    pub async fn reach(self: &Arc<Self>, node: EndpointId, hints: &[String]) -> Res<Connection> {
        self.used.lock().unwrap().insert(node, Instant::now());
        let slot = self.slot(node);
        if let Some(c) = slot.live() {
            return Ok(c);
        }
        let asked = Instant::now();
        let news = || hints.iter().any(|h| !slot.tried.lock().unwrap().contains(h));
        let _one = match slot.dial.try_lock() {
            Ok(one) => Some(one),
            // The try that is under way does not know these addresses. No use in waiting for it.
            Err(_) if news() => None,
            Err(_) => Some(slot.dial.lock().await),
        };
        let came = slot.came.notified();
        if let Some(c) = slot.live() {
            return Ok(c);
        }
        // Another try ended in vain while this one waited for it. Nobody wants to wait twice.
        if !news() && slot.failed.lock().unwrap().map_or(false, |t| t > asked) {
            return Err("offline".into());
        }
        {
            let mut tried = slot.tried.lock().unwrap();
            if _one.is_some() {
                tried.clear();
            }
            tried.extend_from_slice(hints);
        }
        let net = self.net().ok_or("offline")?;
        if net.ep.id() == node {
            return Err("self".into());
        }
        let hints = hints.iter().filter_map(|h| match h.strip_prefix(RELAY) {
            // Also at home: when the phone leaves the Wi-Fi, a session goes on over the relay.
            Some(url) => url.parse().ok().map(TransportAddr::Relay),
            None => h.parse().ok().map(TransportAddr::Ip),
        });
        let dial = timeout(DIAL, net.ep.connect(EndpointAddr::from_parts(node, hints), ALPN));
        tokio::select! {
            c = dial => {
                let Ok(Ok(c)) = c else {
                    *slot.failed.lock().unwrap() = Some(Instant::now());
                    return Err("offline".into());
                };
                self.adopt(&c);
                let (me, c2) = (self.clone(), c.clone());
                tokio::spawn(async move { me.serve(c2).await });
                Ok(c)
            }
            // The other side was faster.
            _ = came => slot.live().ok_or_else(|| "offline".into()),
        }
    }

    /// Keeps a connection. Returns whether there is room for it.
    fn adopt(self: &Arc<Self>, c: &Connection) -> bool {
        let node = c.remote_id();
        // Whoever was asked for, or is known, always has a place.
        let asked = self.used.lock().unwrap().contains_key(&node);
        let meant = asked || self.is_known(&node);
        if !meant && self.strangers().len() >= MAX_STRANGERS {
            c.close(4u32.into(), b"busy");
            return false;
        }
        let slot = self.slot(node);
        if !self.take_in(&slot, c, self.is_known(&node)) {
            c.close(4u32.into(), b"busy");
            return false;
        }
        if meant {
            trust(c);
        }
        self.used.lock().unwrap().insert(node, Instant::now());
        slot.came.notify_waiters();
        self.member_is_back(node);
        self.changed();
        self.stir.notify_one();
        let (me, c) = (Arc::downgrade(self), c.clone());
        tokio::spawn(async move {
            c.closed().await;
            if let Some(me) = me.upgrade() {
                me.punched.lock().unwrap().remove(&c.stable_id());
                me.changed();
                me.stir.notify_one();
            }
        });
        true
    }

    /// Puts a connection to the others of the same device. One stranger does not collect them: its oldest
    /// one that carries no session makes place. Returns false when all of them do.
    fn take_in(&self, slot: &Slot, c: &Connection, known: bool) -> bool {
        let busy: HashSet<usize> = self.loads.lock().unwrap().keys().copied().collect();
        let mut all = slot.conns.lock().unwrap();
        all.retain(|c| c.close_reason().is_none());
        while !known && all.len() >= MAX_OF_ONE_STRANGER {
            let Some(i) = all.iter().position(|c| !busy.contains(&c.stable_id())) else { return false };
            all.remove(i).close(4u32.into(), b"busy");
        }
        all.push(c.clone());
        true
    }

    /// A friend, or a member of a room.
    fn is_known(&self, node: &EndpointId) -> bool {
        let node = node.to_string();
        // One lock after the other: somebody else may hold the second one and want the first.
        let friend = self.book.lock().unwrap().is_friend(&node);
        friend || self.is_member(&node)
    }

    fn strangers(&self) -> Vec<(EndpointId, Connection)> {
        let all: Vec<_> = self.slots.lock().unwrap().iter().map(|(n, s)| (*n, s.clone())).collect();
        all.into_iter().filter_map(|(n, s)| Some((n, s.live()?))).filter(|(n, _)| !self.is_known(n)).collect()
    }

    /// Ends the connections that nobody needs any more.
    fn tidy(&self) {
        for (node, c) in self.strangers() {
            let busy = self.loads.lock().unwrap().contains_key(&c.stable_id());
            if busy {
                self.used.lock().unwrap().insert(node, Instant::now());
            } else if self.used.lock().unwrap().get(&node).map_or(true, |t| t.elapsed() > IDLE) {
                c.close(3u32.into(), b"idle");
            }
        }
        self.used.lock().unwrap().retain(|n, t| t.elapsed() < 2 * IDLE || self.live(*n).is_some());
        self.near.lock().unwrap().retain(|_, n| n.2.elapsed() < NEAR);
    }

    async fn serve(self: Arc<Self>, c: Connection) {
        tokio::spawn(self.clone().read_packets(c.clone()));
        while let Ok((s, r)) = c.accept_bi().await {
            let (me, c) = (self.clone(), c.clone());
            tokio::spawn(async move { me.handle(&c, s, r).await.ok() });
        }
    }

    /// Whether the caller really has the ID that it says.
    pub(crate) async fn is_sure(&self, node: EndpointId, id: &str) -> bool {
        let id = canonical(id);
        let known = self.book.lock().unwrap().by_node(&node.to_string()).map_or(false, |d| d.known && canonical(&d.card.id) == id);
        known || self.look_up(&id).await.map_or(false, |f| f.0 == node)
    }

    async fn handle(self: &Arc<Self>, c: &Connection, mut s: SendStream, mut r: RecvStream) -> Result<()> {
        let known = self.is_known(&c.remote_id());
        if known {
            // It may have become known on this very connection.
            trust(c);
        }
        let most = if known { wire::MAX_NOTE } else { wire::MAX_FROM_STRANGER };
        let mut call: Call = match wire::receive(&mut r, most).await {
            Ok(call) => call,
            Err(e) => {
                // Such as many messages from a device that was removed here. It should not try forever.
                if most < wire::MAX_NOTE && e.to_string() == wire::TOO_LONG {
                    wire::send(&mut s, &no("stranger")).await?;
                    s.finish().ok();
                }
                return Err(e);
            }
        };
        let who = c.remote_id().to_string();
        let mut friend = self.book.lock().unwrap().is_friend(&who);
        // A call to this device alone is like a message. One in a room does not make the two known.
        let rings = call.s == "signal" && call.v["room"].is_null();
        if !friend && (rings || matches!(call.s.as_str(), "say" | "seen" | "change" | "file")) {
            friend = self.know_member(&who).await;
        }
        let me = self.settings();
        match call.s.as_str() {
            "room" => return self.room_called(c, call.v, s, r).await,
            "lan" => return self.lan_called(c, call.v, s, r).await,
            // The ID may have moved on to another device, and this one still has an old note.
            "hi" | "desk" if call.v["to"].as_str().map_or(false, |to| canonical(to) != canonical(&me.id)) => wire::send(&mut s, &no("moved")).await?,
            // Whoever does not know the ID does not hear it here. The note of a room names the keys of its
            // members, and the ID is where somebody would try passwords.
            "hi" if !known && !call.v["to"].is_string() => wire::send(&mut s, &json!({ "ok": true })).await?,
            "hi" => wire::send(&mut s, &json!({ "ok": true, "id": me.id })).await?,
            "desk" => {
                if me.desk == 0 {
                    return wire::send(&mut s, &no("not-sharing")).await;
                }
                // What it says about itself ends up in a log and on the screen.
                let from: String = call.from.chars().filter(|c| !c.is_control()).take(100).collect();
                // Anybody can leave a note under an ID. One that belongs to a device that this one knows by its
                // key counts for that device only.
                let sure = me.check_ids && !self.is_other_device(&from, &who) && self.is_sure(c.remote_id(), &from).await;
                let Ok(mut tcp) = TcpStream::connect(("127.0.0.1", me.desk)).await else {
                    return wire::send(&mut s, &no("not-sharing")).await;
                };
                let at = c.paths().iter().find(|p| p.is_selected()).and_then(|p| match p.remote_addr() {
                    TransportAddr::Ip(a) => Some(a.to_string()),
                    _ => None,
                });
                let line = json!({ "k": me.desk_token, "from": from, "node": who, "friend": friend, "sure": sure, "at": at });
                wire::write_line(&mut tcp, &line).await?;
                let told = (known || call.v["to"].is_string()).then_some(me.id);
                wire::send(&mut s, &json!({ "ok": true, "id": told })).await?;
                s.set_priority(10).ok();
                return self.carry_app(c, s, r, tcp).await;
            }
            "punch" => return self.punched_by(c, call.v, s, r).await,
            "power" => {
                // Only a device that had a session here, after the password of this one or a yes of its
                // user. Being in a room together, or having been controlled from here, is not enough.
                let paired = self
                    .book
                    .lock()
                    .unwrap()
                    .by_node(&who)
                    .map_or(false, |d| d.known && d.controls);
                if !paired {
                    return wire::send(&mut s, &no("stranger")).await;
                }
                let action = call.v["action"].as_str().unwrap_or_default();
                if !matches!(action, "lock" | "sleep" | "restart" | "shutdown") {
                    return wire::send(&mut s, &no("invalid")).await;
                }
                if me.desk == 0 {
                    return wire::send(&mut s, &no("not-sharing")).await;
                }
                let Ok(mut tcp) = TcpStream::connect(("127.0.0.1", me.desk)).await else {
                    return wire::send(&mut s, &no("not-sharing")).await;
                };
                let line = json!({
                    "k": me.desk_token,
                    "power": action,
                    "from": call.from,
                    "node": who,
                });
                if wire::write_line(&mut tcp, &line).await.is_err() {
                    return wire::send(&mut s, &no("failed")).await;
                }
                let reply = timeout(Duration::from_secs(5), wire::read_line(&mut tcp))
                    .await
                    .ok()
                    .and_then(Result::ok)
                    .unwrap_or_else(|| no("failed"));
                wire::send(&mut s, &reply).await?;
            }
            "wake" if friend || self.is_lan_member(&who) => {
                let mut macs: Vec<String> = serde_json::from_value(call.v["macs"].take()).unwrap_or_default();
                let target_id = call.v["id"].as_str().unwrap_or_default().to_owned();
                let target_node = call.v["node"].as_str().unwrap_or_default().to_owned();
                let mut target_addrs: Vec<String> = serde_json::from_value(call.v["addrs"].take()).unwrap_or_default();
                let force = call.v["force"] == true;
                {
                    let b = self.book.lock().unwrap();
                    if macs.is_empty() {
                        macs = b.macs_for(&target_id, &target_node);
                    }
                    target_addrs.extend(b.addrs_for(&target_id, &target_node));
                }
                if let Some((near_addrs, near_macs)) = self.near_target_info(&target_id, &target_node) {
                    target_addrs.extend(near_addrs);
                    if macs.is_empty() {
                        macs = near_macs;
                    }
                }
                target_addrs.sort();
                target_addrs.dedup();
                let own_lans = self.own_lans();
                let has_lan = !own_lans.is_empty();
                let seen_on_same_lan = self
                    .book
                    .lock()
                    .unwrap()
                    .lan_sight(&target_id, &target_node)
                    .map_or(false, |sight| wake::same_subnet(&own_lans, &sight.addrs));
                let same_lan = has_lan
                    && (wake::same_subnet(&own_lans, &target_addrs)
                        || self.is_near_target(&target_id, &target_node)
                        || seen_on_same_lan);
                let target_ips = wake::extract_lan_ips(&target_addrs);
                let should_send = has_lan && (same_lan || force || target_ips.is_empty());
                let sent = should_send && wake::send_on_lans(&macs, &own_lans, &target_ips);
                wire::send(&mut s, &json!({ "ok": sent, "same_lan": same_lan, "lan": has_lan })).await?;
            }
            "signal" if friend || self.is_member(&who) => {
                let reply = self.signal_came(who, call.v);
                wire::send(&mut s, &reply).await?;
            }
            // Whoever is in the book or in a room with this device. Others do not learn what it is.
            "specs" if friend || self.is_member(&who) => {
                let reply = if me.specs.is_null() { no("not-ready") } else { json!({ "ok": true, "specs": me.specs }) };
                wire::send(&mut s, &reply).await?;
            }
            _ if !friend => wire::send(&mut s, &no("stranger")).await?,
            "hello" => {
                let card: Card = serde_json::from_value(call.v).unwrap_or_default();
                let mine = self.card(&who);
                let news = {
                    let mut b = self.book.lock().unwrap();
                    b.saw(&who);
                    b.hello(&who, card)
                };
                if news {
                    self.news();
                }
                wire::send(&mut s, &json!({ "ok": true, "card": mine })).await?;
            }
            "say" => {
                let notes: Vec<Note> = serde_json::from_value(call.v).unwrap_or_default();
                if self.book.lock().unwrap().take(&who, notes) {
                    self.news();
                }
                wire::send(&mut s, &json!({ "ok": true })).await?;
            }
            "seen" => {
                let mids: Vec<String> = serde_json::from_value(call.v).unwrap_or_default();
                if self.book.lock().unwrap().were_read(&who, &mids) {
                    self.news();
                }
                wire::send(&mut s, &json!({ "ok": true })).await?;
            }
            "change" => {
                let all: Vec<Change> = serde_json::from_value(call.v).unwrap_or_default();
                if self.book.lock().unwrap().were_changed(&who, all) {
                    self.news();
                }
                wire::send(&mut s, &json!({ "ok": true })).await?;
            }
            "file" => return self.file_called(c, call.v, s, r).await,
            _ => wire::send(&mut s, &no("not here")).await?,
        }
        s.finish().ok();
        Ok(())
    }

    pub(crate) async fn ask(&self, c: &Connection, what: &str, v: Value) -> Result<(SendStream, RecvStream, Value)> {
        let from = self.settings().id;
        self.used.lock().unwrap().insert(c.remote_id(), Instant::now());
        let (mut s, mut r) = timeout(ANSWER, c.open_bi()).await??;
        wire::send(&mut s, &Call { from, s: what.into(), v }).await?;
        let reply = timeout(ANSWER, wire::receive(&mut r, wire::MAX_NOTE)).await??;
        Ok((s, r, reply))
    }

    /// Asks the device with this ID. A connection that died unnoticed is replaced once.
    async fn ask_device(self: &Arc<Self>, id: &str, what: &str, v: Value) -> Res<(Connection, SendStream, RecvStream, Value)> {
        self.ask_key(id, None, what, v).await
    }

    /// The same for one whose key is known, such as a member of a room.
    async fn ask_key(self: &Arc<Self>, id: &str, node: Option<EndpointId>, what: &str, v: Value) -> Res<(Connection, SendStream, RecvStream, Value)> {
        for last in [false, true] {
            let c = match node {
                Some(n) => self.reach(n, &self.peer_hints(&n)).await?,
                None => self.link(id, &[]).await?,
            };
            match self.ask(&c, what, v.clone()).await {
                Ok((_, _, reply)) if reply["e"] == "moved" => {
                    self.looked.lock().unwrap().remove(&canonical(id));
                    if last {
                        return Err("offline".into());
                    }
                }
                Ok((s, r, reply)) => return Ok((c, s, r, reply)),
                Err(_) if last => {}
                // A session on it may go on as soon as the network is back, so it only goes out of the way.
                Err(_) if self.loads.lock().unwrap().contains_key(&c.stable_id()) => {
                    self.slot(c.remote_id()).conns.lock().unwrap().retain(|o| o.stable_id() != c.stable_id());
                    self.changed();
                }
                Err(_) => c.close(2u32.into(), b"no answer"),
            }
        }
        Err("offline".into())
    }

    // ---- remote control ----

    /// Whether this target has known MAC addresses and is not an Android device (eligible for auto-wake on Connect).
    fn can_auto_wake(&self, id: &str) -> bool {
        let b = self.book.lock().unwrap();
        let dev = b.device(id);
        let is_android = dev.map_or(false, |d| d.card.os.eq_ignore_ascii_case("android"));
        if is_android {
            return false;
        }
        let node = dev.map(|d| d.node.clone()).unwrap_or_default();
        if !b.macs_for(id, &node).is_empty() {
            return true;
        }
        drop(b);
        self.near_target_info(id, &node)
            .map_or(false, |(_, macs)| !macs.is_empty())
    }

    /// Executes a remote power action (`lock`, `sleep`, `restart`, `shutdown`) on a paired device.
    async fn power(self: &Arc<Self>, v: &Value) -> Value {
        let id = v["id"].as_str().unwrap_or_default().trim().to_owned();
        let action = v["action"].as_str().unwrap_or_default().trim().to_owned();
        if id.is_empty() || !matches!(action.as_str(), "lock" | "sleep" | "restart" | "shutdown") {
            return json!({ "error": "Failed" });
        }
        match self.ask_device(&id, "power", json!({ "action": action })).await {
            Ok((_, _, _, reply)) if reply["ok"] == true => json!({ "ok": true }),
            Ok((_, _, _, reply)) => {
                let err = match reply["e"].as_str().unwrap_or_default() {
                    "stranger" => "power-not-paired-tip",
                    "unsupported" => "power-unsupported-tip",
                    "not-sharing" => "not-sharing",
                    _ => "Failed",
                };
                json!({ "error": err })
            }
            Err(e) => json!({ "error": e }),
        }
    }

    /// What another device is made of, or this one.
    async fn specs(self: &Arc<Self>, v: &Value) -> Value {
        let id = v["id"].as_str().unwrap_or_default().trim();
        let node: Option<EndpointId> = v["node"].as_str().and_then(|n| n.trim().parse().ok());
        let me = self.settings();
        if v["me"] == true || node.map_or(false, |n| n.to_string() == self.node()) || (!id.is_empty() && canonical(id) == canonical(&me.id)) {
            return if me.specs.is_null() { json!({ "error": "specs-not-ready" }) } else { json!({ "ok": true, "specs": me.specs }) };
        }
        if id.is_empty() && node.is_none() {
            return json!({ "error": "Failed" });
        }
        match self.ask_key(id, node, "specs", Value::Null).await {
            Ok((_, _, _, reply)) if reply["ok"] == true => json!({ "ok": true, "specs": reply["specs"] }),
            Ok((_, _, _, reply)) => json!({ "error": match reply["e"].as_str().unwrap_or_default() {
                "stranger" => "specs-stranger",
                "not here" => "specs-too-old",
                "not-ready" => "specs-not-ready",
                _ => "Failed",
            } }),
            Err(e) => json!({ "error": e }),
        }
    }

    /// The app on this device wants to talk to another device.
    /// If a wakeable PC is asleep/offline, automatically sends Wake-on-LAN (local or via same-LAN
    /// helper) and retries briefly so connecting wakes it from sleep seamlessly.
    async fn enter(self: Arc<Self>, mut tcp: TcpStream) -> Option<()> {
        let v = wire::read_line(&mut tcp).await.ok()?;
        if v["k"] != self.entry.1.as_str() {
            return None;
        }
        if v["put"].is_object() {
            return self.put_file(&v["put"], tcp).await.ok();
        }
        if v["get"].is_u64() || v["get"].is_object() {
            return self.get_file(&v["get"], tcp).await.ok();
        }
        let to = v["to"].as_str().unwrap_or_default().to_owned();
        let mut connected = self.ask_device(&to, "desk", json!({ "to": to })).await;
        if matches!(&connected, Err(e) if e == "offline") && self.can_auto_wake(&to) {
            let wake_res = self.wake(&json!({ "id": to })).await;
            if wake_res["ok"] == true {
                let deadline = Instant::now() + Duration::from_secs(18);
                while Instant::now() < deadline {
                    sleep(Duration::from_millis(1200)).await;
                    self.looked.lock().unwrap().remove(&canonical(&to));
                    if let Some(t) = self.touch.lock().unwrap().get_mut(&canonical(&to)) {
                        t.next = None;
                    }
                    let remaining = deadline.saturating_duration_since(Instant::now());
                    if remaining.is_zero() {
                        break;
                    }
                    if let Ok(Ok(a)) = timeout(
                        remaining.min(Duration::from_secs(5)),
                        self.ask_device(&to, "desk", json!({ "to": to })),
                    )
                    .await
                    {
                        connected = Ok(a);
                        break;
                    }
                }
            }
        }
        let (c, s, r, reply) = match connected {
            Ok(a) => a,
            Err(e) => {
                wire::write_line(&mut tcp, &no(&e)).await.ok();
                return None;
            }
        };
        if reply["ok"] != true {
            wire::write_line(&mut tcp, &reply).await.ok();
            return None;
        }
        let end = Instant::now() + WAIT_FOR_DIRECT;
        while !wire::way(&c).0 && Instant::now() < end {
            sleep(Duration::from_millis(40)).await;
        }
        let (direct, ms) = wire::way(&c);
        self.dialed.lock().unwrap().insert(canonical(&to), c.remote_id());
        tokio::spawn(self.clone().punch(c.clone()));
        wire::write_line(&mut tcp, &json!({ "ok": true, "id": reply["id"], "direct": direct, "ms": ms })).await.ok()?;
        s.set_priority(10).ok();
        self.carry_app(&c, s, r, tcp).await.ok()
    }

    /// Carries a connection of the app until one side ends it.
    pub(crate) async fn carry_app(self: &Arc<Self>, c: &Connection, s: SendStream, r: RecvStream, tcp: TcpStream) -> Result<()> {
        let _load = self.load(c);
        wire::pipe(c, s, r, tcp).await
    }

    /// Nobody closes the connection as long as this is there.
    pub(crate) fn load(self: &Arc<Self>, c: &Connection) -> Load {
        self.loads.lock().unwrap().entry(c.stable_id()).or_insert_with(|| (c.clone(), 0)).1 += 1;
        Load(self.clone(), c.stable_id())
    }

    // ---- a direct way where iroh finds none ----

    async fn stun(&self) -> Vec<SocketAddrV4> {
        let own = self.settings().stun;
        let names: Vec<String> = if own.is_empty() { STUN.map(str::to_owned).to_vec() } else { own };
        let mut all = vec![];
        for n in names {
            let found = timeout(Duration::from_secs(2), tokio::net::lookup_host(n)).await;
            let v4 = found.ok().and_then(|f| f.ok()).and_then(|mut f| f.find_map(|a| if let SocketAddr::V4(a) = a { Some(a) } else { None }));
            all.extend(v4);
        }
        all
    }

    pub(crate) async fn punch(self: Arc<Self>, c: Connection) -> Option<()> {
        sleep(Duration::from_millis(2500)).await;
        if wire::way(&c).0 || c.close_reason().is_some() || !self.punched.lock().unwrap().insert(c.stable_id()) {
            return None;
        }
        use punch::Net as _;
        let first = punch::Real.bind().await.ok()?;
        let servers = self.stun().await;
        let mine = punch::look(&first, &servers).await?;
        let tag = punch::new_tag();
        let (mut s, mut r) = c.open_bi().await.ok()?;
        let from = self.settings().id;
        let v = json!({ "nat": mine, "tag": crate::keys::hex(&tag) });
        wire::send(&mut s, &Call { from, s: "punch".into(), v }).await.ok()?;
        let reply: Value = wire::receive(&mut r, 4096).await.ok()?;
        let theirs: punch::Nat = serde_json::from_value(reply["nat"].clone()).ok()?;
        let (sock, peer) = punch::meet(&punch::Real, first, &mine, &theirs, tag, true).await?;
        self.carry(c, sock, peer, tag, s, r).await.ok()
    }

    async fn punched_by(self: &Arc<Self>, c: &Connection, v: Value, mut s: SendStream, r: RecvStream) -> Result<()> {
        use punch::Net as _;
        let theirs: punch::Nat = serde_json::from_value(v["nat"].clone())?;
        let tag = crate::keys::unhex(v["tag"].as_str().unwrap_or_default()).context("tag")?;
        // Once for a connection, and only for one that is of use.
        let busy = self.loads.lock().unwrap().contains_key(&c.stable_id()) || self.is_known(&c.remote_id());
        if !self.punched.lock().unwrap().insert(c.stable_id()) || !busy {
            return wire::send(&mut s, &no("not now")).await;
        }
        let first = punch::Real.bind().await?;
        let servers = self.stun().await;
        let Some(mine) = punch::look(&first, &servers).await else {
            return wire::send(&mut s, &no("no-udp")).await;
        };
        wire::send(&mut s, &json!({ "nat": mine })).await?;
        let Some((sock, peer)) = punch::meet(&punch::Real, first, &mine, &theirs, tag, false).await else { return Ok(()) };
        self.carry(c.clone(), sock, peer, tag, s, r).await
    }

    /// Tells iroh about the way that was found. The running connection moves there by itself.
    async fn carry(self: &Arc<Self>, c: Connection, sock: Arc<tokio::net::UdpSocket>, peer: SocketAddrV4, tag: [u8; 16], mut s: SendStream, mut r: RecvStream) -> Result<()> {
        let ep = self.net().context("closed")?.ep;
        let port = ep.bound_sockets().iter().find(|a| a.is_ipv4()).context("no socket")?.port();
        let (at, task) = punch::carry(sock, peer, port, tag).await?;
        wire::send(&mut s, &json!({ "at": at })).await?;
        let reply: Result<Value> = wire::receive(&mut r, 4096).await;
        // Where the other side reaches this one, on its own device.
        let theirs = reply.ok().and_then(|v| v["at"].as_str()?.parse::<SocketAddr>().ok()).filter(|a| a.ip().is_loopback());
        if let Some(theirs) = theirs {
            ep.add_external_addr(theirs).await;
            c.closed().await;
            ep.remove_external_addr(&theirs).await;
        }
        task.abort();
        Ok(())
    }

    // ---- devices and messages ----

    pub fn own_ips(&self) -> Vec<IpAddr> {
        self.net().map(|n| n.ep.addr().ip_addrs().map(|a| a.ip()).filter(|i| is_private(*i)).collect()).unwrap_or_default()
    }

    /// Physical local IPv4 networks of this device (Wi-Fi / Ethernet), excluding cellular, VPNs,
    /// CGNAT, and Byte Connect virtual LAN rooms.
    pub fn own_lans(&self) -> Vec<wake::LanNet> {
        let mut out: Vec<wake::LanNet> = match self.settings().lan_nets {
            Some(list) => list.iter().filter_map(|s| wake::parse_cidr(s)).collect(),
            None => self
                .own_ips()
                .into_iter()
                .filter_map(|ip| match ip {
                    IpAddr::V4(v4) if wake::is_lan_ipv4(v4) => Some(wake::LanNet { ip: v4, prefix: 24 }),
                    _ => None,
                })
                .collect(),
        };
        out.sort_by_key(|n| (n.ip, n.prefix));
        out.dedup();
        out
    }

    fn is_near_target(&self, id: &str, node: &str) -> bool {
        let canon = canonical(id);
        self.near.lock().unwrap().iter().any(|(k, n)| {
            n.2.elapsed() < NEAR
                && ((!canon.is_empty() && *k == canon) || (!node.is_empty() && n.0 .0.to_string() == node))
        })
    }

    fn near_target_info(&self, id: &str, node: &str) -> Option<(Vec<String>, Vec<String>)> {
        let canon = canonical(id);
        let near = self.near.lock().unwrap();
        let found = near.iter().find(|(k, n)| {
            n.2.elapsed() < NEAR
                && ((!canon.is_empty() && k.as_str() == canon) || (!node.is_empty() && n.0 .0.to_string() == node))
        })?;
        Some((found.1 .0 .1.clone(), found.1 .1.macs.clone()))
    }

    /// What this device says about itself. A stranger from the list gets to know the name only.
    fn card(&self, to: &str) -> Card {
        let s = self.settings();
        let mut card = Card { id: s.id, name: s.name, os: s.os, ..Default::default() };
        let (is_friend, is_known) = self
            .book
            .lock()
            .unwrap()
            .by_node(to)
            .map_or((false, false), |d| (d.is_friend(), d.known));
        if !is_friend {
            return card;
        }
        if let Some(net) = self.net() {
            let port = net.ep.bound_sockets().iter().find(|a| a.is_ipv4()).map_or(PORT, |a| a.port());
            let mut addrs: Vec<String> = if s.lan_nets.is_some() {
                self.own_lans().into_iter().map(|n| format!("{}:{port}", n.ip)).collect()
            } else {
                net.ep.addr().ip_addrs().filter(|a| is_private(a.ip())).map(|a| a.to_string()).collect()
            };
            addrs.sort();
            addrs.dedup();
            card.addrs = addrs;
            card.relay = net.ep.addr().relay_urls().next().map(|u| u.to_string()).unwrap_or_default();
        }
        if is_known {
            (card.user, card.macs) = (s.user, s.macs);
        }
        card
    }

    /// Exchanges what is new with a device of the book: who the two are, and the messages.
    async fn greet(self: &Arc<Self>, c: &Connection) -> Res<()> {
        let who = c.remote_id().to_string();
        let card = self.card(&who);
        let (_, _, mut reply) = self.ask(c, "hello", json!(card)).await.map_err(|_| "offline")?;
        let known = reply["ok"] == true;
        if known {
            let theirs: Card = serde_json::from_value(reply["card"].take()).unwrap_or_default();
            let relay: Option<RelayUrl> = theirs.relay.parse().ok();
            let news = {
                let mut b = self.book.lock().unwrap();
                b.saw(&who);
                b.hello(&who, theirs)
            };
            if news {
                self.news();
            }
            // A connection that was made at home knows only the ways there.
            if let (Some(url), Some(net)) = (relay, self.net()) {
                net.ep.add_ways(EndpointAddr::from_parts(c.remote_id(), [TransportAddr::Relay(url)])).await;
            }
        }
        loop {
            let notes = self.book.lock().unwrap().waiting(&who);
            if notes.is_empty() {
                break;
            }
            let (_, _, reply) = self.ask(c, "say", json!(notes)).await.map_err(|_| "offline")?;
            let state = if reply["ok"] == true { ARRIVED } else { REFUSED };
            self.book.lock().unwrap().mark(&notes, state);
            self.news();
        }
        loop {
            let all = self.book.lock().unwrap().changes_for(&who);
            if all.is_empty() {
                break;
            }
            // An older version does not know what that is, and keeps what it has.
            self.ask(c, "change", json!(all)).await.map_err(|_| "offline")?;
            self.book.lock().unwrap().changes_told(&who, &all);
            self.news();
        }
        let read = self.book.lock().unwrap().to_tell(&who);
        if !read.is_empty() {
            // An older version does not know what that is. It is told once and not again.
            self.ask(c, "seen", json!(read)).await.map_err(|_| "offline")?;
            self.book.lock().unwrap().told(&who, &read);
            self.news();
        }
        // A big file takes its time, and what is written meanwhile does not wait for it.
        tokio::spawn(self.clone().send_files(c.clone()));
        Ok(())
    }

    /// Runs every few seconds and after every change.
    async fn tend(self: &Arc<Self>) {
        let wall_jump = {
            let now = std::time::SystemTime::now();
            let mut last = self.last_wall.lock().unwrap();
            let delta = now.duration_since(*last).unwrap_or(Duration::ZERO);
            *last = now;
            delta >= SLEEP_GAP
        };
        if self.net().is_none() {
            self.open_net().await.ok();
            return;
        }
        if wall_jump {
            self.on_network_changed().await;
        }
        let Some(net) = self.net() else {
            return;
        };
        self.save();
        self.tend_relay(&net).await;
        let Some(net) = self.net() else {
            return;
        };
        self.tend_note(&net);
        self.slots.lock().unwrap().retain(|_, s| Arc::strong_count(s) > 1 || s.live().is_some());
        self.tidy();
        // The devices in the list are always kept in touch, the others only when there is news for them.
        let all: Vec<(String, String, bool, usize)> = {
            let b = self.book.lock().unwrap();
            b.devices()
                .map(|d| {
                    let file = self.files.may_try(&d.node) && b.waiting_file(&d.node).is_some();
                    let waiting = b.waiting(&d.node).len() + b.to_tell(&d.node).len() + b.changes_for(&d.node).len() + file as usize;
                    (canonical(&d.card.id), d.node.clone(), d.listed || waiting > 0, waiting)
                })
                .collect()
        };
        for (id, node, wanted, waiting) in all {
            let live = node.parse().ok().and_then(|n| self.live(n));
            // Said once on every connection, and again when it changed.
            let said = live.as_ref().map(|c| format!("{} {}", c.stable_id(), digest(&json!(self.card(&node)).to_string())));
            {
                let mut touch = self.touch.lock().unwrap();
                let t = touch.entry(id.clone()).or_default();
                let even = said.as_ref().map_or(!wanted, |s| t.synced == *s && waiting == 0);
                if even || !t.due() {
                    continue;
                }
                t.busy = true;
            }
            let me = self.clone();
            tokio::spawn(async move {
                let c = match live {
                    Some(c) => Ok(c),
                    None => me.link(&id, &[]).await,
                };
                let ok = match c {
                    Ok(c) => {
                        let done = me.greet(&c).await;
                        if done.is_err() && !me.loads.lock().unwrap().contains_key(&c.stable_id()) {
                            c.close(2u32.into(), b"no answer");
                        } else if done.is_err() {
                            // A session on it may go on as soon as the network is back.
                            me.slot(c.remote_id()).conns.lock().unwrap().retain(|o| o.stable_id() != c.stable_id());
                            me.changed();
                        }
                        let said = format!("{} {}", c.stable_id(), digest(&json!(me.card(&c.remote_id().to_string())).to_string()));
                        done.map(|_| said)
                    }
                    Err(e) => Err(e),
                };
                if let Some(t) = me.touch.lock().unwrap().get_mut(&id) {
                    if let Ok(said) = &ok {
                        t.synced = said.clone();
                    }
                    t.done(ok.is_ok());
                }
            });
        }
        self.tend_room().await;
    }

    /// The user is looking, or the network changed: no waiting until the next try.
    pub fn hurry(&self) {
        for t in self.touch.lock().unwrap().values_mut() {
            t.next = None;
        }
        self.mine.lock().unwrap().hurry();
        self.stir.notify_one();
    }

    /// Looks again soon at what is to be done.
    pub(crate) fn stir_soon(&self) {
        self.stir.notify_one();
    }

    /// There is something new for this device.
    pub(crate) fn hurry_to(&self, id: &str) {
        if let Some(t) = self.touch.lock().unwrap().get_mut(&canonical(id)) {
            t.next = None;
        }
    }

    fn devices(&self) -> Vec<Value> {
        let all: Vec<_> = self.book.lock().unwrap().devices().cloned().collect();
        all.into_iter()
            .map(|d| {
                let way = d.node.parse().ok().and_then(|n| self.live(n)).map(|c| wire::way(&c));
                json!({
                    "id": d.card.id, "node": d.node, "name": d.card.name, "alias": d.alias, "user": d.card.user, "os": d.card.os,
                    "listed": d.listed, "known": d.known, "online": way.is_some(),
                    "direct": way.map_or(false, |w| w.0), "ms": way.map_or(0, |w| w.1),
                    "seen": d.seen, "wake": !d.card.macs.is_empty(),
                })
            })
            .collect()
    }

    fn status(&self) -> Value {
        let online = self.net().as_ref().map_or(false, Self::has_relay);
        let relay = self.relay.lock().unwrap().0.as_ref().map(|r| r.to_string());
        json!({ "v": self.version.load(SeqCst), "online": online, "relay": relay, "lan": !self.own_ips().is_empty(), "devices": self.devices() })
    }

    /// Which of these answer now. The ones that nobody asked about lately are tried in the background.
    fn online(self: &Arc<Self>, ids: Vec<String>) -> Value {
        let mut on = vec![];
        for id in ids {
            if let Some(c) = self.live_device(&id) {
                self.used.lock().unwrap().insert(c.remote_id(), Instant::now());
                on.push(id);
                continue;
            }
            if canonical(&id) == canonical(&self.settings().id) {
                on.push(id);
                continue;
            }
            let mut asked = self.asked_for.lock().unwrap();
            if asked.len() > 500 {
                asked.clear();
            }
            if asked.get(&id).map_or(true, |t| t.elapsed() > Duration::from_secs(5)) {
                asked.insert(id.clone(), Instant::now());
                let me = self.clone();
                tokio::spawn(async move {
                    if let Ok((c, _, _, reply)) = me.ask_device(&id, "hi", json!({ "to": id })).await {
                        if reply["ok"] == true {
                            me.dialed.lock().unwrap().insert(canonical(&id), c.remote_id());
                            me.changed();
                        }
                    }
                });
            }
        }
        json!({ "ok": true, "online": on })
    }

    async fn ask_wake_candidate(
        self: &Arc<Self>,
        cand_id: &str,
        cand_node: &str,
        hints: &[String],
        payload: &Value,
        gate: &tokio::sync::Semaphore,
    ) -> Result<Value, &'static str> {
        // Whoever sent the packet keeps its place, so no more than that ever send it.
        let ask = |c: Connection| async move {
            let place = gate.acquire().await?;
            let (_, _, r) = self.ask(&c, "wake", payload.clone()).await?;
            if r["ok"] == true {
                place.forget();
            }
            anyhow::Ok(r)
        };
        let expected: Option<EndpointId> = cand_node.parse().ok();
        if let Some(node) = expected {
            if let Some(c) = self.live(node) {
                match ask(c.clone()).await {
                    Ok(r) => return Ok(r),
                    Err(_) => {
                        if self.loads.lock().unwrap().contains_key(&c.stable_id()) {
                            self.slot(c.remote_id())
                                .conns
                                .lock()
                                .unwrap()
                                .retain(|o| o.stable_id() != c.stable_id());
                            self.changed();
                        } else {
                            c.close(2u32.into(), b"no answer");
                        }
                    }
                }
            }
        }
        let conn = if !cand_id.is_empty() {
            match self.link(cand_id, hints).await {
                Ok(c) if expected.map_or(true, |n| c.remote_id() == n) => Ok(c),
                _ => match expected {
                    Some(n) => self.reach(n, hints).await,
                    None => Err("offline".into()),
                },
            }
        } else if let Some(n) = expected {
            self.reach(n, hints).await
        } else {
            Err("offline".into())
        };
        let Ok(c) = conn else {
            return Err("offline");
        };
        ask(c).await.map_err(|_| "offline")
    }

    async fn wake(self: &Arc<Self>, v: &Value) -> Value {
        let id = v["id"].as_str().unwrap_or_default().to_owned();
        let via_target = v["via"].as_str().unwrap_or_default().trim().to_owned();
        let force = v["force"] == true;
        // Allow caller to supply fresh OS-detected LAN networks for this call (zero lag after Wi-Fi toggle).
        let override_lans: Option<Vec<wake::LanNet>> = v.get("lan_nets").and_then(|ln| {
            let arr = ln.as_array()?;
            let mut out: Vec<wake::LanNet> = arr
                .iter()
                .filter_map(|x| x.as_str().and_then(wake::parse_cidr))
                .collect();
            out.sort_by_key(|n| (n.ip, n.prefix));
            out.dedup();
            Some(out)
        });
        let (target_node, mut macs, mut target_addrs) = {
            let b = self.book.lock().unwrap();
            let dev = b.device(&id);
            let node = dev.map(|d| d.node.clone()).unwrap_or_default();
            let macs = b.macs_for(&id, &node);
            let addrs = b.addrs_for(&id, &node);
            (node, macs, addrs)
        };
        if let Some((near_addrs, near_macs)) = self.near_target_info(&id, &target_node) {
            target_addrs.extend(near_addrs);
            if macs.is_empty() {
                macs = near_macs;
            }
        }
        target_addrs.sort();
        target_addrs.dedup();
        if macs.is_empty() {
            return json!({ "error": "Bu cihazın ağ adresi henüz bilinmiyor. Cihaz açıkken bir kez bağlanmalı" });
        }

        // Gather all trusted helper candidates: all friends (listed or known) + all LAN room members.
        struct Candidate {
            id: String,
            node: String,
            name: String,
            hints: Vec<String>,
            same_lan_hint: bool,
            online_now: bool,
        }
        let target_canon = canonical(&id);
        let my_node = self.node();
        let my_canon = canonical(&self.settings().id);
        let mut by_key: HashMap<String, (String, String, String, Vec<String>, Vec<String>)> = HashMap::new();
        {
            let b = self.book.lock().unwrap();
            for d in b.devices() {
                if !d.is_friend() {
                    continue;
                }
                let d_canon = canonical(&d.card.id);
                if d_canon == target_canon || d_canon == my_canon || (!target_node.is_empty() && d.node == target_node) || (!my_node.is_empty() && d.node == my_node) {
                    continue;
                }
                let key = if !d.node.is_empty() { d.node.clone() } else { format!("id:{d_canon}") };
                let name = if !d.alias.is_empty() {
                    d.alias.clone()
                } else if !d.card.name.is_empty() {
                    d.card.name.clone()
                } else {
                    d.card.id.clone()
                };
                let mut hints = d.card.addrs.clone();
                if !d.card.relay.is_empty() {
                    hints.push(format!("{RELAY}{}", d.card.relay));
                }
                by_key.insert(key, (d.card.id.clone(), d.node.clone(), name, d.card.addrs.clone(), hints));
            }
        }
        for (r_id, r_node, r_name, r_home) in self.room_wake_candidates() {
            let r_canon = canonical(&r_id);
            if (!target_node.is_empty() && r_node == target_node) || (!r_canon.is_empty() && (r_canon == target_canon || r_canon == my_canon)) {
                continue;
            }
            let entry = by_key.entry(r_node.clone()).or_insert_with(|| {
                let name = if !r_name.is_empty() { r_name.clone() } else { r_id.clone() };
                (r_id.clone(), r_node.clone(), name, Vec::new(), Vec::new())
            });
            if entry.0.is_empty() && !r_id.is_empty() {
                entry.0 = r_id;
            }
            for ip in r_home {
                if !entry.3.contains(&ip) {
                    entry.3.push(ip.clone());
                }
                let addr = format!("{ip}:{PORT}");
                if !entry.4.contains(&addr) {
                    entry.4.push(addr);
                }
            }
        }
        let mut candidates: Vec<Candidate> = by_key
            .into_values()
            .map(|(c_id, c_node, name, mut addrs, mut hints)| {
                if let Ok(ep_id) = c_node.parse::<EndpointId>() {
                    hints.extend(self.peer_hints(&ep_id));
                }
                if let Some((near_addrs, _)) = self.near_target_info(&c_id, &c_node) {
                    addrs.extend(near_addrs.iter().cloned());
                    hints.extend(near_addrs);
                }
                hints.sort();
                hints.dedup();
                let same_lan_hint = !target_addrs.is_empty() && wake::addrs_share_subnet(&addrs, &target_addrs);
                let online_now = c_node.parse::<EndpointId>().ok().and_then(|n| self.live(n)).is_some();
                Candidate { id: c_id, node: c_node, name, hints, same_lan_hint, online_now }
            })
            .collect();
        candidates.sort_by(|a, b| {
            b.same_lan_hint
                .cmp(&a.same_lan_hint)
                .then_with(|| b.online_now.cmp(&a.online_now))
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
        });

        let base_payload = json!({
            "macs": macs,
            "id": id,
            "node": target_node,
            "addrs": target_addrs,
            "force": force,
        });

        // Manual relay mode: user explicitly picked a device to route the WOL packet through.
        if !via_target.is_empty() {
            if let Some(net) = self.net() {
                if net.notes.is_some() && !Self::has_relay(&net) {
                    net.ep.network_change().await;
                    self.look_for_relay(Duration::from_millis(700)).await;
                }
            }
            let via_canon = canonical(&via_target);
            let picked = candidates
                .into_iter()
                .find(|c| c.node == via_target || (!c.id.is_empty() && canonical(&c.id) == via_canon));
            let (c_id, c_node, c_name, c_hints) = match picked {
                Some(c) => (c.id, c.node, c.name, c.hints),
                None => {
                    if via_target.parse::<EndpointId>().is_ok() {
                        (String::new(), via_target.clone(), via_target.clone(), Vec::new())
                    } else {
                        (via_target.clone(), String::new(), via_target.clone(), Vec::new())
                    }
                }
            };
            let mut forced_payload = base_payload;
            forced_payload["force"] = json!(true);
            return match timeout(
                Duration::from_secs(9),
                self.ask_wake_candidate(&c_id, &c_node, &c_hints, &forced_payload, &tokio::sync::Semaphore::new(1)),
            )
            .await
            {
                Ok(Ok(r)) if r["ok"] == true => json!({ "ok": true, "local": false, "via": [c_name] }),
                Ok(Ok(r)) if r["e"] == "stranger" => json!({ "error": "wake-relay-stranger-tip" }),
                Ok(Ok(r)) if r["lan"] == false => json!({ "error": "wake-relay-no-lan-tip" }),
                _ => json!({ "error": "wake-relay-offline-tip" }),
            };
        }

        // Automatic mode: first check if this device itself is on the target's physical LAN.
        let own_lans = override_lans.unwrap_or_else(|| self.own_lans());
        let target_ips = wake::extract_lan_ips(&target_addrs);
        let seen_locally = self
            .book
            .lock()
            .unwrap()
            .lan_sight(&id, &target_node)
            .map_or(false, |sight| wake::same_subnet(&own_lans, &sight.addrs));
        let local_same_lan = !own_lans.is_empty()
            && (wake::same_subnet(&own_lans, &target_addrs)
                || self.is_near_target(&id, &target_node)
                || seen_locally);
        let local_sent = if local_same_lan || (!own_lans.is_empty() && target_ips.is_empty()) {
            wake::send_on_lans(&macs, &own_lans, &target_ips)
        } else {
            false
        };

        // If we already broadcast on the target's confirmed LAN, only ping already-connected
        // same-LAN helpers briefly (keeps Wi-Fi WOL instant without waiting on offline devices).
        if local_same_lan && local_sent {
            let mut via = Vec::new();
            let mut set = tokio::task::JoinSet::new();
            // This device is one of them.
            let gate = Arc::new(tokio::sync::Semaphore::new(MOST_WAKERS - 1));
            for cand in candidates.into_iter().filter(|c| c.online_now && c.same_lan_hint).take(MOST_WAKERS - 1) {
                let (me, gate) = (self.clone(), gate.clone());
                let payload = base_payload.clone();
                set.spawn(async move {
                    let ok = matches!(
                        timeout(Duration::from_millis(1200), me.ask_wake_candidate(&cand.id, &cand.node, &cand.hints, &payload, &gate)).await,
                        Ok(Ok(r)) if r["ok"] == true
                    );
                    (cand.name, ok)
                });
            }
            while let Some(res) = set.join_next().await {
                if let Ok((name, true)) = res {
                    via.push(name);
                }
            }
            return json!({ "ok": true, "local": true, "via": via });
        }

        // Not on the target's LAN (e.g. cellular data, or a different Wi-Fi).
        // If the network just changed (Wi-Fi toggled off moments ago) and the relay is not up,
        // nudge iroh immediately so dialing helpers succeeds on the first tap.
        if let Some(net) = self.net() {
            if net.notes.is_some() && !Self::has_relay(&net) {
                net.ep.network_change().await;
                self.look_for_relay(Duration::from_millis(700)).await;
            }
        }

        // All are called at once, because nobody knows who is there. Up to five of those who are on the
        // network of the sleeping device send the packet together.
        let gate = Arc::new(tokio::sync::Semaphore::new(MOST_WAKERS - local_sent as usize));
        let mut set = tokio::task::JoinSet::new();
        for cand in candidates.into_iter().take(16) {
            let (me, gate) = (self.clone(), gate.clone());
            let payload = base_payload.clone();
            set.spawn(async move {
                let res = timeout(
                    Duration::from_secs(8),
                    me.ask_wake_candidate(&cand.id, &cand.node, &cand.hints, &payload, &gate),
                )
                .await;
                (cand, res)
            });
        }

        let mut via_same_lan = Vec::new();
        let mut via_other = Vec::new();
        let mut relays = Vec::new();
        let mut end = None;
        loop {
            let next = match end {
                Some(end) => tokio::time::timeout_at(end, set.join_next()).await,
                None => Ok(set.join_next().await),
            };
            let joined = match next {
                Ok(Some(joined)) => joined,
                Ok(None) => break,
                Err(_) => {
                    // The packet is out. The slower ones still send theirs, but the user does not wait.
                    set.detach_all();
                    break;
                }
            };
            let Ok((cand, res)) = joined else { continue };
            match res {
                Ok(Ok(r)) => {
                    let ok = r["ok"] == true;
                    let same_lan = r["same_lan"] == true;
                    let lan = r["lan"] == true;
                    let stranger = r["e"] == "stranger";
                    if ok {
                        end.get_or_insert(Instant::now() + Duration::from_millis(2500));
                        if same_lan {
                            via_same_lan.push(cand.name.clone());
                        } else {
                            via_other.push(cand.name.clone());
                        }
                    }
                    relays.push((
                        if lan && !stranger { 0u8 } else if !stranger { 1 } else { 2 },
                        cand.name.to_lowercase(),
                        json!({
                            "id": cand.id,
                            "node": cand.node,
                            "name": cand.name,
                            "online": true,
                            "lan": lan,
                            "same_lan": same_lan,
                            "stranger": stranger,
                        }),
                    ));
                }
                _ => {
                    relays.push((
                        3u8,
                        cand.name.to_lowercase(),
                        json!({
                            "id": cand.id,
                            "node": cand.node,
                            "name": cand.name,
                            "online": false,
                            "lan": false,
                            "same_lan": cand.same_lan_hint,
                            "stranger": false,
                        }),
                    ));
                }
            }
        }

        via_same_lan.extend(via_other);
        if local_sent || !via_same_lan.is_empty() {
            return json!({ "ok": true, "local": local_sent, "via": via_same_lan });
        }

        relays.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));
        let relays: Vec<Value> = relays.into_iter().map(|(_, _, v)| v).collect();
        if !relays.is_empty() {
            return json!({ "ok": false, "need_relay": true, "relays": relays });
        }
        json!({ "ok": false, "error": "wake-no-lan-helper-tip" })
    }

    /// Whether this device may take the ID.
    async fn claim(self: &Arc<Self>, id: &str) -> Value {
        let id = canonical(id);
        if id == canonical(&self.settings().id) {
            return json!({ "ok": true });
        }
        self.looked.lock().unwrap().remove(&id);
        let found = self.near(&id).or(self.look_up(&id).await);
        let Some((node, at)) = found.filter(|f| f.0.to_string() != self.node()) else { return json!({ "ok": true }) };
        let there = match self.reach(node, &at).await {
            Ok(c) => matches!(self.ask(&c, "hi", json!({ "to": id })).await, Ok((_, _, r)) if r["ok"] == true),
            Err(_) => false,
        };
        json!({ "ok": true, "taken": if there { "online" } else { "away" } })
    }

    /// The app had a session. From now on the two devices are known to each other.
    async fn paired(self: &Arc<Self>, v: &Value) -> Value {
        let card = Card {
            id: v["id"].as_str().unwrap_or_default().into(),
            name: v["name"].as_str().unwrap_or_default().into(),
            os: v["os"].as_str().unwrap_or_default().into(),
            ..Default::default()
        };
        let node: Option<EndpointId> = match v["node"].as_str() {
            Some(n) => n.parse().ok(),
            None => self.dialed.lock().unwrap().get(&canonical(&card.id)).copied(),
        };
        let Some(node) = node else { return json!({ "ok": false }) };
        // Whoever was called by the ID is behind it. A caller only says so.
        let sure = v["node"].is_null() || self.is_sure(node, &card.id).await;
        let new = {
            let mut b = self.book.lock().unwrap();
            let new = b.pair(card, &node.to_string(), sure);
            // Only the side that was controlled knows the caller by its key (`paired_with` of the app).
            if v["node"].is_string() {
                b.was_controlled_by(&node.to_string());
            }
            new
        };
        if let Some(c) = self.live(node) {
            trust(&c);
        }
        self.touch.lock().unwrap().values_mut().for_each(|t| t.next = None);
        self.news();
        json!({ "ok": true, "new": new })
    }

    fn list(self: &Arc<Self>, id: &str) -> Value {
        if canonical(id) == canonical(&self.settings().id) {
            return json!({ "error": "add-device-self" });
        }
        let hint = self.near.lock().unwrap().get(&canonical(id)).map(|n| n.1.clone()).unwrap_or_default();
        let ok = {
            let mut b = self.book.lock().unwrap();
            let ok = b.list(id, hint);
            let near = self.near(&canonical(id)).or_else(|| self.looked.lock().unwrap().get(&canonical(id))?.0.clone());
            if let Some((node, _)) = near {
                b.found(id, &node.to_string());
            }
            ok
        };
        if let Some(t) = self.touch.lock().unwrap().get_mut(&canonical(id)) {
            t.next = None;
        }
        self.news();
        json!({ "ok": ok })
    }

    /// Actively pings one target once, evicting zombie sockets and re-dialing if needed.
    /// Returns `(ok, elapsed_ms, is_direct)`.
    async fn ping_once(self: &Arc<Self>, id: &str, node: &str, dial_limit: Duration) -> (bool, Option<u32>, bool) {
        let id_clean = id.trim();
        let canon = canonical(id_clean);
        let node_clean = node.trim();
        let my_canon = canonical(&self.settings().id);
        if (!canon.is_empty() && canon == my_canon) || (!node_clean.is_empty() && node_clean == self.node()) {
            return (true, Some(0), true);
        }
        // Prevent the background `op: "online"` poller from launching a duplicate dial mid-ping.
        if !id_clean.is_empty() {
            let mut asked = self.asked_for.lock().unwrap();
            if asked.len() > 500 {
                asked.clear();
            }
            asked.insert(id_clean.to_owned(), Instant::now());
        }
        let explicit_node: Option<EndpointId> = node_clean.parse().ok();
        let book_node: Option<EndpointId> = if canon.is_empty() {
            None
        } else {
            self.book.lock().unwrap().device(&canon).and_then(|d| d.node.parse().ok())
        };
        let expected = explicit_node.or(book_node);
        let payload = if id_clean.is_empty() {
            json!({})
        } else {
            json!({ "to": id_clean })
        };

        let existing = expected
            .and_then(|n| self.live(n))
            .or_else(|| (!canon.is_empty()).then(|| self.live_device(&canon)).flatten());
        if let Some(c) = existing {
            let started = Instant::now();
            match timeout(Duration::from_millis(2500), self.ask(&c, "hi", payload.clone())).await {
                Ok(Ok((_, _, reply))) if reply["ok"] == true => {
                    let ms = started.elapsed().as_millis() as u32;
                    let (direct, _) = wire::way(&c);
                    if !canon.is_empty() {
                        self.dialed.lock().unwrap().insert(canon.clone(), c.remote_id());
                    }
                    return (true, Some(ms), direct);
                }
                Ok(Ok((_, _, reply))) if reply["e"] == "moved" => {
                    if !canon.is_empty() {
                        self.looked.lock().unwrap().remove(&canon);
                    }
                }
                _ => {
                    // Zombie or broken connection: evict so the next dial starts fresh,
                    // without tearing down an active remote session or LAN tunnel.
                    if self.loads.lock().unwrap().contains_key(&c.stable_id()) {
                        self.slot(c.remote_id())
                            .conns
                            .lock()
                            .unwrap()
                            .retain(|o| o.stable_id() != c.stable_id());
                    } else {
                        c.close(2u32.into(), b"no answer");
                    }
                    self.changed();
                }
            }
        }

        if !canon.is_empty() {
            let mut looked = self.looked.lock().unwrap();
            if looked.get(&canon).map_or(false, |(f, _)| f.is_none()) {
                looked.remove(&canon);
            }
        }
        let deadline = Instant::now() + dial_limit;
        let hints = expected.map(|n| self.peer_hints(&n)).unwrap_or_default();
        let conn = if !id_clean.is_empty() {
            match timeout(dial_limit, self.link(id_clean, &hints)).await {
                Ok(Ok(c)) => Some(c),
                _ => {
                    // Only fall back to explicit_node when it differs from what book already tried,
                    // and never exceed the shared single-attempt deadline.
                    let remaining = deadline.saturating_duration_since(Instant::now());
                    match explicit_node.filter(|n| Some(*n) != book_node && !remaining.is_zero()) {
                        Some(n) => timeout(remaining, self.reach(n, &hints)).await.ok().and_then(Result::ok),
                        None => None,
                    }
                }
            }
        } else if let Some(n) = expected {
            timeout(dial_limit, self.reach(n, &hints)).await.ok().and_then(Result::ok)
        } else {
            None
        };
        let Some(c) = conn else {
            return (false, None, false);
        };
        let started = Instant::now();
        match timeout(Duration::from_millis(2500), self.ask(&c, "hi", payload)).await {
            Ok(Ok((_, _, reply))) if reply["ok"] == true => {
                let ms = started.elapsed().as_millis() as u32;
                let (direct, _) = wire::way(&c);
                if !canon.is_empty() {
                    self.dialed.lock().unwrap().insert(canon, c.remote_id());
                }
                self.changed();
                (true, Some(ms), direct)
            }
            _ => {
                if !self.loads.lock().unwrap().contains_key(&c.stable_id()) {
                    c.close(2u32.into(), b"no answer");
                }
                self.changed();
                (false, None, false)
            }
        }
    }

    async fn ping(self: &Arc<Self>, v: &Value) -> Value {
        let id = v["id"].as_str().unwrap_or_default().trim().to_owned();
        let node = v["node"].as_str().unwrap_or_default().trim().to_owned();
        if id.is_empty() && node.is_empty() {
            return json!({ "error": "Failed" });
        }
        let count = v["count"].as_u64().unwrap_or(5).clamp(1, 10) as usize;
        let interval_ms = v["interval_ms"].as_u64().unwrap_or(200).clamp(0, 1000);
        let dial_limit = Duration::from_millis(v["timeout_ms"].as_u64().unwrap_or(3500).clamp(600, 9000));

        let mut attempts = Vec::with_capacity(count);
        let mut rtts = Vec::new();
        let mut direct = false;
        for i in 0..count {
            let (ok, ms, is_direct) = self.ping_once(&id, &node, dial_limit).await;
            if ok {
                if let Some(m) = ms {
                    rtts.push(m);
                }
                direct = is_direct;
            }
            attempts.push(json!({ "ok": ok, "ms": ms, "direct": is_direct }));
            if i + 1 < count && interval_ms > 0 {
                sleep(Duration::from_millis(interval_ms)).await;
            }
        }
        let received = rtts.len();
        let avg_ms = if received > 0 {
            Some((rtts.iter().map(|&m| m as u64).sum::<u64>() as f64 / received as f64).round() as u32)
        } else {
            None
        };
        let min_ms = rtts.iter().copied().min();
        let max_ms = rtts.iter().copied().max();
        json!({
            "ok": true,
            "online": received > 0,
            "direct": direct,
            "received": received,
            "total": count,
            "avg_ms": avg_ms,
            "min_ms": min_ms,
            "max_ms": max_ms,
            "attempts": attempts,
        })
    }

    /// Manually verifies online/offline state of multiple devices by sending up to [count] pings
    /// with bounded concurrency, without contending against `tend()` or `op: "online"` dials.
    async fn probe(self: &Arc<Self>, v: &Value) -> Value {
        let count = v["count"].as_u64().unwrap_or(5).clamp(1, 5) as usize;
        let mut targets: Vec<(String, String)> = Vec::new();
        if let Some(arr) = v["targets"].as_array() {
            for item in arr {
                let id = item["id"].as_str().unwrap_or_default().trim().to_owned();
                let node = item["node"].as_str().unwrap_or_default().trim().to_owned();
                if !id.is_empty() || !node.is_empty() {
                    targets.push((id, node));
                }
            }
        }
        if let Some(ids) = v["ids"].as_array() {
            for item in ids {
                if let Some(id) = item.as_str().map(str::trim).filter(|s| !s.is_empty()) {
                    if !targets.iter().any(|(eid, _)| canonical(eid) == canonical(id)) {
                        targets.push((id.to_owned(), String::new()));
                    }
                }
            }
        }
        self.looked.lock().unwrap().retain(|_, (f, _)| f.is_some());
        // Defer background `tend()` dials for probed targets so they don't hold `slot.dial` locks.
        {
            let mut touch = self.touch.lock().unwrap();
            let defer_until = Instant::now() + Duration::from_secs(12);
            for (id, _) in &targets {
                let c = canonical(id);
                if !c.is_empty() {
                    let t = touch.entry(c).or_default();
                    if t.next.map_or(true, |n| n < defer_until) {
                        t.next = Some(defer_until);
                    }
                }
            }
        }
        let sem = Arc::new(tokio::sync::Semaphore::new(8));
        let mut set = tokio::task::JoinSet::new();
        for (id, node) in targets.into_iter().take(32) {
            let me = self.clone();
            let sem = sem.clone();
            set.spawn(async move {
                let Ok(_permit) = sem.acquire_owned().await else {
                    return (id, node, false);
                };
                let mut ok_count = 0usize;
                for i in 0..count {
                    let dial_limit = Duration::from_millis(if i == 0 { 1600 } else { 900 });
                    let (ok, _, _) = me.ping_once(&id, &node, dial_limit).await;
                    if ok {
                        ok_count += 1;
                    }
                    if i + 1 < count {
                        sleep(Duration::from_millis(80)).await;
                    }
                }
                let is_on = ok_count > 0;
                let canon = canonical(&id);
                if !canon.is_empty() {
                    let mut touch = me.touch.lock().unwrap();
                    let t = touch.entry(canon).or_default();
                    if is_on {
                        t.fails = 0;
                        t.next = Some(Instant::now() + Duration::from_secs(2));
                    } else {
                        t.fails = t.fails.max(1);
                        t.next = Some(Instant::now() + Duration::from_secs(15));
                    }
                }
                (id, node, is_on)
            });
        }
        let mut online = Vec::new();
        let mut offline = Vec::new();
        while let Some(res) = set.join_next().await {
            if let Ok((id, node, is_on)) = res {
                let key = if !id.is_empty() { id } else { node };
                if is_on {
                    online.push(key);
                } else {
                    offline.push(key);
                }
            }
        }
        self.changed();
        json!({ "ok": true, "online": online, "offline": offline })
    }

    /// What the app asks for.
    pub async fn call(self: &Arc<Self>, v: Value) -> Value {
        let text = |k: &str| v[k].as_str().unwrap_or_default().to_owned();
        let list = |k: &str| serde_json::from_value::<Vec<String>>(v[k].clone()).unwrap_or_default();
        match v["op"].as_str().unwrap_or_default() {
            "status" => self.status(),
            "entry" => json!({ "ok": true, "port": self.entry.0, "k": self.entry.1 }),
            "online" => self.online(list("ids")),
            "ping" => self.ping(&v).await,
            "probe" => self.probe(&v).await,
            "hurry" => {
                self.hurry();
                json!({ "ok": true })
            }
            "network" => {
                self.on_network_changed().await;
                json!({ "ok": true })
            }
            "heartbeat" => self.heartbeat().await,
            "power" => self.power(&v).await,
            "specs" => self.specs(&v).await,
            // Found on the home network. That says where the device is, and nothing else happens.
            "meet" => {
                let (id, addrs, macs) = (canonical(&text("id")), list("addrs"), list("macs"));
                let Ok(node) = text("node").parse::<EndpointId>() else { return json!({ "ok": false }) };
                let card = Card { id: text("id"), name: text("name"), os: text("os"), macs: macs.clone(), ..Default::default() }.cleaned();
                if !id.is_empty() && node.to_string() != self.node() {
                    let mut near = self.near.lock().unwrap();
                    let new = near.get(&id).map_or(true, |n| n.0 .0 != node || n.0 .1 != addrs);
                    if near.len() < 500 || near.contains_key(&id) {
                        near.insert(id.clone(), ((node, addrs.clone()), card, Instant::now()));
                    }
                    drop(near);
                    if self.book.lock().unwrap().remember_lan(&node.to_string(), &text("id"), addrs, macs) {
                        self.news();
                    }
                    if new && self.live(node).is_none() {
                        if let Some(t) = self.touch.lock().unwrap().get_mut(&id) {
                            t.next = None;
                        }
                        self.stir.notify_one();
                    }
                }
                json!({ "ok": true })
            }
            "node" => json!({ "ok": true, "node": self.node() }),
            "way" => {
                let way = self.live_device(&text("id")).map_or((false, 0), |c| wire::way(&c));
                json!({ "ok": true, "direct": way.0, "ms": way.1 })
            }
            "paired" => self.paired(&v).await,
            "add" => self.list(&text("id")),
            "remove" | "forget" => {
                let gone = {
                    let mut b = self.book.lock().unwrap();
                    if v["op"] == "remove" { b.remove(&text("id")) } else { b.forget(&text("id")) }
                };
                self.news();
                json!({ "ok": gone })
            }
            "rename" => {
                let ok = self.book.lock().unwrap().rename(&text("id"), &text("name"));
                self.news();
                json!({ "ok": ok })
            }
            "send" => {
                let said = self.book.lock().unwrap().say(&text("to"), &text("text"));
                self.hurry_to(&text("to"));
                self.news();
                match said {
                    Ok(()) => json!({ "ok": true }),
                    Err(e) => json!({ "error": e }),
                }
            }
            "messages" => {
                let b = self.book.lock().unwrap();
                let all = b.messages(v["after"].as_u64().unwrap_or(0));
                let all: Vec<Value> = all[all.len().saturating_sub(400)..]
                    .iter()
                    .map(|(n, with, m)| json!({ "id": n, "with": with, "mine": m.mine, "at": m.at, "text": m.body, "file": m.file, "edited": m.edited }))
                    .collect();
                let (waiting, refused) = b.undelivered();
                let sending: HashMap<String, u8> = waiting
                    .iter()
                    .filter_map(|n| Some((n.to_string(), self.files.percent(&b.message(*n)?.key())?)))
                    .collect();
                json!({
                    "ok": true, "data": all, "waiting": waiting, "refused": refused, "sending": sending,
                    "read": b.own_in(READ), "old": b.own_in(TOO_OLD), "lost": b.own_in(LOST),
                    "changes": b.changes,
                })
            }
            "read" => {
                let news = self.book.lock().unwrap().read_here(&text("id"), v["upto"].as_u64().unwrap_or(0));
                if news {
                    self.hurry_to(&text("id"));
                    self.news();
                }
                json!({ "ok": true })
            }
            "change" => {
                let here = v["here"].as_bool().unwrap_or(false);
                let done = self.book.lock().unwrap().change(v["n"].as_u64().unwrap_or(0), v["text"].as_str(), here);
                match done {
                    Ok(id) => {
                        if !id.is_empty() {
                            self.hurry_to(&id);
                        }
                        self.news();
                        json!({ "ok": true })
                    }
                    Err(e) => json!({ "error": e }),
                }
            }
            "clear" => {
                let ok = self.book.lock().unwrap().clear(&text("id"));
                self.news();
                json!({ "ok": ok })
            }
            "wake" => self.wake(&v).await,
            "claim" => self.claim(&text("id")).await,
            "signal" => self.signal(&v).await,
            "signals" => self.signals(&v).await,
            "call-open" => self.open_tunnel(&v).await,
            "call-close" => self.close_tunnel(&v),
            "room" => self.room_op(v).await,
            "room-settings" => self.room_settings(),
            _ => json!({ "error": "Failed" }),
        }
    }
}
