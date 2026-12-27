//! Wakes a sleeping computer on the same network. Its network card answers to a magic packet.
use std::net::{IpAddr, Ipv4Addr, SocketAddr, UdpSocket};

/// An IPv4 address and prefix length on a physical local network (Wi-Fi / Ethernet).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct LanNet {
    pub ip: Ipv4Addr,
    pub prefix: u8,
}

/// Whether an IPv4 address belongs to a real local network (excluding loopback, link-local,
/// CGNAT/Tailscale 100.64.0.0/10, and Byte Connect virtual LAN rooms 10.201.0.0/16).
pub fn is_lan_ipv4(ip: Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    ip.is_private() && !ip.is_loopback() && !ip.is_link_local() && !(a == 10 && b == 201)
}

impl LanNet {
    pub fn mask(&self) -> u32 {
        let p = self.prefix.clamp(1, 31);
        u32::MAX << (32 - p)
    }

    pub fn broadcast(&self) -> Ipv4Addr {
        Ipv4Addr::from(u32::from(self.ip) | !self.mask())
    }

    pub fn contains(&self, other: Ipv4Addr) -> bool {
        is_lan_ipv4(other) && (u32::from(self.ip) & self.mask()) == (u32::from(other) & self.mask())
    }
}

/// Parses `"192.168.1.55/24"`, `"192.168.1.55:21287"`, or `"192.168.1.55"` into a local network.
pub fn parse_cidr(s: &str) -> Option<LanNet> {
    let s = s.trim();
    if let Some((ip_s, p_s)) = s.split_once('/') {
        let ip: Ipv4Addr = ip_s.parse().ok()?;
        let prefix: u8 = p_s.parse().ok()?;
        if !(1..=30).contains(&prefix) || !is_lan_ipv4(ip) {
            return None;
        }
        return Some(LanNet { ip, prefix });
    }
    let ip = match s.parse::<SocketAddr>() {
        Ok(SocketAddr::V4(v4)) => *v4.ip(),
        _ => s.parse::<Ipv4Addr>().ok()?,
    };
    is_lan_ipv4(ip).then_some(LanNet { ip, prefix: 24 })
}

/// Extracts unique private LAN IPv4 addresses from socket, CIDR, or plain IP strings.
pub fn extract_lan_ips(addrs: &[String]) -> Vec<Ipv4Addr> {
    let mut out = Vec::new();
    for s in addrs {
        if let Some(net) = parse_cidr(s) {
            if !out.contains(&net.ip) {
                out.push(net.ip);
            }
        }
    }
    out
}

/// Whether any local network in `lans` contains an IP from `target_addrs`.
pub fn same_subnet(lans: &[LanNet], target_addrs: &[String]) -> bool {
    let targets = extract_lan_ips(target_addrs);
    lans.iter().any(|net| targets.iter().any(|ip| net.contains(*ip)))
}

/// Whether two lists of address strings share a local IPv4 subnet.
pub fn addrs_share_subnet(a: &[String], b: &[String]) -> bool {
    let a_nets: Vec<LanNet> = a.iter().filter_map(|s| parse_cidr(s)).collect();
    same_subnet(&a_nets, b)
}

/// `aa:bb:cc:dd:ee:ff` in any case and with `-`, but not all-zero and not for a group.
pub fn parse(mac: &str) -> Option<[u8; 6]> {
    let b: Vec<u8> = mac
        .split([':', '-'])
        .map(|p| (p.len() == 2 && p.is_ascii()).then(|| u8::from_str_radix(p, 16).ok()).flatten())
        .collect::<Option<_>>()?;
    let b: [u8; 6] = b.try_into().ok()?;
    (b != [0; 6] && b[0] & 1 == 0).then_some(b)
}

/// More than any computer has network cards. A longer list would only flood the home network.
const MOST_MACS: usize = 25;
const MOST_TARGETS: usize = 16;

fn packets(macs: &[String]) -> Vec<Vec<u8>> {
    let mut all: Vec<_> = Vec::new();
    // The same one twice takes no place away from another.
    for m in macs.iter().filter_map(|m| parse(m)) {
        if all.len() < MOST_MACS && !all.contains(&m) {
            all.push(m);
        }
    }
    all.into_iter().map(packet).collect()
}

pub fn packet(mac: [u8; 6]) -> Vec<u8> {
    [vec![0xff; 6], mac.repeat(16)].concat()
}

