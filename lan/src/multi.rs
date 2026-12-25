//! Windows sends a multicast once, from one address of the adapter, and so it would reach one room only. A
//! Minecraft world that is opened to the network announces itself that way, and Windows itself looks for the
//! names and printers of others like that. This gives every other room a copy with its own address.
use std::{
    collections::VecDeque,
    net::{Ipv4Addr, UdpSocket},
    sync::{
        atomic::{AtomicBool, Ordering::SeqCst},
        Arc, Mutex,
    },
    time::{Duration, Instant},
};
use windows_sys::Win32::Networking::WinSock::*;

/// Of the copies that are on their way at the moment: the addresses, and how to end that.
static RUNNING: Mutex<Option<(Vec<Ipv4Addr>, Arc<AtomicBool>)>> = Mutex::new(None);
const SIO_RCVALL: u32 = 0x9800_0001;

/// `rooms` are the addresses of this device in the rooms that are on.
pub fn keep(mut rooms: Vec<Ipv4Addr>) {
    rooms.sort();
    if rooms.len() < 2 {
        rooms.clear();
    }
    let mut running = RUNNING.lock().unwrap();
    if running.as_ref().map_or(rooms.is_empty(), |r| r.0 == rooms) {
        return;
    }
    if let Some((_, stop)) = running.take() {
        stop.store(true, SeqCst);
    }
    if rooms.is_empty() {
        return;
    }
    let stop = Arc::new(AtomicBool::new(false));
    *running = Some((rooms.clone(), stop.clone()));
    std::thread::spawn(move || {
        while !stop.load(SeqCst) {
            // The adapter may just be on its way.
            copy_until(&rooms, &stop);
            std::thread::sleep(Duration::from_secs(1));
        }
    });
}

/// From which address Windows sends a multicast that no program chose an address for.
fn usual_source() -> Option<Ipv4Addr> {
    let s = UdpSocket::bind("0.0.0.0:0").ok()?;
    s.connect("224.0.2.60:9").ok()?;
    match s.local_addr().ok()?.ip() {
        std::net::IpAddr::V4(ip) => Some(ip),
        _ => None,
    }
}

/// A UDP packet to a multicast address that left from `source`: what tells it from others.
fn worth_a_copy(packet: &[u8], source: Ipv4Addr) -> Option<[u8; 8]> {
    let head = (*packet.first()? & 15) as usize * 4;
    let whole = u16::from_be_bytes([*packet.get(2)?, *packet.get(3)?]) as usize;
    let fits = packet[0] >> 4 == 4 && head >= 20 && whole >= head + 8 && whole <= packet.len();
    if !fits || packet[9] != 17 || packet[12..16] != source.octets() || !(224..240).contains(&packet[16]) {
        return None;
    }
    // One part of a bigger packet.
    if u16::from_be_bytes([packet[6], packet[7]]) & 0x3fff != 0 {
        return None;
    }
    let mut id = [0u8; 8];
    id[..2].copy_from_slice(&packet[4..6]);
    id[2..6].copy_from_slice(&packet[head..head + 4]);
    id[6..].copy_from_slice(&packet[2..4]);
    Some(id)
}

/// The same packet from another address.
fn from_address(packet: &[u8], to: Ipv4Addr) -> Vec<u8> {
    let head = (packet[0] & 15) as usize * 4;
    let whole = u16::from_be_bytes([packet[2], packet[3]]) as usize;
    let mut p = packet[..whole].to_vec();
    p[12..16].copy_from_slice(&to.octets());
    // Windows fills in the sum of the first part. The one of the second part is not needed in IPv4.
    p[10..12].fill(0);
    p[head + 6..head + 8].fill(0);
    p
}

struct Raw(SOCKET);

impl Drop for Raw {
    fn drop(&mut self) {
        unsafe { closesocket(self.0) };
    }
}

fn address(ip: Ipv4Addr) -> SOCKADDR_IN {
    let mut a: SOCKADDR_IN = unsafe { std::mem::zeroed() };
    a.sin_family = AF_INET;
    a.sin_addr.S_un.S_addr = u32::from_ne_bytes(ip.octets());
    a
}

fn raw(ip: Ipv4Addr) -> Option<Raw> {
    unsafe {
        let s = Raw(socket(AF_INET as i32, SOCK_RAW as i32, IPPROTO_IP as i32));
        if s.0 == INVALID_SOCKET {
            return None;
        }
        let (a, yes, own) = (address(ip), 1u32, u32::from_ne_bytes(ip.octets()));
        let set = |name: i32, value: &u32| setsockopt(s.0, IPPROTO_IP as i32, name, value as *const u32 as _, 4) == 0;
        (bind(s.0, &a as *const _ as _, size_of::<SOCKADDR_IN>() as i32) == 0 && set(IP_HDRINCL, &yes) && set(IP_MULTICAST_IF, &own)).then_some(s)
    }
}

