//! Voice, video and shared screens. The app makes the sound and the picture (WebRTC); this carries them
//! over the connection that the two devices have anyway. So a call needs no server, no other device
//! learns an address, and everything is encrypted from device to device twice.
//!
//! - A *signal* is a short note of the app to the app on another device, right now or not at all.
//! - A *tunnel* is a UDP port on this device that leads to the same tunnel on the other one. For WebRTC it
//!   looks like the other device.
use crate::{
    engine::{no, Engine},
    wire,
};
use iroh::{endpoint::Connection, EndpointId};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet, VecDeque},
    net::{IpAddr, SocketAddr},
    sync::{
        atomic::{AtomicU16, Ordering::SeqCst},
        Arc, Mutex,
    },
    time::Duration,
};
use tokio::{net::UdpSocket, sync::Notify, task::JoinHandle, time::Instant};

/// What WebRTC says about a call with four tracks takes about 8 KB.
const MAX_SIGNAL: usize = 48 << 10;
const KEPT_SIGNALS: usize = 600;
const KEPT_OF_ONE: usize = 120;
/// A ringing phone from half a minute ago does not ring any more.
const FRESH: Duration = Duration::from_secs(20);
const LONGEST_WAIT: u64 = 15_000;
/// WebRTC says all the time that it is there. When that stops, the call is over or the app is gone.
const SILENT: Duration = Duration::from_secs(60);
const MAX_TUNNELS: usize = 64;
/// In front of every packet: a mark, the call, which part of the packet it is, and its number.
const HEAD: usize = 1 + 8 + 1 + 2;
const MARK: u8 = 0xbc;
const WHOLE: u8 = 0;
const FIRST: u8 = 1;
const SECOND: u8 = 2;
const MAX_PACKET: usize = 2048;
/// How much may wait for the network.
pub(crate) const QUEUE: usize = 192 << 10;
/// Pictures stop earlier, and what is too much of them is lost, which tells WebRTC to send less. The rest is
/// for STUN: when that is late, WebRTC takes the way for broken in the middle of a call.
const FOR_PICTURES: usize = 96 << 10;
/// Sound comes in small packets. It goes on when there is no place for pictures any more, and leaves only
/// this much for STUN.
const SOUND: usize = 900;
const FOR_STUN: usize = 24 << 10;
/// Sockets of the app that asked something in this time are alive.
const RECENT: Duration = Duration::from_secs(8);

struct Signal {
    n: u64,
    at: Instant,
    from: String,
    v: Value,
}

#[derive(Default)]
struct Inbox {
    last: u64,
    all: VecDeque<Signal>,
}

#[derive(Default)]
pub struct Calls {
    inbox: Mutex<Inbox>,
    came: Notify,
    tunnels: Mutex<HashMap<(String, u64), Arc<Tunnel>>>,
}

struct Tunnel {
    sock: UdpSocket,
    ways: Mutex<Ways>,
    halves: Mutex<Halves>,
    number: AtomicU16,
    task: Mutex<Option<JoinHandle<()>>>,
}

impl Drop for Tunnel {
    fn drop(&mut self) {
        if let Some(t) = self.task.lock().unwrap().take() {
            t.abort();
        }
    }
}

/// WebRTC opens a socket on every network of the device and tries all of them. Whatever comes from the
/// other device goes to the one that is in use, and an answer goes to the one that asked.
#[derive(Default)]
struct Ways {
    asked: VecDeque<([u8; 12], SocketAddr, Instant)>,
    used: Option<SocketAddr>,
}

/// STUN is how WebRTC finds out which ways work: (the kind of the message, its number).
fn stun(p: &[u8]) -> Option<(u16, [u8; 12])> {
    let is = p.len() >= 20 && p[0] < 4 && p[4..8] == [0x21, 0x12, 0xa4, 0x42];
    is.then(|| (u16::from_be_bytes([p[0], p[1]]), p[8..20].try_into().unwrap()))
}

fn is_answer(kind: u16) -> bool {
    kind & 0x0100 != 0
}

impl Ways {
    fn from_app(&mut self, p: &[u8], at: SocketAddr) {
        match stun(p) {
            Some((kind, number)) => {
                if !is_answer(kind) {
                    self.asked.push_back((number, at, Instant::now()));
                    if self.asked.len() > 128 {
                        self.asked.pop_front();
                    }
                }
                self.used.get_or_insert(at);
            }
            // Sound and picture only take the way that WebRTC chose.
            None => self.used = Some(at),
        }
    }

