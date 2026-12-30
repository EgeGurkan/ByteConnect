//! The room network of Byte Connect: the devices of a room see each other as if they were on one
//! local network. A device can be in several rooms at once: each is a network of its own, and all of
//! them share one virtual adapter. EasyTier carries the packets, directly between two devices where that works and
//! through the tunnels between the devices where it does not. No server takes part.
use anyhow::{anyhow, Context, Result};
use base64::{engine::general_purpose::STANDARD, Engine};
use easytier::{
    common::config::{ConfigLoader, NetworkIdentity, PeerConfig, TomlConfigLoader},
    instance::factory::{native_instance_manager_with_runtime, NativeInstanceManager},
    proto::{
        acl::{Acl, AclV1, Action, Chain, ChainType, Protocol, Rule},
        api::manage::NetworkInstanceRunningInfo,
        common::SecureModeConfig,
    },
};
use easytier_core::instance::manager::ConfigFileControl;
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    net::Ipv4Addr,
    sync::{Mutex, OnceLock},
    time::Duration,
};
use uuid::Uuid;

#[cfg(target_os = "android")]
mod android;
#[cfg(windows)]
pub mod account;
#[cfg(windows)]
pub mod multi;

/// The name of the virtual adapter in Windows. The rooms share it, because they use the same name.
const ADAPTER: &str = "ByteConnectLAN";
/// Where a device asks for its own public address, which two devices behind modems need to find a
/// direct way to each other. Nothing else is sent there.
const STUN: [&str; 2] = ["stun.cloudflare.com:3478", "stun.l.google.com:19302"];

#[derive(Deserialize)]
pub struct Settings {
    /// Each room is a network of its own. Name and secret are random and change when a member is
    /// taken out.
    pub network: String,
    pub secret: String,
    /// `10.201.3.2/24`, or nothing on the server, which only connects the others.
    #[serde(default)]
    pub ip: String,
    #[serde(default)]
    pub name: String,
    /// TCP and UDP.
    pub port: u16,
    /// `host:port` of the devices of the room on the home network, and `tcp:127.0.0.1:port` for the
    /// tunnels that lead to them from anywhere.
    #[serde(default)]
    pub peers: Vec<String>,
    /// Takes part without an adapter, so nothing on this device uses the network. For tests.
    #[serde(default)]
    pub no_adapter: bool,
    /// On the server: the networks that it connects. It cannot read them.
    #[serde(default)]
    pub relay_for: Vec<String>,
}

impl Settings {
    /// Changes when the network has to start again. Whoever comes later finds the way in by itself,
    /// so a new member interrupts nothing.
    fn id(&self) -> String {
        format!("{} {} {} {}", self.network, self.secret, self.ip, self.port)
    }

    pub fn has_adapter(&self) -> bool {
        !self.ip.is_empty() && !self.no_adapter
    }
}

#[derive(Deserialize)]
pub struct Rooms {
    pub rooms: Vec<Settings>,
}

struct Running {
    id: String,
    ip: String,
    instance: Result<Uuid, String>,
}

static RUNNING: Mutex<Vec<Running>> = Mutex::new(vec![]);

#[derive(Serialize, Default, Debug)]
pub struct Node {
    pub ip: String,
    pub name: String,
    /// Not over a third device.
    pub direct: bool,
    /// Through a tunnel of the app, which knows itself how it gets there.
    pub tunnel: bool,
    pub ms: u32,
}

#[derive(Serialize, Default, Debug)]
pub struct Status {
    /// At least one room.
    pub running: bool,
    /// Only while none runs.
    pub error: String,
    /// Cumulative bytes sent and received across all room tunnels.
    pub bytes: u64,
    pub rooms: Vec<RoomStatus>,
}

#[derive(Serialize, Default, Debug)]
pub struct RoomStatus {
    pub running: bool,
    pub ip: String,
    /// How many other devices and servers answer.
    pub links: usize,
    pub bytes: u64,
    pub nodes: Vec<Node>,
    pub error: String,
}

pub fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("runtime")
    })
}

pub fn manager() -> &'static NativeInstanceManager {
    static M: OnceLock<NativeInstanceManager> = OnceLock::new();
    M.get_or_init(|| native_instance_manager_with_runtime(runtime().handle().clone()))
}

