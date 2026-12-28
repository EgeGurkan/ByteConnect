#[cfg(not(target_os = "ios"))]
use hbb_common::whoami;
use hbb_common::{
    allow_err,
    anyhow::bail,
    config::Config,
    config,
    log,
    protobuf::Message as _,
    rendezvous_proto::*,
    tokio::{
        self,
        sync::mpsc::{unbounded_channel, UnboundedReceiver, UnboundedSender},
    },
    ResultType,
};

use std::{
    collections::{HashMap, HashSet},
    net::{IpAddr, Ipv4Addr, SocketAddr, ToSocketAddrs, UdpSocket},
    sync::{
        atomic::{AtomicBool, Ordering::SeqCst},
        Mutex,
    },
    time::{Duration, Instant},
};

type Message = RendezvousMessage;

/// The network cards as they were a moment ago, at first none. To list them, Windows asks every
/// gateway for its hardware address, and each one that is not there takes three seconds. Nobody who
/// connects should wait for that.
#[cfg(not(target_os = "ios"))]
fn interfaces() -> Vec<default_net::Interface> {
    static CARDS: Mutex<(Vec<default_net::Interface>, Option<Instant>)> = Mutex::new((Vec::new(), None));
    static BUSY: AtomicBool = AtomicBool::new(false);
    let (cards, at) = CARDS.lock().unwrap().clone();
    if at.map_or(true, |t| t.elapsed() > Duration::from_secs(20)) && !BUSY.swap(true, SeqCst) {
        std::thread::spawn(|| {
            let now = default_net::get_interfaces();
            *CARDS.lock().unwrap() = (now, Some(Instant::now()));
            BUSY.store(false, SeqCst);
        });
    }
    cards
}

/// For what cannot be done later.
#[cfg(not(target_os = "ios"))]
fn interfaces_now() -> Vec<default_net::Interface> {
    let known = interfaces();
    if known.is_empty() {
        default_net::get_interfaces()
    } else {
        known
    }
}

/// Local addresses of this device, including loopback.
fn local_ips(cached_only: bool) -> HashSet<IpAddr> {
    let mut ips = HashSet::from([
        IpAddr::V4(Ipv4Addr::LOCALHOST),
        IpAddr::V6(std::net::Ipv6Addr::LOCALHOST),
    ]);
    #[cfg(target_os = "android")]
    {
        let _ = cached_only;
        for (_, addr, _) in own_networks() {
            ips.insert(IpAddr::V4(addr));
        }
    }
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        let list = if cached_only { interfaces() } else { interfaces_now() };
        for iface in list {
            for v4 in iface.ipv4 {
                ips.insert(IpAddr::V4(v4.addr));
            }
            for v6 in iface.ipv6 {
                ips.insert(IpAddr::V6(v6.addr));
            }
        }
    }
    #[cfg(target_os = "ios")]
    let _ = cached_only;
    ips
}

fn is_local_ip(ip: &IpAddr, own_ips: &HashSet<IpAddr>) -> bool {
    ip.is_loopback() || own_ips.contains(ip)
}

fn is_self_peer(
    peer: &config::DiscoveryPeer,
    own_ids: &HashSet<String>,
    own_ips: &HashSet<IpAddr>,
) -> bool {
    own_ids.contains(&peer.id.to_lowercase())
        || peer
            .ip_mac
            .keys()
            .any(|k| k.parse::<IpAddr>().map_or(false, |ip| is_local_ip(&ip, own_ips)))
}

static KNOWN_OWN_ID: Mutex<String> = Mutex::new(String::new());

/// Remembers the ID reported by the service so sync callers inside a tokio runtime never call IPC.
pub fn remember_own_id(id: &str) {
    if !id.is_empty() {
        *KNOWN_OWN_ID.lock().unwrap() = id.to_owned();
    }
}