/// Sends magic packets from each local LAN interface to its directed subnet broadcast,
/// limited broadcast (ports 9 and 7), and any matching target IP. Returns false when no
/// real LAN interface or valid MAC is available.
pub fn send_on_lans(macs: &[String], lans: &[LanNet], target_ips: &[Ipv4Addr]) -> bool {
    let packets = packets(macs);
    if packets.is_empty() || lans.is_empty() {
        return false;
    }
    let mut sent = false;
    for net in lans {
        let Ok(s) = UdpSocket::bind((net.ip, 0)) else { continue };
        if s.set_broadcast(true).is_err() {
            continue;
        }
        let bcast = net.broadcast();
        let [a, b, c, _] = net.ip.octets();
        let slash24 = Ipv4Addr::new(a, b, c, 255);
        for p in &packets {
            sent |= s.send_to(p, (bcast, 9)).is_ok();
            sent |= s.send_to(p, (bcast, 7)).is_ok();
            sent |= s.send_to(p, (Ipv4Addr::BROADCAST, 9)).is_ok();
            sent |= s.send_to(p, (Ipv4Addr::BROADCAST, 7)).is_ok();
            if slash24 != bcast {
                sent |= s.send_to(p, (slash24, 9)).is_ok();
            }
            for tip in target_ips.iter().filter(|t| net.contains(**t)).take(MOST_TARGETS) {
                sent |= s.send_to(p, (*tip, 9)).is_ok();
            }
        }
    }
    sent
}

/// From every private LAN network of this device. Returns whether anything went out.
pub fn send(macs: &[String], own: &[IpAddr]) -> bool {
    let lans: Vec<LanNet> = own
        .iter()
        .filter_map(|i| match i {
            IpAddr::V4(ip) if is_lan_ipv4(*ip) => Some(LanNet { ip: *ip, prefix: 24 }),
            _ => None,
        })
        .collect();
    send_on_lans(macs, &lans, &[])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_and_packets() {
        assert_eq!(parse("AA-bb:cc:dd:ee:0f"), Some([0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0x0f]));
        for bad in ["", "00:00:00:00:00:00", "01:00:5e:00:00:01", "ff:ff:ff:ff:ff:ff", "aa:bb:cc:dd:ee", "aa:bb:cc:dd:ee:gg", "a:bb:cc:dd:ee:ff", "ğ:bb:cc:dd:ee:ff"] {
            assert!(parse(bad).is_none(), "{bad}");
        }
        let p = packet([2, 0, 0, 0, 0, 1]);
        assert_eq!((p.len(), &p[..7], &p[96..]), (102, &[255, 255, 255, 255, 255, 255, 2][..], &[2, 0, 0, 0, 0, 1][..]));
        let many: Vec<String> = (0..=255u8).map(|i| format!("02:00:00:00:00:{i:02x}")).collect();
        assert_eq!((packets(&many).len(), packets(&vec![many[1].clone(); 90]).len()), (25, 1), "nobody floods the network");
        let last = [vec![many[1].clone(); 90], vec![many[2].clone()]].concat();
        assert_eq!(packets(&last).len(), 2, "a repeated one hides no other");
        assert!(!send(&["x".into()], &[]));
        assert!(!send_on_lans(&["02:00:00:00:00:01".into()], &[], &[]));
    }

    #[test]
    fn subnets_distinguish_lan_from_virtual_and_cellular() {
        let home = parse_cidr("192.168.1.55/24").unwrap();
        assert_eq!(home.broadcast(), Ipv4Addr::new(192, 168, 1, 255));
        assert!(home.contains(Ipv4Addr::new(192, 168, 1, 42)));
        assert!(!home.contains(Ipv4Addr::new(192, 168, 2, 42)));
        assert!(same_subnet(&[home], &["192.168.1.42:21287".into()]));
        assert!(!same_subnet(&[home], &["10.0.50.12:21287".into()]));
        let slash23 = parse_cidr("192.168.2.10/23").unwrap();
        assert_eq!(slash23.broadcast(), Ipv4Addr::new(192, 168, 3, 255));
        assert!(slash23.contains(Ipv4Addr::new(192, 168, 3, 99)));
        // Byte Connect LAN rooms and CGNAT / Tailscale / public / loopback are not physical LANs.
        for non_lan in ["10.201.5.2/24", "100.64.1.5/24", "127.0.0.1/8", "8.8.8.8/24", "169.254.1.2/16", "192.168.1.5/32"] {
            assert!(parse_cidr(non_lan).is_none(), "{non_lan}");
        }
    }
}
