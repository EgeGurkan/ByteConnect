//! How two copies of Byte Connect recognize each other. The key is the same in every copy and no secret.
//! It keeps other programs and older versions away, so that nobody gets a confusing answer from them.
//! It gives nobody any right: that takes the password (see `prove.rs`).
use hbb_common::{
    config::Config,
    get_time,
    rendezvous_proto::IdPk,
    sodiumoxide::crypto::{auth::hmacsha256, hash::sha256},
};
use std::net::IpAddr;

pub const OPTION_NETWORK_KEY: &str = "network-key";
const MIN_LEN: usize = 32;
/// Changes when versions stop understanding each other.
const PROTOCOL: &str = "byte-connect protocol 2, the same for everybody";
/// Clocks of devices differ a little.
const STAMP_TOLERANCE_SECS: i64 = 600;

#[derive(Clone)]
pub struct NetworkKey(hmacsha256::Key);

/// The settings file holds the secret encrypted for this machine.
pub fn plain(secret: &str) -> String {
    let s = hbb_common::password_security::decrypt_str_or_original(secret.trim(), "00").0;
    s.trim().to_owned()
}

pub fn own_secret() -> String {
    PROTOCOL.to_owned()
}

/// Seals the account password for the server, which speaks HTTP on the home network. The time inside
/// makes a recorded message useless soon, the random nonce makes the server take it only once.
pub fn seal_login(secret: &str, name: &str, password: &str) -> Option<String> {
    use hbb_common::sodiumoxide::crypto::aead::chacha20poly1305_ietf as aead;
    let secret = plain(secret);
    if secret.len() < MIN_LEN {
        return None;
    }
    let key = sha256::hash(format!("byte-connect login v1:{secret}").as_bytes());
    let mut nonce = aead::Nonce([0; aead::NONCEBYTES]);
    hbb_common::sodiumoxide::randombytes::randombytes_into(&mut nonce.0);
    let text = serde_json::json!({ "t": get_time() / 1000, "p": password }).to_string();
    let name = name.to_lowercase();
    let sealed = aead::seal(text.as_bytes(), Some(name.as_bytes()), &nonce, &aead::Key(key.0));
    Some(crate::encode64([&nonce.0[..], &sealed].concat()))
}

impl NetworkKey {
    pub fn new(secret: &str) -> Option<Self> {
        let secret = plain(secret);
        if secret.len() < MIN_LEN {
            return None;
        }
        let key = sha256::hash(format!("byte-connect network key v1:{secret}").as_bytes());
        Some(Self(hmacsha256::Key(key.0)))
    }

    /// Each part carries its length, so two different lists never give the same bytes.
    fn message(purpose: &str, parts: &[&[u8]]) -> Vec<u8> {
        let mut m = Vec::new();
        for p in std::iter::once(purpose.as_bytes()).chain(parts.iter().copied()) {
            m.extend_from_slice(&(p.len() as u32).to_le_bytes());
            m.extend_from_slice(p);
        }
        m
    }

    fn mac(&self, purpose: &str, parts: &[&[u8]]) -> Vec<u8> {
        hmacsha256::authenticate(&Self::message(purpose, parts), &self.0).0.to_vec()
    }

    /// In constant time.
    fn check(&self, mac: &[u8], purpose: &str, parts: &[&[u8]]) -> bool {
        hmacsha256::Tag::from_slice(mac)
            .map_or(false, |t| hmacsha256::verify(&t, &Self::message(purpose, parts), &self.0))
    }

    /// What the controlled side sends instead of its ID, so that a stranger who connects does not
    /// learn it. The one-time key makes it different on each connection.
    pub fn id_tag(&self, id: &str, one_time_pk: &[u8]) -> String {
        crate::encode64(self.mac("id", &[id.as_bytes(), one_time_pk]))
    }

    pub fn sign_identity(&self, i: &IdPk) -> Vec<u8> {
        self.mac("controlled", &identity_parts(i, &i.kx_version.to_le_bytes()))
    }

    pub fn check_identity(&self, i: &IdPk) -> bool {
        self.check(&i.network_mac, "controlled", &identity_parts(i, &i.kx_version.to_le_bytes()))
    }