/// The identity of this run. Whether a device belongs here is decided by the secret.
fn own_keys() -> SecureModeConfig {
    let private = x25519_dalek::StaticSecret::random_from_rng(rand::rngs::OsRng);
    let public = x25519_dalek::PublicKey::from(&private);
    SecureModeConfig {
        enabled: true,
        local_private_key: Some(STANDARD.encode(private.as_bytes())),
        local_public_key: Some(STANDARD.encode(public.as_bytes())),
    }
}

/// Lets in only what comes from the addresses of the same room.
fn only_from(room: String) -> Acl {
    let chain = Chain {
        name: "room".into(),
        chain_type: ChainType::Inbound as i32,
        enabled: true,
        default_action: Action::Drop as i32,
        rules: vec![Rule {
            name: "room".into(),
            priority: 100,
            enabled: true,
            protocol: Protocol::Any as i32,
            source_ips: vec![room],
            action: Action::Allow as i32,
            ..Default::default()
        }],
        ..Default::default()
    };
    Acl { acl_v1: Some(AclV1 { chains: vec![chain], ..Default::default() }) }
}

/// The range of the room that `ip/24` belongs to. Only private ranges of this size count.
fn room_of(ip: &str) -> Result<(Ipv4Addr, String)> {
    let (addr, len) = ip.split_once('/').context("address without a range")?;
    let addr: Ipv4Addr = addr.parse()?;
    let [a, b, c, d] = addr.octets();
    if len != "24" || a != 10 || d == 0 || d == 255 {
        return Err(anyhow!("not an address of a room: {ip}"));
    }
    Ok((addr, format!("{a}.{b}.{c}.0/24")))
}

pub fn build(s: &Settings) -> Result<TomlConfigLoader> {
    if s.secret.len() < 32 || s.network.len() < 8 {
        return Err(anyhow!("the secret or the name of the network is too short"));
    }
    let c = TomlConfigLoader::default();
    c.set_inst_name(s.network.clone());
    c.set_hostname(Some(s.name.chars().take(60).collect()));
    c.set_network_identity(NetworkIdentity::new(s.network.clone(), s.secret.clone()));
    c.set_secure_mode(Some(own_keys()));
    c.set_listeners(vec![
        format!("tcp://0.0.0.0:{}", s.port).parse()?,
        format!("udp://0.0.0.0:{}", s.port).parse()?,
    ]);
    let peers = s.peers.iter().flat_map(|p| match p.strip_prefix("tcp:") {
        Some(p) => vec![format!("tcp://{p}")],
        None => vec![format!("udp://{p}"), format!("tcp://{p}")],
    });
    c.set_peers(
        peers
            .filter_map(|p| p.parse().ok())
            .map(|uri| PeerConfig { uri, peer_public_key: None })
            .collect(),
    );
    let mut f = c.get_flags();
    // A device takes part in its own room only. The server also connects the rooms that exist, but
    // no networks that strangers make up. The names are random, so nobody guesses one.
    f.private_mode = s.relay_for.is_empty();
    f.relay_network_whitelist = s.relay_for.join(" ");
    // Bound to the network card, it could not enter the tunnels, which begin on this device.
    f.bind_device = false;
    // No holes in the modem that stay open.
    f.disable_upnp = true;
    f.enable_exit_node = false;
    // Games look for each other with broadcasts, which Windows sends to one network only.
    f.enable_udp_broadcast_relay = true;
    f.enable_ipv6 = true;
    f.dev_name = ADAPTER.into();
    f.no_tun = s.ip.is_empty() || s.no_adapter;
    c.set_flags(f);
    c.set_stun_servers_v6(Some(vec![]));
    c.set_tcp_stun_servers(Some(vec![]));
    if s.ip.is_empty() {
        c.set_stun_servers(Some(vec![]));
    } else {
        let (_, room) = room_of(&s.ip)?;
        c.set_ipv4(Some(s.ip.parse()?));
        c.set_acl(Some(only_from(room)));
        c.set_stun_servers(Some(STUN.iter().map(|s| s.to_string()).collect()));
    }
    Ok(c)
}

