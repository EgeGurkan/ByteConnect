//! Finds the Cast receivers of the home network (mDNS, `_googlecast._tcp.local`).
//! The question goes out from an own port, so every answer comes straight back and Android needs no
//! multicast lock.
use hbb_common::log;
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    net::{Ipv4Addr, SocketAddr, SocketAddrV4, UdpSocket},
    time::{Duration, Instant},
};

const SERVICE: &str = "_googlecast._tcp.local";
const GROUP: Ipv4Addr = Ipv4Addr::new(224, 0, 0, 251);
/// `ca` of the TXT record: the first bit says that it has a screen.
const HAS_SCREEN: u32 = 1;

#[derive(Debug, Clone, PartialEq)]
pub struct Receiver {
    pub id: String,
    pub name: String,
    pub model: String,
    pub ip: Ipv4Addr,
    pub port: u16,
}

impl Receiver {
    pub fn json(&self) -> Value {
        json!({ "id": self.id, "name": self.name, "model": self.model, "ip": self.ip.to_string(), "port": self.port })
    }
}

fn question() -> Vec<u8> {
    let mut b = vec![0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0];
    for label in SERVICE.split('.') {
        b.push(label.len() as u8);
        b.extend(label.as_bytes());
    }
    // PTR, and the answer may come to this port only.
    b.extend([0, 0, 12, 0x80, 1]);
    b
}

fn own_addresses() -> Vec<Ipv4Addr> {
    let mut all: Vec<Ipv4Addr> = default_net::get_interfaces()
        .iter()
        // The network of the mobile operator, and VPN apps.
        .filter(|i| !cfg!(target_os = "android") || !["lo", "tun", "dummy", "ppp", "rmnet", "ccmni"].iter().any(|n| i.name.starts_with(n)))
        .flat_map(|i| i.ipv4.iter().map(|a| a.addr))
        .filter(|a| !a.is_loopback() && !a.is_unspecified())
        .collect();
    all.sort();
    all.dedup();
    all
}

fn socket_of(own: Ipv4Addr) -> std::io::Result<UdpSocket> {
    use socket2::{Domain, Protocol, Socket, Type};
    let s = Socket::new(Domain::IPV4, Type::DGRAM, Some(Protocol::UDP))?;
    s.bind(&SocketAddr::from((own, 0)).into())?;
    s.set_multicast_if_v4(&own)?;
    s.set_multicast_ttl_v4(4)?;
    s.set_nonblocking(true)?;
    Ok(s.into())
}