fn copy_until(rooms: &[Ipv4Addr], stop: &AtomicBool) {
    let Some(source) = usual_source().filter(|s| rooms.contains(s)) else { return };
    let Some(ear) = raw(source) else { return };
    let others: Vec<(Ipv4Addr, Raw)> = rooms.iter().filter(|r| **r != source).filter_map(|r| Some((*r, raw(*r)?))).collect();
    unsafe {
        let (all, mut n, wait) = (1u32, 0u32, 1000u32);
        let listens = WSAIoctl(ear.0, SIO_RCVALL, &all as *const u32 as _, 4, std::ptr::null_mut(), 0, &mut n, std::ptr::null_mut(), None) == 0;
        if !listens || others.is_empty() || setsockopt(ear.0, SOL_SOCKET, SO_RCVTIMEO, &wait as *const u32 as _, 4) != 0 {
            return;
        }
    }
    let mut seen: VecDeque<([u8; 8], Instant)> = VecDeque::new();
    let mut packet = vec![0u8; 65536];
    let mut looked = Instant::now();
    while !stop.load(SeqCst) {
        if looked.elapsed() > Duration::from_secs(5) {
            looked = Instant::now();
            if usual_source() != Some(source) {
                return;
            }
        }
        let n = unsafe { recv(ear.0, packet.as_mut_ptr(), packet.len() as i32, 0) };
        if n <= 0 {
            if unsafe { WSAGetLastError() } == WSAETIMEDOUT {
                continue;
            }
            return;
        }
        let Some(id) = worth_a_copy(&packet[..n as usize], source) else { continue };
        // Windows shows a packet twice: when it leaves, and when it comes back to this device.
        seen.retain(|s| s.1.elapsed() < Duration::from_millis(400));
        if seen.iter().any(|s| s.0 == id) {
            continue;
        }
        seen.push_back((id, Instant::now()));
        let group = address(Ipv4Addr::new(packet[16], packet[17], packet[18], packet[19]));
        for (ip, s) in &others {
            let copy = from_address(&packet[..n as usize], *ip);
            unsafe { sendto(s.0, copy.as_ptr(), copy.len() as i32, 0, &group as *const _ as _, size_of::<SOCKADDR_IN>() as i32) };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn packet(from: [u8; 4], to: [u8; 4]) -> Vec<u8> {
        let mut p = vec![0x45, 0, 0, 33, 7, 7, 0, 0, 4, 17, 9, 9];
        p.extend_from_slice(&from);
        p.extend_from_slice(&to);
        p.extend_from_slice(&[0x17, 0xe0, 0x11, 0x5d, 0, 13, 5, 5]);
        p.extend_from_slice(b"world");
        p
    }

    #[test]
    fn only_a_multicast_of_this_device_is_copied() {
        let here = Ipv4Addr::new(10, 201, 5, 1);
        let p = packet([10, 201, 5, 1], [224, 0, 2, 60]);
        let id = worth_a_copy(&p, here).unwrap();
        assert_eq!(worth_a_copy(&[p.clone(), vec![0; 9]].concat(), here), Some(id));
        // From another member, to one device, a broadcast, a part of something bigger, or cut off.
        assert!(worth_a_copy(&packet([10, 201, 5, 2], [224, 0, 2, 60]), here).is_none());
        for to in [[10, 201, 5, 2], [255; 4], [240, 0, 0, 1]] {
            assert!(worth_a_copy(&packet([10, 201, 5, 1], to), here).is_none());
        }
        let mut part = p.clone();
        part[6] = 0x20;
        assert!(worth_a_copy(&part, here).is_none() && worth_a_copy(&p[..30], here).is_none() && worth_a_copy(&[], here).is_none());
    }

    #[test]
    fn a_copy_says_the_same_from_another_address() {
        let p = packet([10, 201, 5, 1], [224, 0, 2, 60]);
        let c = from_address(&p, Ipv4Addr::new(10, 201, 9, 4));
        assert_eq!((&c[12..16], &c[16..26], &c[28..]), (&[10, 201, 9, 4][..], &p[16..26], &b"world"[..]));
        assert_eq!((&c[10..12], &c[26..28]), (&[0, 0][..], &[0, 0][..]));
        // So it is not copied once more.
        assert!(worth_a_copy(&c, Ipv4Addr::new(10, 201, 5, 1)).is_none());
    }
}