/// Starts the rooms that are new and ends those that are gone. The others go on without a break.
pub fn set(rooms: &[Settings]) {
    let mut running = RUNNING.lock().unwrap();
    let (stay, gone): (Vec<_>, Vec<_>) = std::mem::take(&mut *running).into_iter().partition(|r| r.instance.is_ok() && rooms.iter().any(|s| s.id() == r.id));
    *running = stay;
    let gone: Vec<Uuid> = gone.into_iter().filter_map(|r| r.instance.ok()).collect();
    if !gone.is_empty() {
        delete(gone);
        // Its addresses are free again a moment later.
        std::thread::sleep(Duration::from_millis(500));
    }
    for s in rooms {
        if running.iter().all(|r| r.id != s.id()) {
            let instance = build(s).and_then(|c| manager().run_network_instance(c, ConfigFileControl::STATIC_CONFIG)).map_err(|e| format!("{e:#}"));
            running.push(Running { id: s.id(), ip: s.ip.split('/').next().unwrap_or_default().into(), instance });
        }
    }
}

/// How many rooms should be there.
pub fn count() -> usize {
    RUNNING.lock().unwrap().iter().filter(|r| r.instance.is_ok()).count()
}

/// The addresses of this device in the rooms that have an adapter.
#[cfg(windows)]
pub fn addresses() -> Vec<Ipv4Addr> {
    RUNNING.lock().unwrap().iter().filter(|r| r.instance.is_ok()).filter_map(|r| r.ip.parse().ok()).collect()
}

/// Whether that is still so, also from a run that ended without putting it back.
#[cfg(windows)]
pub fn is_shared() -> bool {
    use windows_sys::Win32::System::Registry::*;
    let wide = |s: &str| s.encode_utf16().chain([0]).collect::<Vec<u16>>();
    let (key, name) = (wide(r"SOFTWARE\ByteConnect"), wide("Sharing"));
    unsafe { RegGetValueW(HKEY_LOCAL_MACHINE, key.as_ptr(), name.as_ptr(), RRF_RT_REG_SZ, std::ptr::null_mut(), std::ptr::null_mut(), std::ptr::null_mut()) == 0 }
}

/// Lets the rooms at what this computer shares, or puts everything back. Without a password only where
/// the account of this computer has none. See `share.ps1`.
#[cfg(windows)]
pub fn share(on: bool) {
    use std::{io::Write, os::windows::process::CommandExt};
    static NOW: Mutex<(Option<(bool, bool)>, account::Watch)> = Mutex::new((None, account::Watch::new()));
    let mut now = NOW.lock().unwrap();
    let open = on && now.1.is_open();
    if now.0.replace((on, open)) == Some((on, open)) {
        return;
    }
    let system = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    let shell = std::process::Command::new(format!(r"{system}\System32\WindowsPowerShell\v1.0\powershell.exe"))
        .args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", "-"])
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .creation_flags(0x0800_0000)
        .spawn();
    if let Ok(mut c) = shell {
        // Read from its input, an empty line ends a command. The whole script goes in as one.
        let script: Vec<&str> = include_str!("share.ps1").lines().filter(|l| !l.trim().is_empty()).collect();
        let text = format!("$On = ${on}; $Open = ${open}; & {{\n{}\n}}\n\nexit\n", script.join("\n"));
        c.stdin.take().map(|mut i| i.write_all(text.as_bytes()));
        c.wait().ok();
    }
}

/// Gives the adapter the highest priority, before other LAN programs, and sends multicast there.
/// Games such as Minecraft announce themselves that way, and Windows gives it to one adapter only.
/// The internet keeps its own way, because the adapter has no route to it. Returns whether it is done.
#[cfg(windows)]
pub fn prefer_adapter() -> bool {
    use windows_sys::Win32::{NetworkManagement::IpHelper::*, Networking::WinSock::AF_INET};
    let alias: Vec<u16> = ADAPTER.encode_utf16().chain([0]).collect();
    unsafe {
        let mut row: MIB_IPINTERFACE_ROW = std::mem::zeroed();
        InitializeIpInterfaceEntry(&mut row);
        row.Family = AF_INET;
        if ConvertInterfaceAliasToLuid(alias.as_ptr(), &mut row.InterfaceLuid) != 0 || GetIpInterfaceEntry(&mut row) != 0 {
            return false;
        }
        // Done already. The adapter is new after all rooms were off.
        // Others take 1. An old game uses the first adapter that it is told.
        if row.UseAutomaticMetric == false && row.Metric == 0 {
            return true;
        }
        row.UseAutomaticMetric = false;
        row.Metric = 0;
        // Windows refuses the row with the value that it just gave.
        row.SitePrefixLength = 0;
        if SetIpInterfaceEntry(&mut row) != 0 {
            return false;
        }
        // It disappears with the adapter.
        let mut route: MIB_IPFORWARD_ROW2 = std::mem::zeroed();
        InitializeIpForwardEntry(&mut route);
        route.InterfaceLuid = row.InterfaceLuid;
        route.DestinationPrefix.Prefix.si_family = AF_INET;
        route.DestinationPrefix.Prefix.Ipv4.sin_addr.S_un.S_addr = u32::from_ne_bytes([224, 0, 0, 0]);
        route.DestinationPrefix.PrefixLength = 4;
        route.NextHop.si_family = AF_INET;
        route.Metric = 0;
        // Windows made one of its own for the adapter, with a low priority.
        CreateIpForwardEntry2(&route) == 0 || SetIpForwardEntry2(&route) == 0
    }
}

