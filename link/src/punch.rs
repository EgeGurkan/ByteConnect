//! A direct way between two devices that iroh does not find by itself.
//!
//! Many mobile networks give a device another port for every destination. The other side then cannot
//! know where to send to, and its own modem lets nothing in that it did not send to first. The way
//! out: the mobile side opens a few hundred ports towards the other one, which tries a few thousand
//! ports in turn. After one or two seconds two of them match. Two devices that are both in such a
//! network stay on the relay.
//!
//! What is found is handed to iroh as one more address, and the running connection moves there.
use anyhow::Result;
use rand::{seq::SliceRandom, Rng, RngCore};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    future::Future,
    io,
    net::{Ipv4Addr, SocketAddr, SocketAddrV4},
    sync::Arc,
    time::Duration,
};
use tokio::{
    net::UdpSocket,
    sync::mpsc,
    task::JoinSet,
    time::{sleep, sleep_until, timeout, Instant},
};

const PORTS: usize = 200;
/// More could fill the table of a small modem.
const TRIES: usize = 3000;
const PATIENCE: Duration = Duration::from_secs(8);
const MAGIC: [u8; 4] = *b"BCP1";

/// The network, or a made-up one in the tests.
pub trait Net: Send + Sync + 'static {
    type Sock: Sock;
    fn bind(&self) -> impl Future<Output = io::Result<Self::Sock>> + Send;
}

pub trait Sock: Send + Sync + 'static {
    fn send_to(&self, data: &[u8], to: SocketAddrV4) -> impl Future<Output = io::Result<()>> + Send;
    fn recv_from(&self, buf: &mut [u8]) -> impl Future<Output = io::Result<(usize, SocketAddrV4)>> + Send;
}

pub struct Real;

impl Net for Real {
    type Sock = UdpSocket;
    async fn bind(&self) -> io::Result<UdpSocket> {
        UdpSocket::bind("0.0.0.0:0").await
    }
}

impl Sock for UdpSocket {
    async fn send_to(&self, data: &[u8], to: SocketAddrV4) -> io::Result<()> {
        UdpSocket::send_to(self, data, to).await.map(|_| ())
    }
    async fn recv_from(&self, buf: &mut [u8]) -> io::Result<(usize, SocketAddrV4)> {
        match UdpSocket::recv_from(self, buf).await? {
            (n, SocketAddr::V4(a)) => Ok((n, a)),
            _ => Err(io::ErrorKind::Unsupported.into()),
        }
    }
}

/// How a device looks from outside.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Nat {
    /// The port is the same for every destination.
    pub steady: bool,
    pub ip: Ipv4Addr,
    pub ports: Vec<u16>,
}

fn question() -> ([u8; 20], [u8; 12]) {
    let mut id = [0; 12];
    rand::rngs::OsRng.fill_bytes(&mut id);
    let mut q = [0; 20];
    q[1] = 1;
    q[4..8].copy_from_slice(&0x2112_A442u32.to_be_bytes());
    q[8..].copy_from_slice(&id);
    (q, id)
}

/// The address in the answer of a STUN server.
fn seen_as(b: &[u8], id: &[u8; 12]) -> Option<SocketAddrV4> {
    if b.len() < 20 || b[..2] != [1, 1] || b[8..20] != *id {
        return None;
    }
    let mut rest = b.get(20..20 + u16::from_be_bytes([b[2], b[3]]) as usize)?;
    let mut plain = None;
    while rest.len() >= 4 {
        let (kind, len) = (u16::from_be_bytes([rest[0], rest[1]]), u16::from_be_bytes([rest[2], rest[3]]) as usize);
        let v = rest.get(4..4 + len)?;
        if (kind == 0x20 || kind == 1) && len >= 8 && v[1] == 1 {
            let (mut port, mut ip) = (u16::from_be_bytes([v[2], v[3]]), u32::from_be_bytes([v[4], v[5], v[6], v[7]]));
            if kind == 0x20 {
                port ^= 0x2112;
                ip ^= 0x2112_A442;
                return Some(SocketAddrV4::new(ip.into(), port));
            }
            plain = Some(SocketAddrV4::new(ip.into(), port));
        }
        rest = rest.get(4 + len.div_ceil(4) * 4..).unwrap_or_default();
    }
    plain
}