/// Fast, non-IPC check used when listing cached LAN peers (safe to call from inside a tokio runtime).
pub fn is_self_cached_peer(peer: &config::DiscoveryPeer) -> bool {
    let mut own_ids = HashSet::new();
    let known = KNOWN_OWN_ID.lock().unwrap().clone();
    if !known.is_empty() {
        own_ids.insert(known.to_lowercase());
    }
    let local_id = Config::get_id();
    if !local_id.is_empty() {
        own_ids.insert(local_id.to_lowercase());
    }
    is_self_peer(peer, &own_ids, &local_ips(true))
}

/// The devices that answered a search, and when. The file keeps all that were ever there, for waking them
/// and for the names of the favorites, but the list on the screen has only these.
static HERE: Mutex<Option<HashMap<String, Instant>>> = Mutex::new(None);
/// A few searches in a row. One lost packet does not make a device disappear.
const GONE: Duration = Duration::from_secs(20);

fn seen_now(id: &str) {
    HERE.lock().unwrap().get_or_insert_with(Default::default).insert(id.to_lowercase(), Instant::now());
}

pub fn is_here(id: &str) -> bool {
    HERE.lock().unwrap().as_ref().map_or(false, |h| h.contains_key(&id.to_lowercase()))
}

/// After a search, and not during one, where the answers still come in. Returns whether one is gone.
pub fn forget_gone() -> bool {
    forget_older_than(GONE)
}

fn forget_older_than(age: Duration) -> bool {
    let mut here = HERE.lock().unwrap();
    let Some(here) = here.as_mut() else { return false };
    let before = here.len();
    here.retain(|_, at| at.elapsed() < age);
    here.len() != before
}

fn shares_lan_endpoint(a: &config::DiscoveryPeer, b: &config::DiscoveryPeer) -> bool {
    for (ip, mac) in &a.ip_mac {
        if let Ok(parsed) = ip.parse::<IpAddr>() {
            if !parsed.is_loopback() && b.ip_mac.contains_key(ip) {
                return true;
            }
        }
        let mac_norm = mac.trim().to_ascii_lowercase();
        if !mac_norm.is_empty() && mac_norm != "00:00:00:00:00:00" {
            if b.ip_mac
                .values()
                .any(|m| m.trim().eq_ignore_ascii_case(&mac_norm))
            {
                return true;
            }
        }
    }
    false
}

