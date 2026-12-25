//! Wakes a sleeping computer on the same network. Its network card answers to a magic packet.
use std::net::{IpAddr, Ipv4Addr, UdpSocket};

/// `aa:bb:cc:dd:ee:ff` in any case and with `-`, but not all-zero and not for a group.
pub fn parse(mac: &str) -> Option<[u8; 6]> {
    let b: Vec<u8> = mac
        .split([':', '-'])
        .map(|p| (p.len() == 2 && p.is_ascii()).then(|| u8::from_str_radix(p, 16).ok()).flatten())
        .collect::<Option<_>>()?;
    let b: [u8; 6] = b.try_into().ok()?;
    (b != [0; 6] && b[0] & 1 == 0).then_some(b)
}

pub fn packet(mac: [u8; 6]) -> Vec<u8> {
    [vec![0xff; 6], mac.repeat(16)].concat()
}

/// From every network of this device. Returns whether anything went out.
pub fn send(macs: &[String], own: &[IpAddr]) -> bool {
    let packets: Vec<_> = macs.iter().filter_map(|m| parse(m)).map(packet).collect();
    let mut from: Vec<Ipv4Addr> = own.iter().filter_map(|i| if let IpAddr::V4(i) = i { Some(*i) } else { None }).collect();
    from.push(Ipv4Addr::UNSPECIFIED);
    let mut sent = false;
    for ip in from {
        let Ok(s) = UdpSocket::bind((ip, 0)) else { continue };
        if s.set_broadcast(true).is_err() {
            continue;
        }
        let [a, b, c, _] = ip.octets();
        for p in &packets {
            sent |= s.send_to(p, (Ipv4Addr::BROADCAST, 9)).is_ok();
            if !ip.is_unspecified() {
                sent |= s.send_to(p, (Ipv4Addr::new(a, b, c, 255), 9)).is_ok();
            }
        }
    }
    sent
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
        assert!(!send(&["x".into()], &[]));
    }
}