/// Asks a few servers how they see this socket. `None` when no answer comes: then UDP is blocked.
pub async fn look<S: Sock>(sock: &S, servers: &[SocketAddrV4]) -> Option<Nat> {
    let asked: Vec<_> = servers.iter().map(|s| (*s, question())).collect();
    let mut seen: HashMap<Ipv4Addr, SocketAddrV4> = HashMap::new();
    let mut buf = [0; 512];
    let end = Instant::now() + Duration::from_millis(2500);
    let mut again = Instant::now();
    while Instant::now() < end && seen.len() < 3.min(servers.len()) {
        if Instant::now() >= again {
            for (s, (q, _)) in asked.iter().filter(|(s, _)| !seen.contains_key(s.ip())) {
                sock.send_to(q, *s).await.ok();
            }
            again = Instant::now() + Duration::from_millis(400);
        }
        tokio::select! {
            r = sock.recv_from(&mut buf) => match r {
                Ok((n, from)) => {
                    if let Some(a) = asked.iter().find_map(|(_, (_, id))| seen_as(&buf[..n], id)) {
                        seen.insert(*from.ip(), a);
                    }
                }
                Err(_) => sleep(Duration::from_millis(2)).await,
            },
            _ = sleep_until(again.min(end)) => {}
        }
    }
    let ip = *seen.values().next()?.ip();
    let mut ports: Vec<u16> = seen.values().map(|a| a.port()).collect();
    ports.sort();
    ports.dedup();
    Some(Nat { steady: ports.len() == 1, ip, ports })
}

const PROBE: u8 = 1;
const SEEN: u8 = 2;
const DONE: u8 = 3;

fn packet(kind: u8, tag: &[u8; 16]) -> [u8; 21] {
    let mut p = [0; 21];
    p[..4].copy_from_slice(&MAGIC);
    p[4] = kind;
    p[5..].copy_from_slice(tag);
    p
}

fn kind(b: &[u8], tag: &[u8; 16]) -> Option<u8> {
    (b.len() == 21 && b[..4] == MAGIC && b[5..] == *tag).then(|| b[4])
}

/// The ports that the other side probably got: near the ones it had before, then any.
fn ports_to_try(samples: &[u16]) -> Vec<u16> {
    let mut near: Vec<u16> = vec![];
    for d in 1..=700u16 {
        for s in samples {
            near.extend([s.checked_add(d), s.checked_sub(d)].into_iter().flatten().filter(|p| *p > 1023));
        }
    }
    let mut rng = rand::thread_rng();
    let mut any: Vec<u16> = (1024..=65535).collect();
    any.shuffle(&mut rng);
    let mut done = vec![false; 65536];
    let mut all = Vec::with_capacity(TRIES);
    // Two near ones for every other one, in case the guess is wrong.
    let (mut near, mut any) = (near.into_iter(), any.into_iter());
    while all.len() < TRIES {
        for p in [near.next(), near.next(), any.next()].into_iter().flatten() {
            if !std::mem::replace(&mut done[p as usize], true) {
                all.push(p);
            }
        }
    }
    all
}

