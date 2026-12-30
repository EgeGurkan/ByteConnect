//! Cast Streaming, the sending side: encrypted RTP packets, the clock for the receiver, and what got lost
//! once more. After the description in openscreen (`cast/streaming`), see NOTICE.md.
use aes::cipher::{KeyIvInit, StreamCipher};
use hbb_common::{log, ResultType};
use std::{
    collections::BTreeMap,
    net::{SocketAddr, UdpSocket},
    sync::{
        atomic::{AtomicBool, Ordering::SeqCst},
        Arc, Mutex,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

const PACKET: usize = 1400;
const HEAD: usize = 19;
/// The receiver only tells the last 8 bits of a frame number, so more must not be on the way.
const MOST_OPEN: i64 = 110;
/// A lost packet is not sent again while the last copy may still be on its way.
const AGAIN: Duration = Duration::from_millis(20);
const REPORT: Duration = Duration::from_millis(500);

pub struct Sent {
    packets: Vec<(Vec<u8>, Instant)>,
}

/// One stream, sound or picture.
pub struct Stream {
    pub ssrc: u32,
    pub payload: u8,
    /// Ticks per second.
    pub clock: u32,
    pub key: [u8; 16],
    pub mask: [u8; 16],
    nudge_after: Duration,
    state: Mutex<State>,
    wants_key: AtomicBool,
}

struct State {
    theirs: u32,
    next: i64,
    /// Everything up to here has arrived.
    checkpoint: i64,
    sequence: u16,
    open: BTreeMap<i64, Sent>,
    packets: u32,
    octets: u32,
    /// The tick of the last frame and when it was seen.
    last: Option<(u32, Instant)>,
    moved: Instant,
    again: u64,
}

impl Stream {
    pub fn new(ssrc: u32, payload: u8, clock: u32) -> Self {
        let random = |n| hbb_common::sodiumoxide::randombytes::randombytes(n);
        Self {
            ssrc,
            payload,
            clock,
            key: random(16).try_into().unwrap_or_default(),
            mask: random(16).try_into().unwrap_or_default(),
            nudge_after: Duration::from_millis(100),
            state: Mutex::new(State {
                theirs: 0,
                next: 0,
                checkpoint: -1,
                sequence: u16::from_be_bytes(random(2).try_into().unwrap_or_default()),
                open: BTreeMap::new(),
                packets: 0,
                octets: 0,
                last: None,
                moved: Instant::now(),
                again: 0,
            }),
            wants_key: AtomicBool::new(false),
        }
    }

    pub fn with_nudge(mut self, after: Duration) -> Self {
        self.nudge_after = after;
        self
    }

    pub fn starts(&self, their_ssrc: u32) {
        self.state.lock().unwrap().theirs = their_ssrc;
    }

    /// The receiver cannot go on without a whole picture.
    pub fn take_wants_key(&self) -> bool {
        self.wants_key.swap(false, SeqCst)
    }

    /// How many frames have not arrived yet.
    pub fn open(&self) -> i64 {
        let s = self.state.lock().unwrap();
        s.next - 1 - s.checkpoint
    }

    pub fn full(&self, most: i64) -> bool {
        self.open() >= most.min(MOST_OPEN)
    }

    /// Bytes given to the network, and packets that were sent again.
    pub fn sent(&self) -> (u32, u64) {
        let s = self.state.lock().unwrap();
        (s.octets, s.again)
    }

    fn crypt(&self, frame: i64, data: &mut [u8]) {
        let mut nonce = self.mask;
        for (n, f) in nonce[8..12].iter_mut().zip((frame as u32).to_be_bytes()) {
            *n ^= f;
        }
        ctr::Ctr128BE::<aes::Aes128>::new(&self.key.into(), &nonce.into()).apply_keystream(data);
    }

    /// `whole`: it can be read without the one before. `rate` is how fast it may go out, in bytes per second.
    pub fn send(&self, to: &UdpSocket, whole: bool, tick: u32, seen: Instant, mut data: Vec<u8>, rate: usize) -> ResultType<()> {
        let first;
        let packets = {
            let mut s = self.state.lock().unwrap();
            let frame = s.next;
            self.crypt(frame, &mut data);
            first = s.last.is_none();
            s.next += 1;
            s.last = Some((tick, seen));
            let room = PACKET - HEAD;
            let count = ((data.len() + room - 1) / room).max(1);
            let before = if whole { frame } else { frame - 1 };
            let packets: Vec<Vec<u8>> = (0..count)
                .map(|i| {
                    let part = &data[(i * room).min(data.len())..((i + 1) * room).min(data.len())];
                    let mut p = Vec::with_capacity(HEAD + part.len());
                    p.push(0x80);
                    p.push(self.payload | if i + 1 == count { 0x80 } else { 0 });
                    p.extend(s.sequence.to_be_bytes());
                    s.sequence = s.sequence.wrapping_add(1);
                    p.extend(tick.to_be_bytes());
                    p.extend(self.ssrc.to_be_bytes());
                    p.push(0x40 | if whole { 0x80 } else { 0 });
                    p.push(frame as u8);
                    p.extend((i as u16).to_be_bytes());
                    p.extend((count as u16 - 1).to_be_bytes());
                    p.push(before as u8);
                    p.extend(part);
                    p
                })
                .collect();
            s.packets = s.packets.wrapping_add(count as u32);
            s.octets = s.octets.wrapping_add(data.len() as u32);
            let now = Instant::now();
            s.moved = now;
            s.open.insert(frame, Sent { packets: packets.iter().map(|p| (p.clone(), now)).collect() });
            packets
        };
        if first {
            // Without its clock the receiver does not know when to show the first one.
            self.report(to);
        }
        let (start, mut out) = (Instant::now(), 0);
        for (i, p) in packets.iter().enumerate() {
            put(to, p);
            out += p.len();
            if i % 4 == 3 {
                let due = Duration::from_secs_f64(out as f64 / rate as f64);
                if let Some(rest) = due.checked_sub(start.elapsed()).filter(|r| r.as_micros() > 300) {
                    std::thread::sleep(rest);
                }
            }
        }
        Ok(())
    }

    /// Tells the receiver what time it is here.
    pub fn report(&self, to: &UdpSocket) {
        let s = self.state.lock().unwrap();
        let Some((tick, seen)) = s.last else { return };
        let since = (seen.elapsed().as_secs_f64() * self.clock as f64) as u32;
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default();
        let seconds = (now.as_secs() + 2_208_988_800) as u32;
        let part = ((now.subsec_nanos() as u64) << 32) / 1_000_000_000;
        let mut p = vec![0x80, 200, 0, 6];
        for v in [self.ssrc, seconds, part as u32, tick.wrapping_add(since), s.packets, s.octets] {
            p.extend(v.to_be_bytes());
        }
        drop(s);
        put(to, &p);
    }

    /// When the end of the newest frame got lost, the receiver knows nothing about it.
    fn nudge(&self, to: &UdpSocket) {
        let mut s = self.state.lock().unwrap();
        if s.moved.elapsed() < self.nudge_after {
            return;
        }
        let State { open, sequence, moved, .. } = &mut *s;
        if let Some((p, _)) = open.values_mut().next_back().and_then(|f| f.packets.last_mut()) {
            *moved = Instant::now();
            renumber(p, sequence);
            put(to, p);
        }
    }

    /// `low` are the last 8 bits of a number that is not above the newest one.
    fn whole_number(low: u8, newest: i64) -> i64 {
        newest - (newest as u8).wrapping_sub(low) as i64
    }

    /// One packet of the receiver, with several reports in it.
    fn heard(&self, to: &UdpSocket, mut b: &[u8]) {
        let u32_at = |b: &[u8], i: usize| b.get(i..i + 4).map(|v| u32::from_be_bytes([v[0], v[1], v[2], v[3]]));
        while b.len() >= 4 {
            let (sub, kind) = (b[0] & 0x1f, b[1]);
            let size = u16::from_be_bytes([b[2], b[3]]) as usize * 4;
            let Some(body) = b.get(4..4 + size) else { return };
            b = &b[4 + size..];
            if b.is_empty() && body.is_empty() {
                return;
            }
            // Only what is about this stream.
            if kind != 206 || u32_at(body, 4) != Some(self.ssrc) {
                continue;
            }
            match sub {
                1 => self.wants_key.store(true, SeqCst),
                15 if u32_at(body, 8) == Some(u32::from_be_bytes(*b"CAST")) && body.len() >= 16 => self.feedback(to, body),
                _ => {}
            }
        }
    }

    fn feedback(&self, to: &UdpSocket, body: &[u8]) {
        let mut s = self.state.lock().unwrap();
        if s.theirs != 0 && body[..4] != s.theirs.to_be_bytes() {
            return;
        }
        let newest = s.next - 1;
        let checkpoint = Self::whole_number(body[12], newest);
        if checkpoint > s.checkpoint {
            s.checkpoint = checkpoint;
            s.open = s.open.split_off(&(checkpoint + 1));
        }
        let checkpoint = s.checkpoint;
        let lost = body[13] as usize;
        let fields = body[16..].chunks_exact(4).take(lost);
        let State { open, sequence, again, .. } = &mut *s;
        for f in fields {
            let frame = checkpoint + 1 + f[0].wrapping_sub((checkpoint + 1) as u8) as i64;
            let Some(sent) = open.get_mut(&frame) else { continue };
            let from = u16::from_be_bytes([f[1], f[2]]);
            let which: Vec<usize> = if from == 0xffff {
                (0..sent.packets.len()).collect()
            } else {
                std::iter::once(from as usize)
                    .chain((0..8).filter(|bit| f[3] >> bit & 1 == 1).map(|bit| from as usize + 1 + bit))
                    .collect()
            };
            for i in which {
                let Some((p, at)) = sent.packets.get_mut(i) else { continue };
                if at.elapsed() < AGAIN {
                    continue;
                }
                *at = Instant::now();
                *again += 1;
                renumber(p, sequence);
                put(to, p);
            }
        }
        // Frames beyond the checkpoint that arrived already.
        let bits = body.get(16 + lost * 4..).unwrap_or_default();
        if bits.len() >= 8 && bits[..4] == *b"CST2" {
            for (i, byte) in bits[6..].iter().take(bits[5] as usize).enumerate() {
                for bit in (0..8).filter(|b| byte >> b & 1 == 1) {
                    open.remove(&(checkpoint + 2 + i as i64 * 8 + bit as i64));
                }
            }
        }
    }
}

fn renumber(p: &mut [u8], sequence: &mut u16) {
    p[2..4].copy_from_slice(&sequence.to_be_bytes());
    *sequence = sequence.wrapping_add(1);
}

/// A packet that does not go out is like one that got lost.
fn put(to: &UdpSocket, p: &[u8]) {
    for _ in 0..20 {
        match to.send(p) {
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => std::thread::sleep(Duration::from_millis(1)),
            _ => return,
        }
    }
}

/// Opens the way to the receiver.
pub fn socket(to: SocketAddr) -> ResultType<UdpSocket> {
    use socket2::{Domain, Protocol, Socket, Type};
    let s = Socket::new(Domain::for_address(to), Type::DGRAM, Some(Protocol::UDP))?;
    s.set_send_buffer_size(2 << 20).ok();
    let any: SocketAddr = if to.is_ipv4() { ([0, 0, 0, 0], 0).into() } else { ([0u16; 8], 0).into() };
    s.bind(&any.into())?;
    s.connect(&to.into())?;
    let s: UdpSocket = s.into();
    s.set_read_timeout(Some(Duration::from_millis(20)))?;
    Ok(s)
}

/// Listens to the receiver until `stop`.
pub fn listen(socket: Arc<UdpSocket>, streams: Vec<Arc<Stream>>, stop: Arc<AtomicBool>) {
    let mut b = [0u8; 2048];
    let mut told = Instant::now();
    while !stop.load(SeqCst) {
        match socket.recv(&mut b) {
            Ok(n) => streams.iter().for_each(|s| s.heard(&socket, &b[..n])),
            Err(e) if matches!(e.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
            Err(e) => {
                // Windows says so when the receiver has closed its port.
                log::debug!("cast: {e}");
                std::thread::sleep(Duration::from_millis(20));
            }
        }
        streams.iter().for_each(|s| s.nudge(&socket));
        if told.elapsed() >= REPORT {
            told = Instant::now();
            streams.iter().for_each(|s| s.report(&socket));
        }
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use std::collections::HashMap;

    /// Puts the frames together again, like a TV.
    #[derive(Default)]
    pub struct Screen {
        parts: HashMap<i64, HashMap<u16, Vec<u8>>>,
        ends: HashMap<i64, (u16, bool, u32)>,
        pub done: i64,
        pub newest: i64,
    }

    impl Screen {
        pub fn new() -> Self {
            Self { done: -1, newest: -1, ..Default::default() }
        }

        /// The frames that are whole now, in order: whole picture, tick, data.
        pub fn take(&mut self, s: &Stream, p: &[u8]) -> Vec<(bool, u32, Vec<u8>)> {
            assert!(p.len() <= PACKET && p[0] == 0x80 && p[1] & 0x7f == s.payload);
            assert_eq!(p[8..12], s.ssrc.to_be_bytes());
            let id = self.done + 1 + p[13].wrapping_sub((self.done + 1) as u8) as i64;
            let whole = p[12] & 0x80 != 0;
            assert_eq!(p[18], if whole { p[13] } else { p[13].wrapping_sub(1) });
            let (part, last) = (u16::from_be_bytes([p[14], p[15]]), u16::from_be_bytes([p[16], p[17]]));
            assert_eq!(p[1] & 0x80 != 0, part == last);
            if id - self.done > 128 {
                return vec![];
            }
            self.newest = self.newest.max(id);
            self.ends.insert(id, (last, whole, u32::from_be_bytes([p[4], p[5], p[6], p[7]])));
            self.parts.entry(id).or_default().insert(part, p[HEAD..].to_vec());
            let mut out = vec![];
            while let Some((last, whole, tick)) = self.ends.get(&(self.done + 1)).copied() {
                let id = self.done + 1;
                if self.parts[&id].len() <= last as usize {
                    break;
                }
                let parts = self.parts.remove(&id).unwrap();
                self.ends.remove(&id);
                let mut data: Vec<u8> = (0..=last).flat_map(|i| parts[&i].clone()).collect();
                s.crypt(id, &mut data);
                out.push((whole, tick, data));
                self.done = id;
            }
            out
        }

        pub fn feedback(&self, ours: u32, theirs: u32) -> Vec<u8> {
            let mut lost = vec![];
            for id in self.done + 1..=self.newest {
                match self.ends.get(&id) {
                    None => lost.extend([id as u8, 0xff, 0xff, 0]),
                    Some((last, ..)) => {
                        for i in (0..=*last).filter(|i| !self.parts[&id].contains_key(i)) {
                            lost.push(id as u8);
                            lost.extend(i.to_be_bytes());
                            lost.push(0);
                        }
                    }
                }
            }
            lost.truncate(200 * 4);
            // A report of another kind comes first.
            let mut p = vec![0x80, 201, 0, 1];
            p.extend(ours.to_be_bytes());
            p.extend([0x8f, 206]);
            p.extend((4 + (lost.len() / 4) as u16).to_be_bytes());
            p.extend(ours.to_be_bytes());
            p.extend(theirs.to_be_bytes());
            p.extend(b"CAST");
            p.extend([self.done as u8, (lost.len() / 4) as u8, 1, 0x90]);
            p.extend(lost);
            p
        }
    }

    #[test]
    fn a_number_is_whole_again() {
        assert_eq!(Stream::whole_number(0xff, -1), -1);
        assert_eq!(Stream::whole_number(0xff, 3), -1);
        assert_eq!(Stream::whole_number(250, 260), 250);
        assert_eq!(Stream::whole_number(4, 260), 260);
        assert_eq!(Stream::whole_number(255, 260), 255);
    }

    /// Every fifth packet gets lost, and still every frame arrives as it was.
    #[test]
    fn everything_arrives_on_a_bad_network() {
        let tv = UdpSocket::bind("127.0.0.1:0").unwrap();
        tv.set_read_timeout(Some(Duration::from_millis(5))).unwrap();
        let to = Arc::new(socket(tv.local_addr().unwrap()).unwrap());
        let me = to.local_addr().unwrap();
        let stream = Arc::new(Stream::new(60_001, 96, 90_000));
        stream.starts(60_002);
        let stop = Arc::new(AtomicBool::new(false));
        let ear = std::thread::spawn({
            let (to, stream, stop) = (to.clone(), stream.clone(), stop.clone());
            move || listen(to, vec![stream], stop)
        });
        let frame = |i: u32| -> Vec<u8> { (0..i * 997 % 40_000).map(|n| (n * 7 + i) as u8).collect() };
        const ALL: u32 = 600;
        let mouth = std::thread::spawn({
            let (to, stream) = (to.clone(), stream.clone());
            move || {
                for i in 0..ALL {
                    while stream.full(60) {
                        std::thread::sleep(Duration::from_millis(1));
                    }
                    stream.send(&to, i % 100 == 0, i * 3000, Instant::now(), frame(i), 100_000_000).unwrap();
                }
            }
        });
        let (mut screen, mut got, mut n, mut clocks) = (Screen::new(), vec![], 0u32, 0);
        let mut b = [0u8; 2048];
        let (start, mut told) = (Instant::now(), Instant::now());
        while got.len() < ALL as usize {
            assert!(start.elapsed() < Duration::from_secs(60), "only {} arrived", got.len());
            if let Ok(len) = tv.recv(&mut b) {
                if b[1] == 200 {
                    assert_eq!(len, 28);
                    clocks += 1;
                    continue;
                }
                n += 1;
                if n % 5 != 0 {
                    got.extend(screen.take(&stream, &b[..len]));
                }
            }
            if told.elapsed() > Duration::from_millis(10) {
                told = Instant::now();
                tv.send_to(&screen.feedback(60_002, 60_001), me).unwrap();
            }
        }
        mouth.join().unwrap();
        for (i, (whole, tick, data)) in got.iter().enumerate() {
            assert_eq!((*whole, *tick), (i % 100 == 0, i as u32 * 3000));
            assert!(*data == frame(i as u32), "frame {i} is different");
        }
        assert!(clocks > 0 && stream.sent().1 > 0);
        // The TV asks for a whole picture.
        let mut p = vec![0x81, 206, 0, 2];
        p.extend(60_002u32.to_be_bytes());
        p.extend(60_001u32.to_be_bytes());
        tv.send_to(&p, me).unwrap();
        std::thread::sleep(Duration::from_millis(80));
        assert!(stream.take_wants_key() && !stream.take_wants_key());
        // Nonsense is no reason to stop.
        for n in 0..40 {
            tv.send_to(&vec![0x8f; n], me).unwrap();
        }
        tv.send_to(&[0x8f, 206, 0, 4, 0, 0, 234, 98, 0, 0, 234, 97, 67, 65, 83, 84, 9, 255, 0, 0], me).unwrap();
        std::thread::sleep(Duration::from_millis(50));
        stop.store(true, SeqCst);
        ear.join().unwrap();
    }
}