    fn to_app(&mut self, p: &[u8]) -> Vec<SocketAddr> {
        let mut to: Vec<_> = self.used.into_iter().collect();
        match stun(p) {
            Some((kind, number)) if is_answer(kind) => {
                if let Some((_, at, _)) = self.asked.iter().rev().find(|a| a.0 == number) {
                    return vec![*at];
                }
            }
            // After a break WebRTC begins anew on other sockets, and the one in use before says nothing any
            // more. So a question goes to every one that may answer. The others leave it alone.
            Some(_) => {
                for (_, at, _) in self.asked.iter().rev().filter(|a| a.2.elapsed() < RECENT) {
                    if !to.contains(at) && to.len() < 12 {
                        to.push(*at);
                    }
                }
            }
            None => {}
        }
        to
    }
}

/// A packet that is too long for the network goes in two parts.
#[derive(Default)]
struct Halves(VecDeque<(u16, u8, Vec<u8>)>);

impl Halves {
    fn take(&mut self, part: u8, n: u16, b: &[u8]) -> Option<Vec<u8>> {
        if part == WHOLE {
            return Some(b.to_vec());
        }
        if !matches!(part, FIRST | SECOND) {
            return None;
        }
        if let Some(i) = self.0.iter().position(|h| h.0 == n && h.1 != part) {
            let (_, _, other) = self.0.remove(i)?;
            return Some(if part == SECOND { [other.as_slice(), b].concat() } else { [b, other.as_slice()].concat() });
        }
        self.0.push_back((n, part, b.to_vec()));
        if self.0.len() > 64 {
            self.0.pop_front();
        }
        None
    }
}

fn packet(call: u64, part: u8, n: u16, b: &[u8]) -> Vec<u8> {
    let mut p = Vec::with_capacity(HEAD + b.len());
    p.push(MARK);
    p.extend(call.to_be_bytes());
    p.push(part);
    p.extend(n.to_be_bytes());
    p.extend(b);
    p
}

fn send(c: &Connection, call: u64, n: u16, b: &[u8]) {
    let Some(most) = c.max_datagram_size() else { return };
    if stun(b).is_none() {
        let kept = if b.len() <= SOUND { FOR_STUN } else { QUEUE - FOR_PICTURES };
        if c.datagram_send_buffer_space() < kept + b.len() {
            return;
        }
    }
    if b.len() + HEAD <= most {
        c.send_datagram(packet(call, WHOLE, n, b).into()).ok();
        return;
    }
    let (one, two) = b.split_at(b.len() / 2);
    if two.len() + HEAD <= most {
        c.send_datagram(packet(call, FIRST, n, one).into()).ok();
        c.send_datagram(packet(call, SECOND, n, two).into()).ok();
    }
}

fn call_number(v: &Value) -> Option<u64> {
    let text = v["call"].as_str()?;
    (text.len() == 16).then(|| u64::from_str_radix(text, 16).ok())?
}

impl Engine {
    /// The other end of a signal or a tunnel: a member of a room by its key, or a device by its ID.
    async fn partner(self: &Arc<Self>, v: &Value) -> Result<Connection, String> {
        if let Some(node) = v["node"].as_str().filter(|n| !n.is_empty()) {
            let node: EndpointId = node.parse().map_err(|_| "offline")?;
            let text = node.to_string();
            if !self.is_member(&text) && !self.book.lock().unwrap().is_friend(&text) {
                return Err("offline".into());
            }
            if let Some(c) = self.live(node) {
                return Ok(c);
            }
            // A device of the list may have moved, or answer only over its relay: a phone with a VPN of
            // another app does. Its ID leads to where it is now, the same way as for a message.
            let id = self.book.lock().unwrap().by_node(&text).filter(|d| d.is_friend()).map(|d| d.card.id.clone());
            return match id.filter(|id| !id.is_empty() && !self.is_member(&text)) {
                Some(id) => self.link(&id, &self.peer_hints(&node)).await.and_then(|c| if c.remote_id() == node { Ok(c) } else { Err("offline".into()) }),
                None => self.member_link(&self.place_of(&text)).await,
            };
        }
        self.link(v["to"].as_str().unwrap_or_default(), &[]).await
    }

    pub(crate) async fn signal(self: &Arc<Self>, v: &Value) -> Value {
        if v["v"].to_string().len() > MAX_SIGNAL {
            return json!({ "error": "Failed" });
        }
        let c = match self.partner(v).await {
            Ok(c) => c,
            Err(e) => return json!({ "error": e }),
        };
        match self.ask(&c, "signal", v["v"].clone()).await {
            Ok((mut s, _, reply)) => {
                s.finish().ok();
                match reply["e"].as_str() {
                    None => json!({ "ok": true, "node": c.remote_id().to_string() }),
                    Some("not here") => json!({ "error": "call-too-old" }),
                    Some(e) => json!({ "error": e }),
                }
            }
            Err(_) => json!({ "error": "offline" }),
        }
    }