/// Looks for a way from one of the own sockets to the other side. Both sides call this at the same
/// time, and one of them `picks`, so that both end with the same way.
pub async fn meet<N: Net>(net: &N, first: N::Sock, mine: &Nat, theirs: &Nat, tag: [u8; 16], picks: bool) -> Option<(Arc<N::Sock>, SocketAddrV4)> {
    if !mine.steady && !theirs.steady {
        return None;
    }
    let known = SocketAddrV4::new(theirs.ip, *theirs.ports.first()?);
    let mut socks = vec![Arc::new(first)];
    if !mine.steady {
        for _ in 1..PORTS {
            match net.bind().await {
                Ok(s) => socks.push(Arc::new(s)),
                Err(_) => break,
            }
        }
    }
    let (found, mut ways) = mpsc::unbounded_channel();
    let mut work = JoinSet::new();
    for s in &socks {
        let (s, found) = (s.clone(), found.clone());
        work.spawn(async move {
            let mut buf = [0; 64];
            loop {
                let (n, from) = match s.recv_from(&mut buf).await {
                    Ok(r) => r,
                    // Windows reports here that an earlier packet did not arrive.
                    Err(_) => {
                        sleep(Duration::from_millis(5)).await;
                        continue;
                    }
                };
                match kind(&buf[..n], &tag) {
                    // Several ways may work at the same time. Only the chosen one is announced.
                    Some(SEEN) if picks => {
                        found.send((s.clone(), from)).ok();
                    }
                    Some(DONE) if !picks => {
                        found.send((s.clone(), from)).ok();
                    }
                    Some(PROBE | SEEN) => {
                        s.send_to(&packet(SEEN, &tag), from).await.ok();
                    }
                    _ => {}
                }
            }
        });
    }
    let probe = packet(PROBE, &tag);
    if theirs.steady {
        let socks = socks.clone();
        work.spawn(async move {
            loop {
                for s in &socks {
                    s.send_to(&probe, known).await.ok();
                }
                sleep(Duration::from_millis(250)).await;
            }
        });
    } else {
        let (s, ip, ports) = (socks[0].clone(), theirs.ip, ports_to_try(&theirs.ports));
        work.spawn(async move {
            // The other side needs a moment to open its ports.
            sleep(Duration::from_millis(150)).await;
            loop {
                for some in ports.chunks(16) {
                    for p in some {
                        s.send_to(&probe, SocketAddrV4::new(ip, *p)).await.ok();
                    }
                    sleep(Duration::from_millis(12)).await;
                }
            }
        });
    }
    let way = timeout(PATIENCE, ways.recv()).await.ok().flatten();
    work.shutdown().await;
    if let Some((s, to)) = way.as_ref().filter(|_| picks) {
        for _ in 0..3 {
            s.send_to(&packet(DONE, &tag), *to).await.ok();
        }
    }
    way
}

/// Carries the packets of iroh over the way that was found, until the task is stopped. Returns the
/// address where iroh reaches it.
pub async fn carry(sock: Arc<UdpSocket>, peer: SocketAddrV4, iroh_port: u16, tag: [u8; 16]) -> Result<(SocketAddr, tokio::task::JoinHandle<()>)> {
    let inner = UdpSocket::bind("127.0.0.1:0").await?;
    let at = inner.local_addr()?;
    let iroh = SocketAddr::from((Ipv4Addr::LOCALHOST, iroh_port));
    let task = tokio::spawn(async move {
        let done = packet(DONE, &tag);
        let out = async {
            let mut b = vec![0; 2048];
            loop {
                match inner.recv_from(&mut b).await {
                    Ok((n, from)) if from == iroh => {
                        sock.send_to(&b[..n], peer).await.ok();
                    }
                    Ok(_) => {}
                    Err(_) => sleep(Duration::from_millis(2)).await,
                }
            }
        };
        let back = async {
            let mut b = vec![0; 2048];
            loop {
                match sock.recv_from(&mut b).await {
                    // The other side did not hear yet that this way was chosen.
                    Ok((n, from)) if from == SocketAddr::V4(peer) => match kind(&b[..n], &tag) {
                        Some(PROBE | SEEN) => {
                            sock.send_to(&done, peer).await.ok();
                        }
                        Some(_) => {}
                        None => {
                            inner.send_to(&b[..n], iroh).await.ok();
                        }
                    },
                    Ok(_) => {}
                    Err(_) => sleep(Duration::from_millis(2)).await,
                }
            }
        };
        tokio::join!(out, back);
    });
    Ok((at, task))
}