#[cfg(windows)]
fn firewall_rules_disabled() -> bool {
    use windows_sys::Win32::System::Registry::*;
    let wide = |s: &str| s.encode_utf16().chain([0]).collect::<Vec<u16>>();
    let (key, name) = (wide(".ByteConnect"), wide("FIREWALLRULES"));
    let mut buf = [0u16; 8];
    let mut size = (buf.len() * std::mem::size_of::<u16>()) as u32;
    let ok = unsafe {
        RegGetValueW(
            HKEY_CLASSES_ROOT,
            key.as_ptr(),
            name.as_ptr(),
            RRF_RT_REG_SZ,
            std::ptr::null_mut(),
            buf.as_mut_ptr() as *mut _,
            &mut size,
        ) == 0
    };
    if !ok {
        return false;
    }
    let len = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
    let val = String::from_utf16_lossy(&buf[..len]);
    matches!(val.trim(), "0" | "N" | "n")
}

#[cfg(any(windows, test))]
fn firewall_set_args(name: &str, dir: &str, exe: &str) -> [String; 11] {
    [
        "advfirewall".into(),
        "firewall".into(),
        "set".into(),
        "rule".into(),
        format!("name={name}"),
        format!("dir={dir}"),
        "new".into(),
        "action=allow".into(),
        format!("program={exe}"),
        "profile=any".into(),
        "enable=yes".into(),
    ]
}

#[cfg(any(windows, test))]
fn firewall_add_args(name: &str, dir: &str, exe: &str) -> [String; 10] {
    [
        "advfirewall".into(),
        "firewall".into(),
        "add".into(),
        "rule".into(),
        format!("name={name}"),
        format!("dir={dir}"),
        "action=allow".into(),
        format!("program={exe}"),
        "profile=any".into(),
        "enable=yes".into(),
    ]
}

/// Ensures inbound and outbound Windows Firewall allow rules (Private + Public + Domain) exist
/// for `ByteConnectLan.exe` and its sibling `ByteConnect.exe`.
#[cfg(windows)]
pub fn ensure_firewall() {
    use std::os::windows::process::CommandExt;
    if firewall_rules_disabled() {
        return;
    }
    let Ok(lan_exe) = std::env::current_exe() else {
        return;
    };
    let system = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    let netsh = format!(r"{system}\System32\netsh.exe");
    let run = |args: &[String]| {
        std::process::Command::new(&netsh)
            .args(args)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .creation_flags(0x0800_0000)
            .status()
            .map(|s| s.success())
            .unwrap_or(false)
    };
    let upsert = |rule: &str, exe: &str| {
        for dir in ["in", "out"] {
            if !run(&firewall_set_args(rule, dir, exe)) {
                run(&firewall_add_args(rule, dir, exe));
            }
        }
    };
    if lan_exe.is_file() {
        upsert("ByteConnect LAN", &lan_exe.to_string_lossy());
    }
    let app_exe = lan_exe.with_file_name("ByteConnect.exe");
    if app_exe.is_file() {
        upsert("ByteConnect Service", &app_exe.to_string_lossy());
    }
}

/// The engine opens the firewall for the room and for this program. Nothing of that stays.
#[cfg(windows)]
pub fn close_firewall() {
    use std::os::windows::process::CommandExt;
    let system = std::env::var("SystemRoot").unwrap_or_else(|_| r"C:\Windows".into());
    let program = std::env::current_exe().map(|p| p.display().to_string()).unwrap_or_default();
    let mut names = vec![];
    for way in ["Inbound", "Outbound"] {
        names.push(format!("EasyTier {program} ({way})"));
        for protocol in ["TCP", "UDP", "ICMP", "ALL"] {
            names.push(format!("EasyTier {ADAPTER} - {protocol} Protocol ({way})"));
        }
    }
    let all: Vec<_> = names
        .iter()
        .filter_map(|n| {
            std::process::Command::new(format!(r"{system}\System32\netsh.exe"))
                .args(["advfirewall", "firewall", "delete", "rule", &format!("name={n}")])
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .creation_flags(0x0800_0000)
                .spawn()
                .ok()
        })
        .collect();
    for mut c in all {
        c.wait().ok();
    }
}