    pub(crate) fn signal_came(&self, from: String, v: Value) -> Value {
        if v.to_string().len() > MAX_SIGNAL {
            return no("too long");
        }
        let mut i = self.calls.inbox.lock().unwrap();
        i.last += 1;
        let n = i.last;
        // One device does not push out what the others said.
        if i.all.iter().filter(|s| s.from == from).count() >= KEPT_OF_ONE {
            if let Some(old) = i.all.iter().position(|s| s.from == from) {
                i.all.remove(old);
            }
        }
        i.all.push_back(Signal { n, at: Instant::now(), from, v });
        if i.all.len() > KEPT_SIGNALS {
            i.all.pop_front();
        }
        drop(i);
        self.calls.came.notify_waiters();
        json!({ "ok": true })
    }

    /// Waits until there is a signal after number `after`, or for as long as the app wants.
    pub(crate) async fn signals(&self, v: &Value) -> Value {
        let after = v["after"].as_u64().unwrap_or(0);
        let end = Instant::now() + Duration::from_millis(v["wait"].as_u64().unwrap_or(0).min(LONGEST_WAIT));
        loop {
            let came = self.calls.came.notified();
            tokio::pin!(came);
            came.as_mut().enable();
            {
                let mut i = self.calls.inbox.lock().unwrap();
                // The engine started again meanwhile and counts from the beginning.
                let after = if after > i.last { 0 } else { after };
                i.all.retain(|s| s.n > after && s.at.elapsed() < FRESH);
                let names = |node: &str| self.book.lock().unwrap().by_node(node).map(|d| d.card.id.clone());
                let all: Vec<Value> = i.all.iter().map(|s| json!({ "n": s.n, "node": s.from, "id": names(&s.from), "v": s.v })).collect();
                if !all.is_empty() || Instant::now() >= end {
                    return json!({ "ok": true, "last": i.last, "data": all });
                }
            }
            tokio::select! {
                _ = came => {}
                _ = tokio::time::sleep_until(end) => {}
            }
        }
    }

    /// Opens the tunnel of a call, or says again where it is.
    pub(crate) async fn open_tunnel(self: &Arc<Self>, v: &Value) -> Value {
        let Some(call) = call_number(v) else { return json!({ "error": "Failed" }) };
        let c = match self.partner(v).await {
            Ok(c) => c,
            Err(e) => return json!({ "error": e }),
        };
        let node = c.remote_id();
        let key = (node.to_string(), call);
        let there = self.calls.tunnels.lock().unwrap().get(&key).and_then(|t| t.sock.local_addr().ok());
        let port = match there {
            Some(at) => at.port(),
            None => {
                if self.calls.tunnels.lock().unwrap().len() >= MAX_TUNNELS {
                    return json!({ "error": "Failed" });
                }
                let Ok(sock) = UdpSocket::bind("0.0.0.0:0").await else { return json!({ "error": "Failed" }) };
                let port = sock.local_addr().map_or(0, |a| a.port());
                let t = Arc::new(Tunnel { sock, ways: Default::default(), halves: Default::default(), number: AtomicU16::new(0), task: Default::default() });
                let task = tokio::spawn(self.clone().run_tunnel(node, key.clone(), Arc::downgrade(&t)));
                *t.task.lock().unwrap() = Some(task);
                self.calls.tunnels.lock().unwrap().insert(key, t);
                port
            }
        };
        tokio::spawn(self.clone().punch(c.clone()));
        json!({ "ok": true, "port": port, "node": node.to_string(), "direct": wire::way(&c).0 })
    }

    pub(crate) fn close_tunnel(&self, v: &Value) -> Value {
        let node = v["node"].as_str().unwrap_or_default();
        if let Some(call) = call_number(v) {
            self.calls.tunnels.lock().unwrap().retain(|k, _| k.1 != call || !node.is_empty() && k.0 != node);
        }
        json!({ "ok": true })
    }