pub fn new_tag() -> [u8; 16] {
    rand::thread_rng().gen()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    /// Two modems and three STUN servers that exist in memory only.
    #[derive(Clone, Copy, PartialEq)]
    enum Kind {
        /// One port for everything, but only who was sent to may answer.
        Home,
        /// Another random port for every destination.
        Mobile,
        /// The same with a small block of ports, as many providers do it.
        MobileBlock,
        Blocked,
    }

    type Queue = mpsc::UnboundedSender<(Vec<u8>, SocketAddrV4)>;

    #[derive(Default)]
    struct Table {
        /// Port outside -> socket and, for a mobile network, the only destination.
        out: HashMap<u16, (usize, Option<SocketAddrV4>)>,
        allowed: std::collections::HashSet<(u16, SocketAddrV4)>,
        socks: Vec<Queue>,
    }

    struct Modem {
        ip: Ipv4Addr,
        kind: Kind,
        table: Mutex<Table>,
    }

    #[derive(Clone)]
    struct Behind(Arc<Modem>, Arc<Vec<Arc<Modem>>>);

    struct Fake {
        n: usize,
        at: Behind,
        inbox: tokio::sync::Mutex<mpsc::UnboundedReceiver<(Vec<u8>, SocketAddrV4)>>,
    }

    impl Net for Behind {
        type Sock = Fake;
        async fn bind(&self) -> io::Result<Fake> {
            let (tx, rx) = mpsc::unbounded_channel();
            let mut t = self.0.table.lock().unwrap();
            t.socks.push(tx);
            Ok(Fake { n: t.socks.len() - 1, at: self.clone(), inbox: tokio::sync::Mutex::new(rx) })
        }
    }

    impl Sock for Fake {
        async fn send_to(&self, data: &[u8], to: SocketAddrV4) -> io::Result<()> {
            let m = &self.at.0;
            let port = {
                let mut t = m.table.lock().unwrap();
                let only = (m.kind != Kind::Home).then_some(to);
                let old = t.out.iter().find(|(_, v)| **v == (self.n, only)).map(|(p, _)| *p);
                let port = old.unwrap_or_else(|| loop {
                    let p = match m.kind {
                        Kind::MobileBlock => rand::thread_rng().gen_range(30_000..31_000),
                        _ => rand::thread_rng().gen_range(1024..=65535),
                    };
                    if !t.out.contains_key(&p) {
                        break p;
                    }
                });
                t.out.insert(port, (self.n, only));
                t.allowed.insert((port, to));
                port
            };
            let from = SocketAddrV4::new(m.ip, port);
            if m.kind == Kind::Blocked {
                return Ok(());
            }
            if to.port() == 3478 {
                // A STUN server answers.
                let mut a = vec![1, 1, 0, 12];
                a.extend(&data[4..20]);
                a.extend([0, 0x20, 0, 8, 0, 1]);
                a.extend((from.port() ^ 0x2112).to_be_bytes());
                a.extend((u32::from(*from.ip()) ^ 0x2112_A442).to_be_bytes());
                self.at.0.table.lock().unwrap().socks[self.n].send((a, to)).ok();
                return Ok(());
            }
            if let Some(other) = self.at.1.iter().find(|o| o.ip == *to.ip()) {
                let t = other.table.lock().unwrap();
                if let Some((n, _)) = t.out.get(&to.port()).filter(|_| t.allowed.contains(&(to.port(), from))) {
                    t.socks[*n].send((data.to_vec(), from)).ok();
                }
            }
            Ok(())
        }
        async fn recv_from(&self, buf: &mut [u8]) -> io::Result<(usize, SocketAddrV4)> {
            let (d, from) = self.inbox.lock().await.recv().await.ok_or(io::ErrorKind::BrokenPipe)?;
            buf[..d.len()].copy_from_slice(&d);
            Ok((d.len(), from))
        }
    }

    fn stun() -> Vec<SocketAddrV4> {
        (1..4).map(|i| SocketAddrV4::new(Ipv4Addr::new(9, 9, 9, i), 3478)).collect()
    }

    /// Returns whether both sides found the same way, and proves it with a packet each.
    async fn try_it(a: Kind, b: Kind) -> bool {
        let modem = |ip, kind| Arc::new(Modem { ip: Ipv4Addr::new(1, 1, 1, ip), kind, table: Default::default() });
        let all = Arc::new(vec![modem(1, a), modem(2, b)]);
        let (a, b) = (Behind(all[0].clone(), all.clone()), Behind(all[1].clone(), all.clone()));
        let (sa, sb) = (a.bind().await.unwrap(), b.bind().await.unwrap());
        let servers = stun();
        let (na, nb) = tokio::join!(look(&sa, &servers), look(&sb, &servers));
        let (Some(na), Some(nb)) = (na, nb) else { return false };
        assert_eq!((na.steady, nb.steady), (a.0.kind == Kind::Home, b.0.kind == Kind::Home));
        let tag = new_tag();
        let (ra, rb) = tokio::join!(meet(&a, sa, &na, &nb, tag, true), meet(&b, sb, &nb, &na, tag, false));
        let (Some((sa, to_b)), Some((sb, to_a))) = (ra, rb) else { return false };
        let mut buf = [0; 64];
        sa.send_to(b"from a", to_b).await.unwrap();
        sb.send_to(b"from b", to_a).await.unwrap();
        for (s, from, want) in [(&sb, to_a, b"from a"), (&sa, to_b, b"from b")] {
            loop {
                let (n, f) = timeout(Duration::from_secs(1), s.recv_from(&mut buf)).await.expect("nothing arrives").unwrap();
                if kind(&buf[..n], &tag).is_none() {
                    assert_eq!((&buf[..n], f), (&want[..], from));
                    break;
                }
            }
        }
        true
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_home_and_a_mobile_network_find_a_direct_way() {
        for (a, b) in [
            (Kind::Home, Kind::Home), (Kind::Home, Kind::Mobile), (Kind::Mobile, Kind::Home),
            (Kind::Home, Kind::MobileBlock), (Kind::MobileBlock, Kind::Home),
        ] {
            let t = Instant::now();
            assert!(try_it(a, b).await, "no way after {:?}", t.elapsed());
            assert!(t.elapsed() < Duration::from_secs(7));
        }
    }

    #[tokio::test]
    async fn no_way_is_said_soon() {
        let t = Instant::now();
        assert!(!try_it(Kind::Mobile, Kind::Mobile).await);
        assert!(t.elapsed() < Duration::from_secs(1));
        assert!(!try_it(Kind::Home, Kind::Blocked).await);
        assert!(t.elapsed() < Duration::from_secs(4));
    }

    #[test]
    fn near_ports_come_first() {
        let p = ports_to_try(&[30_000]);
        assert_eq!(p.len(), TRIES);
        let near = p[..1000].iter().filter(|p| (29_300..=30_700).contains(*p)).count();
        assert!(near > 600, "{near}");
        assert_eq!(p.iter().collect::<std::collections::HashSet<_>>().len(), TRIES);
        assert!(ports_to_try(&[1024, 65535]).iter().all(|p| *p > 1023));
    }

    #[test]
    fn answers_of_servers_are_read_with_care() {
        let (_, id) = question();
        let mut a = vec![1, 1, 0, 12, 0x21, 0x12, 0xA4, 0x42];
        a.extend(id);
        a.extend([0, 1, 0, 8, 0, 1, 0x12, 0x34, 5, 6, 7, 8]);
        assert_eq!(seen_as(&a, &id), Some("5.6.7.8:4660".parse().unwrap()));
        assert_eq!(seen_as(&a, &[0; 12]), None);
        for n in 0..a.len() {
            assert_eq!(seen_as(&a[..n], &id), None);
        }
    }

    #[tokio::test]
    async fn packets_of_iroh_pass_and_the_others_do_not() {
        let (a, b) = (Arc::new(Real.bind().await.unwrap()), Arc::new(Real.bind().await.unwrap()));
        let v4 = |s: &UdpSocket| SocketAddrV4::new(Ipv4Addr::LOCALHOST, s.local_addr().unwrap().port());
        let (pa, pb) = (v4(&a), v4(&b));
        let (ia, ib) = (Real.bind().await.unwrap(), Real.bind().await.unwrap());
        let tag = new_tag();
        let (at_a, ta) = carry(a, pb, v4(&ia).port(), tag).await.unwrap();
        let (_at_b, tb) = carry(b, pa, v4(&ib).port(), tag).await.unwrap();
        let mut buf = [0; 64];
        let stranger = Real.bind().await.unwrap();
        stranger.send_to(b"evil", at_a).await.unwrap();
        stranger.send_to(b"evil", pa).await.unwrap();
        ia.send_to(b"hello", at_a).await.unwrap();
        let (n, _) = timeout(Duration::from_secs(2), ib.recv_from(&mut buf)).await.unwrap().unwrap();
        assert_eq!(&buf[..n], b"hello");
        assert!(timeout(Duration::from_millis(200), ia.recv_from(&mut buf)).await.is_err());
        ta.abort();
        tb.abort();
    }
}