/// What happened so far, for finding a fault. The app never asks for it.
pub fn events() -> Vec<String> {
    let infos = manager().collect_network_infos_sync().unwrap_or_default();
    infos.into_values().flat_map(|i| i.events).collect()
}

/// Also takes the virtual adapter and its firewall rules away.
pub fn stop() {
    RUNNING.lock().unwrap().clear();
    delete(manager().instance_ids());
}

fn delete(ids: Vec<Uuid>) {
    runtime().block_on(async {
        let _ = tokio::time::timeout(Duration::from_secs(5), manager().delete_network_instances(ids)).await;
    });
}

pub fn status() -> Status {
    let mut infos = manager().collect_network_infos_sync().unwrap_or_default();
    let running = RUNNING.lock().unwrap();
    let rooms: Vec<RoomStatus> = running
        .iter()
        .map(|r| match &r.instance {
            Ok(id) => infos.remove(id).map(|i| status_of(&r.ip, i)).unwrap_or_else(|| RoomStatus { ip: r.ip.clone(), ..Default::default() }),
            Err(e) => RoomStatus { ip: r.ip.clone(), error: e.clone(), ..Default::default() },
        })
        .collect();
    let running = rooms.iter().any(|r| r.running);
    let error = rooms.iter().map(|r| r.error.clone()).find(|e| !running && !e.is_empty()).unwrap_or_default();
    let bytes = rooms.iter().fold(0u64, |acc, r| acc.saturating_add(r.bytes));
    Status { running, error, bytes, rooms }
}

