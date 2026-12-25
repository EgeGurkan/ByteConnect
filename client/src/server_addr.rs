//! One server, several ways to it: the home network, an open port on the internet, or a VPN such as
//! Tailscale. The device uses the first one that works, so a VPN is needed only where nothing else
//! reaches the server.
use crate::network_key::{self, is_private_address, NetworkKey};
use hbb_common::{
    config::{get_online_state, Config},
    log, rand,
};
use std::{
    collections::HashMap,
    io::{Read, Write},
    net::{IpAddr, SocketAddr, TcpStream, ToSocketAddrs},
    time::{Duration, Instant},
};

/// `host:port` of the ID server, separated by commas, in the order of preference.
pub const OPTION_SERVER_ADDRESSES: &str = "server-addresses";
const OPTION_SERVER: &str = "custom-rendezvous-server";
const PROBE_TIMEOUT: Duration = Duration::from_millis(1500);
const RETRY_OFFLINE: Duration = Duration::from_secs(10);
const LOOK_FOR_BETTER: Duration = Duration::from_secs(60);

pub fn split(address: &str) -> Option<(&str, u16)> {
    let (host, port) = address.trim().rsplit_once(':')?;
    let port = port.parse().ok().filter(|p| *p > 2)?;
    (!host.is_empty()).then_some((host, port))
}

pub fn is_vpn(host: &str) -> bool {
    matches!(host.parse(), Ok(IpAddr::V4(ip)) if ip.octets()[0] == 100 && is_private_address(IpAddr::V4(ip)))
}

fn parse(list: &str) -> Vec<String> {
    let mut all: Vec<String> = list
        .split(',')
        .map(str::trim)
        .filter(|a| split(a).is_some())
        .map(str::to_owned)
        .collect();
    // The VPN is for when nothing else works.
    all.sort_by_key(|a| split(a).map_or(false, |(h, _)| is_vpn(h)));
    all.dedup();
    all
}

/// The same relay under the address that works here. The other side names it by the address that
/// works for itself.
fn translate_relay(relay: &str, current: &str, addresses: &str) -> String {
    if let (Some((host, port)), Some((my_host, my_port))) = (split(relay), split(current)) {
        let same_server = parse(addresses).iter().any(|a| {
            split(a).map_or(false, |(h, p)| h == host && p.checked_add(1) == Some(port))
        });
        if same_server && my_port.checked_add(1) == Some(port) {
            return format!("{my_host}:{port}");
        }
    }
    relay.to_owned()
}

pub fn own_relay(relay: &str) -> String {
    translate_relay(
        relay,
        &Config::get_option(OPTION_SERVER),
        &Config::get_option(OPTION_SERVER_ADDRESSES),
    )
}

pub async fn own_relay_for_controller(relay: &str) -> String {
    #[cfg(any(target_os = "android", target_os = "ios"))]
    let options: HashMap<String, String> = Config::get_options();
    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    let options: HashMap<String, String> = crate::ipc::get_options_async().await;
    let get = |k: &str| options.get(k).cloned().unwrap_or_default();
    translate_relay(relay, &get(OPTION_SERVER), &get(OPTION_SERVER_ADDRESSES))
}

pub fn connect(host: &str, port: u16) -> Option<(TcpStream, SocketAddr)> {
    let to = (host, port).to_socket_addrs().ok()?.next()?;
    let s = TcpStream::connect_timeout(&to, PROBE_TIMEOUT).ok()?;
    s.set_read_timeout(Some(PROBE_TIMEOUT)).ok()?;
    s.set_write_timeout(Some(PROBE_TIMEOUT)).ok()?;
    Some((s, to))
}