    pub fn sign_controller(&self, responder_pk: &[u8], initiator_pk: &[u8], sealed: &[u8], picked: u32) -> Vec<u8> {
        self.mac("controller", &[responder_pk, initiator_pk, sealed, &picked.to_le_bytes()])
    }

    pub fn check_controller(&self, mac: &[u8], responder_pk: &[u8], initiator_pk: &[u8], sealed: &[u8], picked: u32) -> bool {
        self.check(mac, "controller", &[responder_pk, initiator_pk, sealed, &picked.to_le_bytes()])
    }

    /// The server answers a random question of the device, so a recorded answer is worthless.
    pub fn check_server(&self, mac: &[u8], nonce: &str) -> bool {
        self.check(mac, "server", &[nonce.as_bytes()])
    }

    /// Shows the server that this device belongs to its owner. The one-time key makes it single use.
    pub fn owner_proof(&self, one_time_pk: &[u8]) -> Vec<u8> {
        self.mac("room", &[one_time_pk])
    }

    /// For the search on the local network, where there is no connection to protect.
    pub fn stamp(&self, purpose: &str, data: &str) -> String {
        let now = get_time() / 1000;
        format!("{now}:{}", crate::encode64(self.mac(purpose, &[data.as_bytes(), &now.to_le_bytes()])))
    }

    pub fn check_stamp(&self, stamp: &str, purpose: &str, data: &str) -> bool {
        let Some((at, mac)) = stamp.split_once(':') else {
            return false;
        };
        let (Ok(at), Ok(mac)) = (at.parse::<i64>(), crate::decode64(mac)) else {
            return false;
        };
        (get_time() / 1000).abs_diff(at) <= STAMP_TOLERANCE_SECS as u64
            && self.check(&mac, purpose, &[data.as_bytes(), &at.to_le_bytes()])
    }
}

fn identity_parts<'a>(i: &'a IdPk, kx: &'a [u8]) -> [&'a [u8]; 4] {
    [i.id.as_bytes(), &i.pk, i.dtls_fingerprint.as_bytes(), kx]
}

/// The key of this device as the controlled side.
pub fn own() -> Option<NetworkKey> {
    NetworkKey::new(&own_secret())
}

/// The key of this device as the controller. The window and the service may be two processes, and
/// the service holds the settings.
pub async fn for_controller() -> Option<NetworkKey> {
    own()
}

/// Direct connections come from the own network or a VPN such as Tailscale, never from the internet.
pub fn is_private_address(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => {
            let [a, b, ..] = ip.octets();
            ip.is_private() || ip.is_loopback() || ip.is_link_local() || (a == 100 && (64..128).contains(&b))
        }
        IpAddr::V6(ip) => match ip.to_ipv4_mapped() {
            Some(v4) => is_private_address(IpAddr::V4(v4)),
            None => {
                let first = ip.segments()[0];
                ip.is_loopback() || first & 0xfe00 == 0xfc00 || first & 0xffc0 == 0xfe80
            }
        },
    }
}

#[cfg(test)]

#[cfg(test)]
mod tests {
    use super::*;

    fn identity(key: &NetworkKey) -> IdPk {
        let mut i = IdPk {
            id: key.id_tag("office-pc", &[7; 32]),
            pk: vec![7; 32].into(),
            kx_version: 1,
            ..Default::default()
        };
        i.network_mac = key.sign_identity(&i).into();
        i
    }

    #[test]
    fn only_the_same_key_is_accepted_and_every_field_counts() {
        let (ours, other) = (own().unwrap(), NetworkKey::new(&"x".repeat(64)).unwrap());
        let i = identity(&ours);
        assert!(ours.check_identity(&i));
        assert!(!other.check_identity(&i));
        for change in [
            |i: &mut IdPk| i.id.push('x'),
            |i: &mut IdPk| i.pk = vec![8; 32].into(),
            |i: &mut IdPk| i.kx_version = 0,
            |i: &mut IdPk| i.dtls_fingerprint = "sha-256 00".into(),
            |i: &mut IdPk| i.network_mac = Default::default(),
            |i: &mut IdPk| i.network_mac = vec![0; 32].into(),
        ] {
            let mut changed = i.clone();
            change(&mut changed);
            assert!(!ours.check_identity(&changed));
        }
    }