fn status_of(ip: &str, info: NetworkInstanceRunningInfo) -> RoomStatus {
    let bytes: u64 = info
        .peers
        .iter()
        .flat_map(|p| p.conns.iter())
        .filter_map(|c| c.stats.as_ref())
        .fold(0u64, |acc, s| acc.saturating_add(s.rx_bytes).saturating_add(s.tx_bytes));
    let own: Option<Ipv4Addr> = ip.parse().ok();
    // The quickest connection is the one that is used.
    let best: HashMap<u32, (u32, bool)> = info
        .peers
        .iter()
        .filter_map(|p| {
            let (us, c) = p.conns.iter().filter_map(|c| Some((c.stats.as_ref()?.latency_us, c))).min_by_key(|(us, _)| *us)?;
            let from = c.tunnel.as_ref().and_then(|t| t.remote_addr.as_ref()).map(|a| a.url.as_str()).unwrap_or_default();
            Some((p.peer_id, ((us as u32).div_ceil(1000), from.contains("//127.0.0.1:"))))
        })
        .collect();
    let same_room = |o: &Ipv4Addr| own.map_or(false, |i| i.octets()[..3] == o.octets()[..3]);
    let nodes = info
        .routes
        .iter()
        .filter_map(|r| {
            let a = Ipv4Addr::from(r.ipv4_addr.as_ref()?.address?.addr);
            let direct = r.cost == 1;
            let best = best.get(&r.peer_id).copied().filter(|_| direct);
            same_room(&a).then(|| Node {
                ip: a.to_string(),
                name: r.hostname.clone(),
                direct,
                tunnel: best.map_or(false, |b| b.1),
                ms: best.map_or(r.path_latency.max(0) as u32, |b| b.0),
            })
        })
        .collect();
    let tun_error = info.events.iter().rev().find(|e| e.contains("TunDeviceError")).cloned();
    RoomStatus {
        running: info.running,
        ip: ip.into(),
        links: info.routes.len(),
        bytes,
        nodes,
        error: info.error_msg.or(tun_error).unwrap_or_default(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn settings(ip: &str) -> Settings {
        Settings { network: "bc-0123456789".into(), relay_for: vec![], secret: "s".repeat(64), ip: ip.into(), name: "pc".into(), port: 21290, peers: vec!["192.168.1.2:21220".into()], no_adapter: false }
    }

    #[test]
    fn strangers_get_no_relay_and_other_rooms_no_access() {
        let c = build(&settings("10.201.3.2/24")).unwrap();
        let f = c.get_flags();
        assert!(f.private_mode && f.relay_network_whitelist.is_empty() && f.enable_encryption && f.disable_upnp);
        assert!(!f.enable_exit_node && !f.no_tun);
        assert!(c.get_secure_mode().unwrap().enabled);
        let chain = &c.get_acl().unwrap().acl_v1.unwrap().chains[0];
        assert_eq!(chain.default_action, Action::Drop as i32);
        assert_eq!(chain.rules[0].source_ips, ["10.201.3.0/24"]);
        assert_eq!(c.get_peers().len(), 2);
    }

    fn room(network: &str, ip: &str, port: u16) -> Settings {
        Settings { network: network.into(), port, peers: vec![], no_adapter: true, ..settings(ip) }
    }

    /// The instances of the rooms that run, by the address in the room.
    fn instances() -> HashMap<String, Uuid> {
        RUNNING.lock().unwrap().iter().map(|r| (r.ip.clone(), r.instance.clone().unwrap())).collect()
    }

    #[test]
    fn rooms_come_and_go_without_a_break_for_the_others() {
        let (a, b, c) = (room("bc-room-a", "10.201.3.2/24", 21993), room("bc-room-b", "10.201.4.2/24", 21994), room("bc-room-c", "10.201.5.2/24", 21995));
        set(&[a, b]);
        let before = instances();
        assert_eq!((count(), manager().instance_ids().len()), (2, 2));
        // One room goes, another one comes. The first one stays what it was.
        set(&[room("bc-room-a", "10.201.3.2/24", 21993), c]);
        let after = instances();
        assert_eq!(after["10.201.3.2"], before["10.201.3.2"]);
        assert!(!after.contains_key("10.201.4.2") && after.contains_key("10.201.5.2"));
        assert_eq!(manager().instance_ids().len(), 2);
        // A new secret after somebody was taken out.
        set(&[Settings { secret: "t".repeat(64), ..room("bc-room-a", "10.201.3.2/24", 21993) }]);
        assert_ne!(instances()["10.201.3.2"], before["10.201.3.2"]);
        // One that cannot start does not take the others with it.
        set(&[Settings { secret: "t".repeat(64), ..room("bc-room-a", "10.201.3.2/24", 21993) }, room("bc-room-x", "192.168.1.5/24", 21996)]);
        let s = status();
        assert_eq!((s.rooms.len(), s.rooms[1].error.is_empty(), count()), (2, false, 1));
        stop();
        assert!(manager().instance_ids().is_empty() && status().rooms.is_empty());
    }

    #[test]
    fn a_tunnel_carries_tcp_only() {
        let s = Settings { peers: vec!["tcp:127.0.0.1:5000".into()], ..settings("10.201.3.2/24") };
        let c = build(&s).unwrap();
        assert_eq!(c.get_peers().iter().map(|p| p.uri.to_string()).collect::<Vec<_>>(), ["tcp://127.0.0.1:5000"]);
    }

    #[test]
    fn the_server_has_no_adapter() {
        let c = build(&settings("")).unwrap();
        assert!(c.get_flags().no_tun && c.get_ipv4().is_none());
    }

    #[test]
    fn firewall_rule_args_allow_all_profiles() {
        let set_args = firewall_set_args("ByteConnect LAN", "in", r"C:\Program Files\ByteConnect\ByteConnectLan.exe");
        assert!(set_args.contains(&"profile=any".to_string()));
        assert!(set_args.contains(&"action=allow".to_string()));
        assert!(set_args.contains(&"dir=in".to_string()));
        assert!(set_args.contains(&"enable=yes".to_string()));
        let add_args = firewall_add_args("ByteConnect Service", "out", r"C:\Program Files\ByteConnect\ByteConnect.exe");
        assert!(add_args.contains(&"profile=any".to_string()));
        assert!(add_args.contains(&"action=allow".to_string()));
        assert!(add_args.contains(&"dir=out".to_string()));
        assert!(add_args.contains(&"enable=yes".to_string()));
    }

    #[test]
    fn only_room_addresses_and_real_secrets() {
        for bad in ["10.201.3.0/24", "10.201.3.2", "10.201.3.2/8", "192.168.1.5/24", "0.0.0.0/0", "x/24"] {
            assert!(build(&settings(bad)).is_err(), "{bad}");
        }
        assert!(build(&Settings { secret: "short".into(), ..settings("") }).is_err());
    }
}