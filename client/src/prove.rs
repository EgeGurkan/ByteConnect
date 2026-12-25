//! How a password is checked without telling it to anybody (SPAKE2).
//!
//! An ID is only a name. Somebody else may claim it, and whoever types the password of that device ends
//! up there. So neither side sends the password, nor anything that could be tried out later: both show
//! that they know it. Whoever does not know it learns nothing, and has one guess for each attempt. The
//! proof counts for this one encrypted connection. Somebody who sits in the middle and passes
//! everything on has two connections with different keys, and there it fails.
use hbb_common::sodiumoxide::{
    crypto::{auth::hmacsha256, hash::sha256},
    randombytes::randombytes,
};
use spake2::{Ed25519Group, Identity, Password, Spake2};
use std::convert::TryInto;

/// A device may accept several passwords: the one-time password, the permanent one, and the one that a
/// running session came with. How many there are is not said.
const SLOTS: usize = 4;
const POINT: usize = 33;
const MAC: usize = 32;

/// The password together with the salt of the controlled device.
pub type Secret = [u8; 32];

pub fn secret_of(password: &str, salt: &str) -> Secret {
    sha256::hash(&[password.as_bytes(), salt.as_bytes()].concat()).0
}

fn sides() -> (Identity, Identity) {
    (Identity::new(b"byte-connect controller"), Identity::new(b"byte-connect controlled"))
}

fn mac(key: &[u8], side: &str, channel: &[u8; 32], slot: usize) -> [u8; MAC] {
    let key = hmacsha256::Key(sha256::hash(key).0);
    hmacsha256::authenticate(&[side.as_bytes(), &[slot as u8], channel].concat(), &key).0
}

fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && hbb_common::sodiumoxide::utils::memcmp(a, b)
}

/// The controller asked and waits for the answer.
pub struct Asked(Vec<Spake2<Ed25519Group>>);

/// What goes to the other side instead of the password.
pub fn ask(secret: &[u8]) -> (Asked, Vec<u8>) {
    let (a, b) = sides();
    let mut out = Vec::with_capacity(SLOTS * POINT);
    let all = (0..SLOTS).map(|_| {
        let (state, point) = Spake2::<Ed25519Group>::start_a(&Password::new(secret), &a, &b);
        out.extend_from_slice(&point);
        state
    });
    let all = all.collect();
    (Asked(all), out)
}

impl Asked {
    /// The proof for the other side, or nothing when it does not know the password.
    pub fn check(self, offer: &[u8], channel: &[u8; 32]) -> Option<Vec<u8>> {
        if offer.len() != SLOTS * (POINT + MAC) {
            return None;
        }
        let mut proof = None;
        for (i, (state, part)) in self.0.into_iter().zip(offer.chunks(POINT + MAC)).enumerate() {
            let Ok(key) = state.finish(&part[..POINT]) else { continue };
            if same(&part[POINT..], &mac(&key, "controlled", channel, i)) && proof.is_none() {
                proof = Some([&[i as u8][..], &mac(&key, "controller", channel, i)].concat());
            }
        }
        proof
    }
}

/// The controlled device answered and waits for the proof.
pub struct Offered(Vec<(Option<Secret>, [u8; MAC])>);

/// The answer to `asked`, for all passwords that would open this device.
pub fn offer(asked: &[u8], secrets: &[Secret], channel: &[u8; 32]) -> Option<(Offered, Vec<u8>)> {
    if asked.len() != SLOTS * POINT {
        return None;
    }
    let (a, b) = sides();
    let (mut waits, mut out) = (Vec::new(), Vec::new());
    for (i, theirs) in asked.chunks(POINT).enumerate() {
        let secret = secrets.get(i).copied();
        let used = secret.unwrap_or_else(|| randombytes(32).try_into().expect("32 bytes"));
        let (state, point) = Spake2::<Ed25519Group>::start_b(&Password::new(used), &a, &b);
        let key = state.finish(theirs).ok()?;
        out.extend_from_slice(&point);
        out.extend_from_slice(&mac(&key, "controlled", channel, i));
        waits.push((secret, mac(&key, "controller", channel, i)));
    }
    Some((Offered(waits), out))
}

impl Offered {
    /// Which password the controller knows.
    pub fn check(&self, proof: &[u8]) -> Option<Secret> {
        let (slot, theirs) = proof.split_first()?;
        let (secret, expected) = self.0.get(*slot as usize)?;
        secret.filter(|_| same(theirs, expected))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HERE: [u8; 32] = [7; 32];

    /// Returns the password that the controlled device believes in, and whether the controller believes it.
    fn meet(typed: &str, real: &[&str], at_controller: [u8; 32], at_controlled: [u8; 32]) -> (Option<Secret>, bool) {
        let secrets: Vec<_> = real.iter().map(|p| secret_of(p, "salt")).collect();
        let (asked, first) = ask(&secret_of(typed, "salt"));
        let (offered, answer) = offer(&first, &secrets, &at_controlled).unwrap();
        let proof = asked.check(&answer, &at_controller);
        (proof.as_ref().and_then(|p| offered.check(p)), proof.is_some())
    }

    #[test]
    fn whoever_knows_one_of_the_passwords_gets_in() {
        for typed in ["gun-parolasi", "kalici", "eski"] {
            let got = meet(typed, &["gun-parolasi", "kalici", "eski"], HERE, HERE);
            assert_eq!(got, (Some(secret_of(typed, "salt")), true));
        }
        for typed in ["", "kalicj", "Kalici"] {
            assert_eq!(meet(typed, &["gun-parolasi", "kalici"], HERE, HERE), (None, false));
        }
        assert_eq!(meet("x", &[], HERE, HERE), (None, false));
    }

    #[test]
    fn somebody_in_the_middle_does_not_get_in() {
        // The messages are passed on as they are, but the two connections have other keys.
        assert_eq!(meet("kalici", &["kalici"], HERE, [8; 32]), (None, false));
    }

    #[test]
    fn a_device_without_the_password_cannot_pretend() {
        let (asked, first) = ask(&secret_of("kalici", "salt"));
        let (_, answer) = offer(&first, &[secret_of("guess", "salt")], &HERE).unwrap();
        assert!(asked.check(&answer, &HERE).is_none());
        for bad in [vec![], vec![0; 10], vec![0; SLOTS * (POINT + MAC)]] {
            assert!(ask(b"x").0.check(&bad, &HERE).is_none());
        }
    }

    #[test]
    fn nonsense_is_no_proof_and_nothing_repeats() {
        let (_, first) = ask(&secret_of("kalici", "salt"));
        assert_ne!(first, ask(&secret_of("kalici", "salt")).1);
        let (offered, _) = offer(&first, &[secret_of("kalici", "salt")], &HERE).unwrap();
        for bad in [vec![], vec![0], vec![9; 33], vec![0; 33], vec![0; 40]] {
            assert!(offered.check(&bad).is_none());
        }
        assert!(offer(&[], &[], &HERE).is_none() && offer(&vec![1; 5], &[], &HERE).is_none());
        assert!(offer(&vec![0xff; SLOTS * POINT], &[], &HERE).is_none());
    }
}