#[cfg(not(target_os = "ios"))]
pub(super) fn start_listening() -> ResultType<()> {
    interfaces();
    let socket = 'free: loop {
        for port in search_ports() {
            match std::net::UdpSocket::bind(SocketAddr::from(([0, 0, 0, 0], port))) {
                Ok(s) => break 'free s,
                Err(e) => log::info!("lan discovery does not get port {port}: {e}"),
            }
        }
        std::thread::sleep(Duration::from_secs(10));
    };
    socket.set_read_timeout(Some(std::time::Duration::from_millis(1000)))?;
    log::info!("lan discovery listener started");
    loop {
        let mut buf = [0; 2048];
        if let Ok((len, addr)) = socket.recv_from(&mut buf) {
            if let Ok(msg_in) = Message::parse_from_bytes(&buf[0..len]) {
                match msg_in.union {
                    Some(rendezvous_message::Union::PeerDiscovery(p)) => {
                        // Only another copy of this app gets an answer. The option turns it off.
                        let Some(network_key) = crate::network_key::own() else {
                            continue;
                        };
                        if p.cmd == "ping"
                            && network_key.check_stamp(&p.misc, "ping", &p.id)
                            && config::option2bool(
                                "enable-lan-discovery",
                                &Config::get_option("enable-lan-discovery"),
                            )
                        {
                            let id = Config::get_id();
                            if p.id.eq_ignore_ascii_case(&id)
                                || is_local_ip(&addr.ip(), &local_ips(true))
                            {
                                continue;
                            }
                            if let Some(self_addr) = get_ipaddr_by_peer(&addr) {
                                let mut msg_out = Message::new();
                                // The system of a phone knows no name. The app does.
                                let mut hostname = crate::common::hostname();
                                // The default hostname is "localhost" which is a bit confusing
                                if hostname == "localhost" {
                                    hostname = String::new();
                                }
                                // Where the engine is reached. Whoever claims a wrong one gains nothing:
                                // the password shows who is who.
                                let node = crate::link::call(serde_json::json!({ "op": "node" }))["node"].as_str().unwrap_or_default().to_owned();
                                let stamp = format!("{} {node}", network_key.stamp("pong", &id));
                                let peer = PeerDiscovery {
                                    misc: stamp,
                                    cmd: "pong".to_owned(),
                                    mac: get_mac(&self_addr),
                                    id,
                                    hostname,
                                    platform: whoami::platform().to_string(),
                                    ..Default::default()
                                };
                                msg_out.set_peer_discovery(peer);
                                socket.send_to(&msg_out.write_to_bytes()?, addr).ok();
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
    }
}

#[tokio::main(flavor = "current_thread")]
pub async fn discover() -> ResultType<()> {
    let Some(network_key) = crate::network_key::for_controller().await else {
        bail!("no network key");
    };
    // The window and the service may be two processes, and the service knows the ID.
    let mut own_ids = HashSet::new();
    let mut id = String::new();
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    if let Ok(Some(v)) = crate::ipc::get_config_async("id", 1_000).await {
        if !v.is_empty() {
            remember_own_id(&v);
            own_ids.insert(v.to_lowercase());
            id = v;
        }
    }
    let local_id = Config::get_id();
    if !local_id.is_empty() {
        own_ids.insert(local_id.to_lowercase());
        if id.is_empty() {
            id = local_id;
        }
    }
    let own_node = crate::link::ask(serde_json::json!({ "op": "node" })).await["node"]
        .as_str()
        .unwrap_or_default()
        .to_owned();
    let own_ips = local_ips(false);
    let sockets = send_query(&network_key, &id)?;
    let (tx, rx) = unbounded_channel();
    let mut all = spawn_wait_responses(
        sockets,
        network_key,
        own_ids.clone(),
        own_node,
        own_ips.clone(),
    );
    tokio::spawn(async move {
        while let Some(mut p) = all.recv().await {
            // For the engine only.
            p.username.clear();
            tx.send(p).ok();
        }
    });
    handle_received_peers(rx, own_ids, own_ips).await?;

    log::info!("discover ping done");
    Ok(())
}

/// Tells the engine who is on this network, so that a device is found without the internet too.
#[tokio::main(flavor = "current_thread")]
pub async fn meet_neighbours() -> ResultType<()> {
    let Some(network_key) = crate::network_key::own() else {
        bail!("no network key");
    };
    let id = Config::get_id();
    let mut own_ids = HashSet::new();
    if !id.is_empty() {
        own_ids.insert(id.to_lowercase());
    }
    let own_node = crate::link::call(serde_json::json!({ "op": "node" }))["node"]
        .as_str()
        .unwrap_or_default()
        .to_owned();
    let own_ips = local_ips(false);
    let mut rx = spawn_wait_responses(
        send_query(&network_key, &id)?,
        network_key,
        own_ids,
        own_node,
        own_ips,
    );
    let mut met = HashSet::new();
    while let Some(peer) = rx.recv().await {
        if met.insert(peer.id.clone()) {
            let addrs: Vec<String> =
                peer.ip_mac.keys().map(|ip| format!("{ip}:{}", crate::link::PORT)).collect();
            let macs: Vec<String> = peer
                .ip_mac
                .values()
                .filter(|m| !m.is_empty() && m.as_str() != "00:00:00:00:00:00")
                .cloned()
                .collect();
            crate::link::call(serde_json::json!({
                "op": "meet", "id": peer.id, "node": peer.username, "name": peer.hostname, "os": peer.platform, "addrs": addrs, "macs": macs,
            }));
        }
    }
    Ok(())
}

pub fn send_wol(id: String) {
    let interfaces = interfaces_now();
    for peer in &config::LanPeers::load().peers {
        if peer.id == id {
            for (_, mac) in peer.ip_mac.iter() {
                if let Ok(mac_addr) = mac.parse() {
                    for interface in &interfaces {
                        for ipv4 in &interface.ipv4 {
                            // remove below mask check to avoid unexpected bug
                            // if (u32::from(ipv4.addr) & u32::from(ipv4.netmask)) == (u32::from(peer_ip) & u32::from(ipv4.netmask))
                            log::info!("Send wol to {mac_addr} of {}", ipv4.addr);
                            allow_err!(wol::send_wol(mac_addr, None, Some(IpAddr::V4(ipv4.addr))));
                        }
                    }
                }
            }
            break;
        }
    }
}

/// Hardware addresses that the account server needs to wake this device later.
#[cfg(not(any(target_os = "android", target_os = "ios")))]
pub fn local_macs() -> Vec<String> {
    let interfaces: Vec<_> = interfaces()
        .into_iter()
        .filter(|i| i.ipv4.iter().any(|ip| !ip.addr.is_loopback()))
        .collect();
    // Virtual adapters have no gateway; use them only when nothing better exists.
    let has_gateway = interfaces.iter().any(|i| i.gateway.is_some());
    let mut macs: Vec<String> = interfaces
        .iter()
        .filter(|i| !has_gateway || i.gateway.is_some())
        .filter_map(|i| i.mac_addr.as_ref().map(|m| m.address()))
        .filter(|m| m != "00:00:00:00:00:00")
        .collect();
    macs.dedup();
    macs
}

/// The range of the rooms of the LAN bridge, see `link/src/room.rs`.
fn is_room(ip: Ipv4Addr) -> bool {
    ip.octets()[..2] == [10, 201]
}

fn is_real_lan_ipv4(ip: Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    ip.is_private()
        && !ip.is_loopback()
        && !ip.is_link_local()
        && !is_room(ip)
        && !(a == 100 && (64..128).contains(&b))
}

/// Real local IPv4 networks (Wi-Fi / Ethernet) as `ip/prefix` strings, excluding cellular,
/// VPNs, CGNAT, and Byte Connect virtual LAN rooms.
pub fn local_lan_nets() -> Option<Vec<String>> {
    let mut nets: Vec<String> = Vec::new();
    #[cfg(target_os = "android")]
    {
        for (name, ip, prefix) in own_networks() {
            if prefix <= 28
                && !["rmnet", "ccmni", "v4-", "clat", "pdp", "wwan", "tun", "wg", "ppp"]
                    .iter()
                    .any(|p| name.starts_with(p))
                && is_real_lan_ipv4(ip)
            {
                nets.push(format!("{ip}/{prefix}"));
            }
        }
        nets.sort();
        nets.dedup();
        return Some(nets);
    }
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    {
        let list = interfaces();
        if list.is_empty() {
            return None;
        }
        for iface in list {
            let label = iface.friendly_name.as_deref().unwrap_or(&iface.name);
            let lower = label.to_ascii_lowercase();
            let raw_lower = iface.name.to_ascii_lowercase();
            if ["byteconnect", "tailscale", "wireguard", "wintun", "zerotier"]
                .iter()
                .any(|p| lower.contains(p) || raw_lower.contains(p))
                || ["lo", "tun", "wg", "ppp", "utun"]
                    .iter()
                    .any(|p| raw_lower.starts_with(p))
            {
                continue;
            }
            for v4 in iface.ipv4 {
                if v4.prefix_len <= 30 && is_real_lan_ipv4(v4.addr) {
                    nets.push(format!("{}/{}", v4.addr, v4.prefix_len));
                }
            }
        }
        nets.sort();
        nets.dedup();
        return Some(nets);
    }
    #[cfg(target_os = "ios")]
    {
        let _ = nets;
        None
    }
}

/// Whether an address is on the very network that this device is on, and not behind a VPN or a room.
/// There a plain connection is the shortest way. Everywhere else the engine knows the best one.
pub fn is_next_door(to: SocketAddr) -> bool {
    let SocketAddr::V4(to) = to else { return false };
    let own = UdpSocket::bind("0.0.0.0:0").and_then(|s| s.connect(to).and_then(|_| s.local_addr()));
    let (Ok(SocketAddr::V4(own)), [a, b, ..]) = (own, to.ip().octets()) else { return false };
    own.ip().octets()[..3] == to.ip().octets()[..3] && !is_room(*to.ip()) && !(a == 100 && (64..128).contains(&b))
}

/// Addresses where this device accepts direct connections. A controller on the same network
/// remembers them.
pub fn direct_addrs(port: i32) -> Vec<String> {
    let mut ips: Vec<Ipv4Addr> = Vec::new();
    // The address used towards the internet and towards a VPN such as Tailscale. Nothing is sent.
    // This also works on Android, where an app may not list the interfaces.
    for to in ["8.8.8.8:9", "100.100.100.100:9"] {
        if let Ok(socket) = UdpSocket::bind("0.0.0.0:0") {
            if socket.connect(to).is_ok() {
                if let Ok(SocketAddr::V4(a)) = socket.local_addr() {
                    ips.push(*a.ip());
                }
            }
        }
    }
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    for i in interfaces() {
        ips.extend(i.ipv4.iter().map(|x| x.addr));
    }
    let mut seen = HashSet::new();
    ips.into_iter()
        .filter(|ip| !ip.is_loopback() && !ip.is_link_local() && !is_room(*ip))
        .filter(|ip| crate::network_key::is_private_address(IpAddr::V4(*ip)))
        .filter(|ip| seen.insert(*ip))
        .take(6)
        .map(|ip| format!("{ip}:{port}"))
        .collect()
}

/// Broadcasts magic packets on every local network, on request of the account server.
#[cfg(not(target_os = "ios"))]
pub fn send_wol_to_macs(macs: &[String]) {
    let interfaces = interfaces_now();
    for mac in macs {
        let Ok(mac_addr) = mac.parse() else {
            log::warn!("Ignoring invalid wake address");
            continue;
        };
        for ipv4 in interfaces.iter().flat_map(|i| i.ipv4.iter()) {
            if !ipv4.addr.is_loopback() {
                allow_err!(wol::send_wol(mac_addr, None, Some(IpAddr::V4(ipv4.addr))));
            }
        }
    }
    log::info!("Sent wake packets for {} address(es)", macs.len());
}

#[inline]
fn search_ports() -> [u16; 2] {
    // An ad blocker on the phone was seen to keep the first one for good.
    [config::LAN_DISCOVERY_PORT as u16, config::LAN_DISCOVERY_PORT as u16 + 2]
}

fn get_mac(_ip: &IpAddr) -> String {
    #[cfg(not(target_os = "ios"))]
    if let Ok(mac) = get_mac_by_ip(_ip) {
        mac.to_string()
    } else {
        "".to_owned()
    }
    #[cfg(target_os = "ios")]
    "".to_owned()
}

#[cfg(not(target_os = "ios"))]
fn get_mac_by_ip(ip: &IpAddr) -> ResultType<String> {
    for interface in interfaces() {
        match ip {
            IpAddr::V4(local_ipv4) => {
                if interface.ipv4.iter().any(|x| x.addr == *local_ipv4) {
                    if let Some(mac_addr) = interface.mac_addr {
                        return Ok(mac_addr.address());
                    }
                }
            }
            IpAddr::V6(local_ipv6) => {
                if interface.ipv6.iter().any(|x| x.addr == *local_ipv6) {
                    if let Some(mac_addr) = interface.mac_addr {
                        return Ok(mac_addr.address());
                    }
                }
            }
        }
    }
    bail!("No interface found for ip: {:?}", ip);
}

// Mainly from https://github.com/shellrow/default-net/blob/cf7ca24e7e6e8e566ed32346c9cfddab3f47e2d6/src/interface/shared.rs#L4
fn get_ipaddr_by_peer<A: ToSocketAddrs>(peer: A) -> Option<IpAddr> {
    let socket = match UdpSocket::bind("0.0.0.0:0") {
        Ok(s) => s,
        Err(_) => return None,
    };

    match socket.connect(peer) {
        Ok(()) => (),
        Err(_) => return None,
    };

    match socket.local_addr() {
        Ok(addr) => return Some(addr.ip()),
        Err(_) => return None,
    };
}

/// A socket for every network card, and the address under which its whole network can be called.
fn create_broadcast_sockets() -> Vec<(UdpSocket, Ipv4Addr)> {
    #[cfg(target_os = "android")]
    let mut from: Vec<_> = own_networks()
        .into_iter()
        // Nobody of the home is on the mobile line.
        .filter(|(name, _, prefix)| *prefix <= 28 && !["rmnet", "ccmni", "v4-"].iter().any(|n| name.starts_with(n)))
        .map(|(_, a, prefix)| (a, Ipv4Addr::from(u32::from(a) | (u32::MAX >> prefix))))
        .collect();
    // `default_net` causes undefined symbols on the iOS simulator.
    #[cfg(target_os = "ios")]
    let mut from = Vec::new();
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let mut from: Vec<_> =
        interfaces().iter().flat_map(|i| i.ipv4.iter().map(|a| (a.addr, Ipv4Addr::BROADCAST))).collect();
    // A VPN app on the phone would swallow this one, and then keep the port that this app listens on.
    if from.is_empty() || !cfg!(target_os = "android") {
        from.push((Ipv4Addr::UNSPECIFIED, Ipv4Addr::BROADCAST));
    }
    let mut sockets = Vec::new();
    for (addr, all) in from {
        // removing v4_addr.is_private() check, https://github.com/rustdesk/rustdesk/issues/4663
        if let Ok(s) = UdpSocket::bind(SocketAddr::from((addr, 0))) {
            if s.set_broadcast(true).is_ok() {
                sockets.push((s, all));
            }
        }
    }
    sockets
}

/// The addresses of the phone, without those of VPN apps.
#[cfg(target_os = "android")]
pub fn own_networks() -> Vec<(String, Ipv4Addr, u8)> {
    let mut all = Vec::new();
    for i in default_net::get_interfaces() {
        if ["lo", "tun", "dummy", "ppp"].iter().any(|n| i.name.starts_with(n)) {
            continue;
        }
        all.extend(i.ipv4.iter().filter(|a| !a.addr.is_loopback()).map(|a| (i.name.clone(), a.addr, a.prefix_len)));
    }
    all.sort();
    all
}

fn send_query(network_key: &crate::network_key::NetworkKey, id: &str) -> ResultType<Vec<UdpSocket>> {
    let sockets = create_broadcast_sockets();
    if sockets.is_empty() {
        bail!("Found no bindable ipv4 addresses");
    }

    let mut msg_out = Message::new();
    // This device hears itself, and knows its own ID.
    let peer = PeerDiscovery {
        misc: network_key.stamp("ping", id),
        cmd: "ping".to_owned(),
        id: id.to_owned(),
        ..Default::default()
    };
    msg_out.set_peer_discovery(peer);
    let out = msg_out.write_to_bytes()?;
    for (socket, all) in &sockets {
        for port in search_ports() {
            allow_err!(socket.send_to(&out, SocketAddr::from((*all, port))));
        }
    }
    log::info!("discover ping sent");
    Ok(sockets.into_iter().map(|s| s.0).collect())
}

fn wait_response(
    socket: UdpSocket,
    timeout: Option<std::time::Duration>,
    tx: UnboundedSender<config::DiscoveryPeer>,
    network_key: crate::network_key::NetworkKey,
    own_ids: HashSet<String>,
    own_node: String,
    own_ips: HashSet<IpAddr>,
) -> ResultType<()> {
    let started = Instant::now();
    let mut last_recv_time = started;

    socket.set_read_timeout(timeout)?;
    // Whoever keeps sending something else does not keep this open.
    while started.elapsed() < Duration::from_secs(8) {
        let mut buf = [0; 2048];
        if let Ok((len, addr)) = socket.recv_from(&mut buf) {
            if let Ok(msg_in) = Message::parse_from_bytes(&buf[0..len]) {
                match msg_in.union {
                    Some(rendezvous_message::Union::PeerDiscovery(p)) => {
                        last_recv_time = Instant::now();
                        let (stamp, node) = p.misc.split_once(' ').unwrap_or((&p.misc, ""));
                        if p.cmd == "pong" && network_key.check_stamp(stamp, "pong", &p.id) {
                            if !crate::common::is_valid_untrusted_peer_id(&p.id) {
                                log::warn!(
                                    "Ignoring LAN discovery response from {} with invalid peer id",
                                    addr
                                );
                                continue;
                            }

                            let is_self = is_local_ip(&addr.ip(), &own_ips)
                                || own_ids.contains(&p.id.to_lowercase())
                                || (!own_node.is_empty() && !node.is_empty() && node == own_node);
                            if !is_self {
                                allow_err!(tx.send(config::DiscoveryPeer {
                                    id: p.id.clone(),
                                    ip_mac: HashMap::from([
                                        (addr.ip().to_string(), p.mac.clone(),)
                                    ]),
                                    // The public key of the engine there travels in this field.
                                    username: node.to_owned(),
                                    hostname: p.hostname.clone(),
                                    platform: p.platform.clone(),
                                    online: true,
                                }));
                            }
                        }
                    }
                    _ => {}
                }
            }
        }
        if last_recv_time.elapsed().as_millis() > 3_000 {
            break;
        }
    }
    Ok(())
}

fn spawn_wait_responses(
    sockets: Vec<UdpSocket>,
    network_key: crate::network_key::NetworkKey,
    own_ids: HashSet<String>,
    own_node: String,
    own_ips: HashSet<IpAddr>,
) -> UnboundedReceiver<config::DiscoveryPeer> {
    let (tx, rx) = unbounded_channel::<_>();
    for socket in sockets {
        let tx_clone = tx.clone();
        let (network_key, own_ids, own_node, own_ips) = (
            network_key.clone(),
            own_ids.clone(),
            own_node.clone(),
            own_ips.clone(),
        );
        std::thread::spawn(move || {
            allow_err!(wait_response(
                socket,
                Some(std::time::Duration::from_millis(10)),
                tx_clone,
                network_key,
                own_ids,
                own_node,
                own_ips,
            ));
        });
    }
    rx
}

fn merge_discovered_peer(
    peers: &mut Vec<config::DiscoveryPeer>,
    response_set: &mut HashSet<String>,
    mut peer: config::DiscoveryPeer,
) {
    let key = peer.id.to_lowercase();
    let in_response_set = !response_set.insert(key);
    if let Some(pos) = peers
        .iter()
        .position(|x| x.id.eq_ignore_ascii_case(&peer.id) && x.username == peer.username)
    {
        let peer1 = peers.remove(pos);
        if in_response_set {
            peer.ip_mac.extend(peer1.ip_mac);
            peer.online = true;
        }
    }
    // Drop stale entries from a device that changed its ID on the same LAN address or MAC.
    peers.retain(|x| {
        response_set.contains(&x.id.to_lowercase()) || !shares_lan_endpoint(x, &peer)
    });
    peers.insert(0, peer);
}

async fn handle_received_peers(
    mut rx: UnboundedReceiver<config::DiscoveryPeer>,
    own_ids: HashSet<String>,
    own_ips: HashSet<IpAddr>,
) -> ResultType<()> {
    let mut peers = config::LanPeers::load().peers;
    peers.retain(|peer| !is_self_peer(peer, &own_ids, &own_ips));
    peers.iter_mut().for_each(|peer| {
        peer.online = false;
    });

    let mut response_set = HashSet::new();
    let mut last_write_time: Option<Instant> = None;
    loop {
        tokio::select! {
            data = rx.recv() => match data {
                Some(peer) => {
                    seen_now(&peer.id);
                    merge_discovered_peer(&mut peers, &mut response_set, peer);
                    if last_write_time.map(|t| t.elapsed().as_millis() > 300).unwrap_or(true)  {
                        config::LanPeers::store(&peers);
                        #[cfg(feature = "flutter")]
                        crate::flutter_ffi::main_load_lan_peers();
                        last_write_time = Some(Instant::now());
                    }
                }
                None => {
                    break
                }
            }
        }
    }

    config::LanPeers::store(&peers);
    #[cfg(feature = "flutter")]
    crate::flutter_ffi::main_load_lan_peers();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_own_network_is_next_door() {
        let at = |ip: [u8; 4]| is_next_door(SocketAddr::from((ip, 21288)));
        let own = UdpSocket::bind("0.0.0.0:0").and_then(|s| s.connect("8.8.8.8:9").and_then(|_| s.local_addr()));
        if let Ok(SocketAddr::V4(own)) = own {
            let [a, b, c, _] = own.ip().octets();
            assert_eq!(at([a, b, c, 77]), !is_room(*own.ip()) && a != 100);
        }
        // The internet, a room of the LAN bridge, and Tailscale.
        for far in [[8, 8, 8, 8], [10, 201, 7, 2], [100, 64, 0, 7]] {
            assert!(!at(far), "{far:?}");
        }
        assert!(direct_addrs(1).iter().all(|a| !a.starts_with("10.201.")));
    }

    #[test]
    fn filters_self_and_replaces_old_id_on_same_lan_ip() {
        let own_ids = HashSet::from(["my-pc".to_owned()]);
        let own_ips = HashSet::from([
            IpAddr::V4(Ipv4Addr::LOCALHOST),
            IpAddr::V4(Ipv4Addr::new(192, 168, 1, 2)),
        ]);

        let self_by_id = config::DiscoveryPeer {
            id: "My-PC".to_owned(),
            ip_mac: HashMap::from([("192.168.1.9".to_owned(), "".to_owned())]),
            ..Default::default()
        };
        let self_by_ip = config::DiscoveryPeer {
            id: "222333444".to_owned(),
            ip_mac: HashMap::from([("192.168.1.2".to_owned(), "".to_owned())]),
            ..Default::default()
        };
        let old_phone = config::DiscoveryPeer {
            id: "1222333444".to_owned(),
            hostname: "Old Phone".to_owned(),
            ip_mac: HashMap::from([("192.168.1.3".to_owned(), "".to_owned())]),
            online: false,
            ..Default::default()
        };
        let other_pc = config::DiscoveryPeer {
            id: "999111222".to_owned(),
            hostname: "Other PC".to_owned(),
            ip_mac: HashMap::from([("192.168.1.50".to_owned(), "".to_owned())]),
            online: false,
            ..Default::default()
        };

        let mut peers = vec![self_by_id, self_by_ip, old_phone, other_pc];
        peers.retain(|p| !is_self_peer(p, &own_ids, &own_ips));
        assert_eq!(peers.len(), 2);

        let mut response_set = HashSet::new();
        merge_discovered_peer(
            &mut peers,
            &mut response_set,
            config::DiscoveryPeer {
                id: "my-phone".to_owned(),
                hostname: "my-phone".to_owned(),
                ip_mac: HashMap::from([("192.168.1.3".to_owned(), "".to_owned())]),
                online: true,
                ..Default::default()
            },
        );
        merge_discovered_peer(
            &mut peers,
            &mut response_set,
            config::DiscoveryPeer {
                id: "my-phone".to_owned(),
                hostname: "my-phone".to_owned(),
                ip_mac: HashMap::from([("10.201.5.2".to_owned(), "".to_owned())]),
                online: true,
                ..Default::default()
            },
        );

        let ids: Vec<&str> = peers.iter().map(|p| p.id.as_str()).collect();
        assert_eq!(ids, vec!["my-phone", "999111222"]);
        assert!(peers[0].ip_mac.contains_key("192.168.1.3"));
        assert!(peers[0].ip_mac.contains_key("10.201.5.2"));
    }

    #[test]
    fn a_device_that_does_not_answer_any_more_leaves_the_list() {
        assert!(!is_here("was-here-once"));
        seen_now("Tablet-1");
        assert!(is_here("tablet-1") && !forget_older_than(Duration::from_secs(60)) && is_here("TABLET-1"));
        std::thread::sleep(Duration::from_millis(30));
        seen_now("phone-1");
        assert!(forget_older_than(Duration::from_millis(20)));
        assert!(!is_here("tablet-1") && is_here("phone-1"));
    }

    #[test]
    fn get_lan_peers_does_not_panic_inside_tokio_runtime() {
        remember_own_id("My-PC");
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async {
            let _ = crate::ui_interface::get_lan_peers();
        });
    }
}
