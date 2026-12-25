//! Where devices and rooms meet without a server.
//!
//! Every device makes up a key of its own, which nobody else ever sees. Its ID is only a name. So that
//! the ID alone leads to the device, it leaves a note with its public key at a place that is computed
//! from the ID. Whoever knows the ID finds that place, and could also leave a wrong note there. That is
//! why an ID never proves anything: the password does (see `client/src/prove.rs`), and after the first
//! session the public key.
use argon2::Argon2;
use base64::{engine::general_purpose::STANDARD, Engine};
use chacha20poly1305::{
    aead::{Aead, KeyInit},
    ChaCha20Poly1305,
};
use hmac::{Hmac, Mac};
use iroh::SecretKey;
use rand::RngCore;
use sha2::{Digest, Sha256};

/// Takes a moment on purpose, so that nobody goes through all numbers.
fn slowly(what: &str, text: &str) -> [u8; 32] {
    let mut out = [0; 32];
    Argon2::default().hash_password_into(text.as_bytes(), format!("byte-connect v2 {what}").as_bytes(), &mut out).expect("fixed lengths");
    out
}

/// The key of the place where the device with this ID leaves its note.
pub fn place_of_id(id: &str) -> SecretKey {
    SecretKey::from_bytes(&slowly("place of an id", &canonical(id)))
}

/// What the members of a room keep of its password for the place of the room.
pub fn room_pass(password: &str) -> String {
    hex(&slowly("password of a room", password))
}

/// Where the members of a room leave a note. It takes the exact name and the password to find it.
pub fn place_of_room(name: &str, pass: &str) -> SecretKey {
    let mut m = <Hmac<Sha256> as Mac>::new_from_slice(pass.as_bytes()).expect("any length is fine");
    m.update(name.trim().as_bytes());
    SecretKey::from_bytes(&m.finalize().into_bytes().into())
}

/// Where the members of a room also publish their public keys by exact room name alone,
/// so someone without the password can locate the room and send a join request.
pub fn place_of_room_name(name: &str) -> SecretKey {
    SecretKey::from_bytes(&slowly("name of a room", name.trim()))
}

/// `Office-PC`, `office-pc` and `123 456 789` as people type them.
pub fn canonical(id: &str) -> String {
    id.chars().filter(|c| !c.is_whitespace()).collect::<String>().to_lowercase()
}

pub fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn unhex<const N: usize>(text: &str) -> Option<[u8; N]> {
    if text.len() != 2 * N || !text.is_ascii() {
        return None;
    }
    let mut out = [0; N];
    for (i, o) in out.iter_mut().enumerate() {
        *o = u8::from_str_radix(&text[2 * i..2 * i + 2], 16).ok()?;
    }
    Some(out)
}

pub fn random_hex(bytes: usize) -> String {
    let mut b = vec![0; bytes];
    rand::rngs::OsRng.fill_bytes(&mut b);
    hex(&b)
}

pub fn digest(text: &str) -> String {
    hex(&Sha256::digest(text.as_bytes()))
}

pub fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as u64)
}

/// Files are of use on this machine only: the app gives a key that belongs to it.
pub fn seal(key: &str, plain: &[u8]) -> String {
    let k: [u8; 32] = Sha256::digest(format!("byte-connect link file v1:{key}")).into();
    let mut nonce = [0; 12];
    rand::rngs::OsRng.fill_bytes(&mut nonce);
    let body = ChaCha20Poly1305::new(&k.into()).encrypt(&nonce.into(), plain).unwrap_or_default();
    STANDARD.encode([&nonce[..], &body].concat())
}

pub fn unseal(key: &str, sealed: &str) -> Option<Vec<u8>> {
    let k: [u8; 32] = Sha256::digest(format!("byte-connect link file v1:{key}")).into();
    let b = STANDARD.decode(sealed.trim()).ok()?;
    let nonce: [u8; 12] = b.get(..12)?.try_into().ok()?;
    ChaCha20Poly1305::new(&k.into()).decrypt(&nonce.into(), &b[12..]).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_id_leads_to_one_place() {
        assert_eq!(place_of_id("123456789").public(), place_of_id("123 456 789").public());
        assert_eq!(place_of_id("Office-PC").public(), place_of_id("office-pc").public());
        assert_ne!(place_of_id("office-pc").public(), place_of_id("office-pc2").public());
        // Every version has to come to the same place.
        assert_eq!(place_of_id("123456789").public().to_string()[..16], *"2ced197529be15c7");
    }

    #[test]
    fn a_room_is_found_only_with_its_name_and_password() {
        let at = |n: &str, p: &str| place_of_room(n, &room_pass(p)).public();
        assert_eq!(at(" Ev ", "oda-parolasi"), at("Ev", "oda-parolasi"));
        assert_ne!(at("Ev", "oda-parolasi"), at("ev", "oda-parolasi"));
        assert_ne!(at("Ev", "oda-parolasi"), at("Ev", "oda-parolasj"));
        assert_ne!(at("Ev", "oda-parolasi"), at("Ev2", "oda-parolasi"));
        assert_eq!(place_of_room_name(" Second Room! ").public(), place_of_room_name("Second Room!").public());
        assert_ne!(place_of_room_name("Second Room!").public(), place_of_room_name("second room!").public());
    }

    #[test]
    fn a_file_opens_only_with_its_key_and_unchanged() {
        let s = seal("machine", b"secret");
        assert!(!s.contains("secret"));
        assert_eq!(unseal("machine", &s).as_deref(), Some(&b"secret"[..]));
        assert!(unseal("other", &s).is_none());
        for bad in ["", "AAAA", "?", &s[..s.len() - 8]] {
            assert!(unseal("machine", bad).is_none());
        }
    }

    #[test]
    fn hex_there_and_back() {
        assert_eq!(unhex::<3>(&hex(&[0, 171, 255])), Some([0, 171, 255]));
        for bad in ["", "0", "zz0000", "00ab", "ğğğ"] {
            assert!(unhex::<3>(bad).is_none(), "{bad}");
        }
    }
}