/// The server proves that it knows the network key. In a café another computer can have the same
/// private address as the server at home.
fn proves_itself(host: &str, id_port: u16, key: &NetworkKey) -> bool {
    let ask = || {
        let nonce = format!("{:032x}", rand::random::<u128>());
        let (mut s, _) = connect(host, id_port - 2)?;
        write!(s, "GET /api/hello?n={nonce} HTTP/1.0\r\nHost: {host}\r\n\r\n").ok()?;
        let mut reply = Vec::new();
        s.take(4096).read_to_end(&mut reply).ok()?;
        let reply = String::from_utf8(reply).ok()?;
        let proof = reply.rsplit("\r\n").next()?.trim();
        Some(key.check_server(&crate::decode64(proof).ok()?, &nonce))
    };
    ask() == Some(true)
}

fn works(address: &str, key: &NetworkKey) -> bool {
    let Some((host, port)) = split(address) else {
        return false;
    };
    let Some((_, to)) = connect(host, port) else {
        return false;
    };
    // From the internet only the ID port may be open, not the account page. There the address
    // itself belongs to the owner.
    !is_private_address(to.ip()) || proves_itself(host, port, key)
}

fn choose(addresses: &[String], works: impl Fn(&str) -> bool) -> Option<&String> {
    addresses.iter().find(|a| works(a))
}

#[derive(Default)]
pub struct Chooser {
    last: Option<Instant>,
}

impl Chooser {
    /// Returns whether the server address changed.
    pub fn tick(&mut self) -> bool {
        let addresses = parse(&Config::get_option(OPTION_SERVER_ADDRESSES));
        let current = Config::get_option(OPTION_SERVER);
        // An address that the user typed stays.
        if addresses.len() < 2 || !addresses.contains(&current) {
            return false;
        }
        let online = get_online_state() > 0;
        if online && addresses[0] == current {
            return false;
        }
        let wait = if online { LOOK_FOR_BETTER } else { RETRY_OFFLINE };
        if self.last.map_or(false, |t| t.elapsed() < wait) {
            return false;
        }
        self.last = Some(Instant::now());
        let Some(key) = network_key::own() else {
            return false;
        };
        let Some(best) = choose(&addresses, |a| works(a, &key)) else {
            return false;
        };
        if *best == current {
            return false;
        }
        log::info!("server address changes from {current} to {best}");
        if let Some((host, port)) = split(best) {
            if Config::get_option("api-server").starts_with("http://") {
                Config::set_option("api-server".into(), format!("http://{host}:{}", port - 2));
            }
        }
        Config::set_option(OPTION_SERVER.into(), best.clone());
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ALL: &str = "100.64.1.2:21216, home.example.com:21216,192.168.1.2:21216,bad,:1,x:0";

    #[test]
    fn the_vpn_is_the_last_choice() {
        let a = parse(ALL);
        assert_eq!(a, ["home.example.com:21216", "192.168.1.2:21216", "100.64.1.2:21216"]);
        assert_eq!(choose(&a, |_| true), Some(&a[0]));
        assert_eq!(choose(&a, |x| x.starts_with("192.")), Some(&a[1]));
        assert_eq!(choose(&a, |x| x.starts_with("100.")), Some(&a[2]));
        assert_eq!(choose(&a, |_| false), None);
    }

    #[test]
    fn only_relays_of_the_own_server_are_translated() {
        let t = |relay| translate_relay(relay, "100.64.1.2:21216", ALL);
        assert_eq!(t("192.168.1.2:21217"), "100.64.1.2:21217");
        assert_eq!(t("home.example.com:21217"), "100.64.1.2:21217");
        for other in ["192.168.1.2:22", "192.168.1.20:21217", "evil.example.com:21217", ""] {
            assert_eq!(t(other), other);
        }
    }

    #[test]
    fn a_server_without_the_key_is_not_used() {
        let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let api = l.local_addr().unwrap().port();
        std::thread::spawn(move || {
            for s in l.incoming().take(2) {
                let mut s = s.unwrap();
                let mut b = [0; 512];
                let _ = s.read(&mut b);
                let _ = s.write_all(b"HTTP/1.0 200 OK\r\n\r\nAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=");
            }
        });
        let key = network_key::own().unwrap();
        assert!(!proves_itself("127.0.0.1", api + 2, &key));
    }
}