    #[test]
    fn a_proof_works_for_one_connection_and_one_direction() {
        let key = own().unwrap();
        let mac = key.sign_controller(&[1; 32], &[2; 32], &[3; 48], 1);
        assert!(key.check_controller(&mac, &[1; 32], &[2; 32], &[3; 48], 1));
        // Recorded and played back against the next one-time key.
        assert!(!key.check_controller(&mac, &[9; 32], &[2; 32], &[3; 48], 1));
        assert!(!key.check_controller(&mac, &[1; 32], &[2; 32], &[4; 48], 1));
        assert!(!key.check_controller(&mac, &[1; 32], &[2; 32], &[3; 48], 0));
        // The proof of the controlled side is not one of the controller.
        assert!(!key.check_controller(&identity(&key).network_mac, &[1; 32], &[2; 32], &[3; 48], 1));
    }

    /// The server computes the same in another program. This is its result for these inputs.
    #[test]
    fn the_server_speaks_the_same_language() {
        let key = NetworkKey::new(&"ab".repeat(32)).unwrap();
        let mac = crate::decode64("8qFUrnYVQQXH8LWaw4sUoBxHZ3BiBfKIzM4CjEz6KQg=").unwrap();
        assert!(key.check_server(&mac, "nonce-1"));
        assert!(!key.check_server(&mac, "nonce-2"));
    }

    #[test]
    fn a_sealed_login_shows_nothing_and_needs_the_key() {
        let secret = "ab".repeat(32);
        let (a, b) = (seal_login(&secret, "deniz", "gizli-parola").unwrap(), seal_login(&secret, "deniz", "gizli-parola").unwrap());
        assert_ne!(a, b);
        assert!(!String::from_utf8_lossy(&crate::decode64(&a).unwrap()).contains("gizli"));
        assert!(seal_login("", "deniz", "x").is_none() && seal_login("short", "deniz", "x").is_none());
    }

    #[test]
    fn short_or_missing_secrets_are_no_key() {
        for s in ["", "   ", "123456", "SabitParola1"] {
            assert!(NetworkKey::new(s).is_none(), "{s}");
        }
    }

    #[test]
    fn the_id_is_not_visible_to_a_stranger() {
        let key = own().unwrap();
        let tag = key.id_tag("office-pc", &[1; 32]);
        assert!(!tag.contains("deniz"));
        assert_ne!(tag, key.id_tag("office-pc", &[2; 32]));
    }

    #[test]
    fn stamps_expire_and_need_the_key() {
        let key = own().unwrap();
        let s = key.stamp("ping", "a");
        assert!(key.check_stamp(&s, "ping", "a"));
        assert!(!key.check_stamp(&s, "pong", "a") && !key.check_stamp(&s, "ping", "b"));
        assert!(!NetworkKey::new(&"x".repeat(64)).unwrap().check_stamp(&s, "ping", "a"));
        let (at, mac) = s.split_once(':').unwrap();
        let old = at.parse::<i64>().unwrap() - 2 * STAMP_TOLERANCE_SECS;
        assert!(!key.check_stamp(&format!("{old}:{mac}"), "ping", "a"));
        for bad in ["", ":", "x:y", "1", "9223372036854775807:AA==", "-9223372036854775808:AA=="] {
            assert!(!key.check_stamp(bad, "ping", "a"), "{bad}");
        }
    }

    #[test]
    fn addresses_from_the_internet_are_not_private() {
        for ip in ["192.168.1.4", "10.1.2.3", "172.16.0.1", "100.64.1.2", "127.0.0.1", "169.254.1.1", "::1", "fd7a:115c::1", "fe80::1", "::ffff:192.168.1.4"] {
            assert!(is_private_address(ip.parse().unwrap()), "{ip}");
        }
        for ip in ["8.8.8.8", "100.128.0.1", "172.32.0.1", "26.1.2.3", "2a00:1450::1", "::ffff:8.8.8.8", "::"] {
            assert!(!is_private_address(ip.parse().unwrap()), "{ip}");
        }
    }
}