    /// What the app sends goes to the other device.
    async fn run_tunnel(self: Arc<Self>, node: EndpointId, key: (String, u64), t: std::sync::Weak<Tunnel>) {
        let (mut mine, mut last) = (HashSet::<IpAddr>::new(), Instant::now());
        let mut way: Option<(Connection, crate::engine::Load, Instant)> = None;
        let mut b = vec![0; MAX_PACKET];
        while let Some(t) = t.upgrade() {
            let got = tokio::time::timeout(Duration::from_secs(5), t.sock.recv_from(&mut b)).await;
            if last.elapsed() > SILENT {
                self.calls.tunnels.lock().unwrap().retain(|k, o| *k != key || !Arc::ptr_eq(o, &t));
                break;
            }
            // Windows reports here that a socket of the app is gone. The others go on.
            let Ok(Ok((n, at))) = got else { continue };
            // The port is open to the whole network, but only this device itself may use it.
            if !at.ip().is_loopback() && !mine.contains(&at.ip()) {
                if std::net::UdpSocket::bind((at.ip(), 0)).is_err() {
                    continue;
                }
                mine.insert(at.ip());
            }
            last = Instant::now();
            t.ways.lock().unwrap().from_app(&b[..n], at);
            // A newer or a direct connection may be there by now.
            if way.as_ref().map_or(true, |w| w.0.close_reason().is_some() || w.2.elapsed() > Duration::from_secs(1)) {
                way = match self.live(node) {
                    Some(c) => {
                        let load = self.load(&c);
                        Some((c, load, Instant::now()))
                    }
                    None => {
                        let me = self.clone();
                        tokio::spawn(async move { me.partner(&json!({ "node": node.to_string() })).await.ok() });
                        tokio::time::sleep(Duration::from_millis(200)).await;
                        None
                    }
                };
            }
            if let Some((c, ..)) = &way {
                send(c, key.1, t.number.fetch_add(1, SeqCst), &b[..n]);
            }
        }
    }

    /// What comes from the other device goes to the app. Runs as long as the connection.
    pub(crate) async fn read_packets(self: Arc<Self>, c: Connection) {
        let node = c.remote_id().to_string();
        while let Ok(p) = c.read_datagram().await {
            if p.len() <= HEAD || p[0] != MARK {
                continue;
            }
            let call = u64::from_be_bytes(p[1..9].try_into().unwrap());
            // Only for a call that the app on this device opened with that very device.
            let Some(t) = self.calls.tunnels.lock().unwrap().get(&(node.clone(), call)).cloned() else { continue };
            let Some(whole) = t.halves.lock().unwrap().take(p[9], u16::from_be_bytes([p[10], p[11]]), &p[HEAD..]) else { continue };
            let to = t.ways.lock().unwrap().to_app(&whole);
            for to in to {
                t.sock.send_to(&whole, to).await.ok();
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stun_of(kind: u16, n: u8) -> Vec<u8> {
        let mut p = kind.to_be_bytes().to_vec();
        p.extend([0, 0, 0x21, 0x12, 0xa4, 0x42]);
        p.extend([n; 12]);
        p
    }

    #[test]
    fn an_answer_goes_to_the_socket_that_asked() {
        let (a, b): (SocketAddr, SocketAddr) = ("10.0.0.1:1".parse().unwrap(), "10.0.0.2:2".parse().unwrap());
        let mut w = Ways::default();
        assert_eq!(w.to_app(&stun_of(1, 9)), vec![]);
        w.from_app(&stun_of(1, 1), a);
        w.from_app(&stun_of(1, 2), b);
        assert_eq!(w.to_app(&stun_of(0x101, 1)), vec![a]);
        assert_eq!(w.to_app(&stun_of(0x101, 2)), vec![b]);
        // Questions of the other side go to every socket that is alive, sound only to the one in use.
        assert_eq!(w.to_app(&stun_of(1, 3)), vec![a, b]);
        w.from_app(&[0x80, 1, 2, 3], b);
        assert_eq!(w.to_app(&stun_of(1, 3)), vec![b, a]);
        assert_eq!(w.to_app(&[0x80, 0]), vec![b]);
    }

    #[test]
    fn two_parts_make_one_packet_in_any_order() {
        let mut h = Halves::default();
        assert_eq!(h.take(WHOLE, 1, b"abc"), Some(b"abc".to_vec()));
        assert_eq!(h.take(FIRST, 2, b"ab"), None);
        assert_eq!(h.take(SECOND, 3, b"y"), None);
        assert_eq!(h.take(SECOND, 2, b"cd"), Some(b"abcd".to_vec()));
        assert_eq!(h.take(FIRST, 3, b"x"), Some(b"xy".to_vec()));
        assert_eq!(h.take(7, 3, b"x"), None);
        for n in 0..500 {
            h.take(FIRST, n, b"lost");
        }
        assert!(h.0.len() <= 64);
    }
}