pub fn search(wait: Duration) -> Vec<Receiver> {
    let sockets: Vec<UdpSocket> = own_addresses()
        .into_iter()
        .filter_map(|ip| socket_of(ip).map_err(|e| log::debug!("cast search on one network: {e}")).ok())
        .collect();
    let (ask, to) = (question(), SocketAddrV4::new(GROUP, 5353));
    let mut found: Vec<Receiver> = vec![];
    let (start, mut asked) = (Instant::now(), 0);
    let mut buf = [0u8; 9000];
    while start.elapsed() < wait {
        // Wi-Fi loses some of these.
        if start.elapsed() >= Duration::from_millis([0, 300, 1000, u64::MAX][asked]) {
            asked += 1;
            for s in &sockets {
                s.send_to(&ask, to).ok();
            }
        }
        for s in &sockets {
            while let Ok((n, SocketAddr::V4(from))) = s.recv_from(&mut buf) {
                for r in read_answer(&buf[..n], *from.ip()) {
                    if !found.iter().any(|f| f.id == r.id) {
                        found.push(r);
                    }
                }
            }
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    found.sort_by_key(|r| r.name.to_lowercase());
    found
}

/// A name in a DNS message, and where the next field starts.
fn name(b: &[u8], mut at: usize) -> Option<(String, usize)> {
    let (mut out, mut after, mut jumps) = (String::new(), None, 0);
    loop {
        let n = *b.get(at)? as usize;
        if n == 0 {
            return Some((out, after.unwrap_or(at + 1)));
        }
        if n & 0xc0 == 0xc0 {
            after.get_or_insert(at + 2);
            at = (n & 0x3f) << 8 | *b.get(at + 1)? as usize;
            jumps += 1;
            if jumps > 16 {
                return None;
            }
            continue;
        }
        if !out.is_empty() {
            out.push('.');
        }
        out.push_str(&String::from_utf8_lossy(b.get(at + 1..at + 1 + n)?));
        if out.len() > 1000 {
            return None;
        }
        at += 1 + n;
    }
}

fn u16_at(b: &[u8], at: usize) -> Option<u16> {
    Some(u16::from_be_bytes([*b.get(at)?, *b.get(at + 1)?]))
}

/// What the user reads. It comes from the network, so it is made harmless.
fn plain(s: &str) -> String {
    s.chars().filter(|c| !c.is_control()).take(80).collect::<String>().trim().to_owned()
}

fn read_answer(b: &[u8], from: Ipv4Addr) -> Vec<Receiver> {
    let mut services: HashMap<String, (u16, String)> = HashMap::new();
    let mut texts: HashMap<String, HashMap<String, String>> = HashMap::new();
    let mut hosts: HashMap<String, Ipv4Addr> = HashMap::new();
    let mut read = || -> Option<()> {
        let mut at = 12;
        for _ in 0..u16_at(b, 4)? {
            at = name(b, at)?.1 + 4;
        }
        let records = u16_at(b, 6)? as usize + u16_at(b, 8)? as usize + u16_at(b, 10)? as usize;
        for _ in 0..records {
            let (owner, next) = name(b, at)?;
            let (kind, size) = (u16_at(b, next)?, u16_at(b, next + 8)? as usize);
            let data = next + 10;
            let rest = b.get(data..data + size)?;
            match kind {
                1 if size == 4 => {
                    hosts.insert(owner, Ipv4Addr::new(rest[0], rest[1], rest[2], rest[3]));
                }
                33 => {
                    services.insert(owner, (u16_at(b, data + 4)?, name(b, data + 6)?.0));
                }
                16 => {
                    let (mut i, mut all) = (0, HashMap::new());
                    while let Some(n) = rest.get(i) {
                        let Some(entry) = rest.get(i + 1..i + 1 + *n as usize) else { break };
                        if let Some((k, v)) = String::from_utf8_lossy(entry).split_once('=') {
                            all.insert(k.to_owned(), v.to_owned());
                        }
                        i += 1 + *n as usize;
                    }
                    texts.insert(owner, all);
                }
                _ => {}
            }
            at = data + size;
        }
        Some(())
    };
    // Half an answer still has whole records in it.
    let _ = read();
    services
        .into_iter()
        .filter(|(owner, _)| owner.ends_with(SERVICE))
        .filter_map(|(owner, (port, host))| {
            let text = texts.remove(&owner).unwrap_or_default();
            let get = |k: &str| plain(text.get(k).map_or("", |v| v));
            let screen = get("ca").parse::<u32>().map_or(true, |c| c & HAS_SCREEN != 0);
            let label = owner.split('.').next().unwrap_or_default();
            let (id, name) = (get("id"), get("fn"));
            // Only the one that answered, so that nobody can send the picture to somebody else.
            let ip = hosts.get(&host).copied().filter(|ip| *ip == from).unwrap_or(from);
            (screen && port != 0).then(|| Receiver {
                id: if id.is_empty() { plain(label) } else { id },
                name: if name.is_empty() { plain(label) } else { name },
                model: get("md"),
                ip,
                port,
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn labels(s: &str) -> Vec<u8> {
        let mut b = vec![];
        s.split('.').for_each(|l| {
            b.push(l.len() as u8);
            b.extend(l.as_bytes());
        });
        b.push(0);
        b
    }

    fn answer(ca: &str, ip: [u8; 4]) -> Vec<u8> {
        let mut b = vec![0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 3];
        let record = |owner: &[u8], kind: u8, data: &[u8]| {
            let mut r = owner.to_vec();
            r.extend([0, kind, 0x80, 1, 0, 0, 0, 120]);
            r.extend((data.len() as u16).to_be_bytes());
            r.extend(data);
            r
        };
        let mut instance = b"\x05TV-ab".to_vec();
        instance.extend([0xc0, 12]);
        b.extend(record(&labels(SERVICE), 12, &instance));
        let mut text = vec![];
        for t in ["id=abc", "fn=Oturma Odas\u{131}", "md=Chromecast Ultra", ca] {
            text.push(t.len() as u8);
            text.extend(t.as_bytes());
        }
        let owner = instance.clone();
        b.extend(record(&owner, 16, &text));
        let mut service = vec![0, 0, 0, 0];
        service.extend(8009u16.to_be_bytes());
        service.extend(labels("box.local"));
        b.extend(record(&owner, 33, &service));
        b.extend(record(&labels("box.local"), 1, &ip));
        b
    }

    #[test]
    fn a_tv_is_found_with_its_name() {
        let from = Ipv4Addr::new(192, 168, 1, 9);
        let r = read_answer(&answer("ca=201221", [192, 168, 1, 9]), from);
        assert_eq!(
            r,
            [Receiver { id: "abc".into(), name: "Oturma Odas\u{131}".into(), model: "Chromecast Ultra".into(), ip: from, port: 8009 }]
        );
        // An address that is not its own does not count.
        assert_eq!(read_answer(&answer("ca=5", [8, 8, 8, 8]), from)[0].ip, from);
    }

    #[test]
    fn a_speaker_has_no_screen() {
        assert!(read_answer(&answer("ca=199172", [1, 1, 1, 1]), Ipv4Addr::LOCALHOST).is_empty());
    }

    #[test]
    fn nonsense_is_no_tv() {
        let good = answer("ca=5", [1, 2, 3, 4]);
        for n in 0..good.len() {
            let _ = read_answer(&good[..n], Ipv4Addr::LOCALHOST);
        }
        for i in 0..good.len() {
            let mut b = good.clone();
            b[i] = 0xff;
            let _ = read_answer(&b, Ipv4Addr::LOCALHOST);
        }
        // A name that points at itself.
        assert!(name(&[0xc0, 0], 0).is_none());
    }
}
