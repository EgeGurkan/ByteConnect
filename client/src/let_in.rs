//! Whoever shares the screen in a call may let one of the others take over. That device then gets in
//! with a key made for this one time, whatever the passwords and the settings for them say.
//!
//! The key belongs to the public key of that device and to its first session. It has to be renewed again
//! and again by the window in which the call is: when the call or the sharing ends, or the window is gone,
//! the control ends too.
use std::{
    sync::Mutex,
    time::{Duration, Instant},
};

const LASTS: Duration = Duration::from_secs(30);

/// ID and name of the controller, and the random number of its session.
pub type Session = (String, String, u64);

struct Grant {
    node: String,
    key: String,
    until: Instant,
    session: Option<Session>,
}

static ALL: Mutex<Grants> = Mutex::new(Grants(Vec::new()));

struct Grants(Vec<Grant>);

impl Grants {
    fn fresh(&mut self, now: Instant) -> &mut Self {
        self.0.retain(|g| g.until > now);
        self
    }

    fn allow(&mut self, node: &str, key: &str, now: Instant) {
        // Not something that could be guessed.
        if node.is_empty() || key.len() < 32 {
            return;
        }
        let until = now + LASTS;
        if let Some(g) = self.0.iter_mut().find(|g| g.node == node && g.key == key) {
            g.until = until;
            return;
        }
        self.end(node);
        self.0.push(Grant { node: node.to_owned(), key: key.to_owned(), until, session: None });
    }

    /// Without a [node] for all.
    fn end(&mut self, node: &str) {
        self.0.retain(|g| !node.is_empty() && g.node != node);
    }

    fn of(&mut self, node: &str, session: &Session) -> Option<&mut Grant> {
        self.0.iter_mut().find(|g| g.node == node && g.session.as_ref().map_or(true, |s| s == session))
    }
}

pub fn allow(node: &str, key: &str) {
    let now = Instant::now();
    ALL.lock().unwrap().fresh(now).allow(node, key, now);
}

pub fn end(node: &str) {
    ALL.lock().unwrap().end(node);
}

/// Somebody may come or is there, also while this device lets nobody else in.
pub fn any() -> bool {
    !ALL.lock().unwrap().fresh(Instant::now()).0.is_empty()
}

/// What this device has to know to get in.
pub fn key_of(node: &str, session: &Session) -> Option<String> {
    ALL.lock().unwrap().fresh(Instant::now()).of(node, session).map(|g| g.key.clone())
}

/// It showed that it knows the key. From now on only the same session comes back with it.
pub fn came(node: &str, session: &Session) {
    if let Some(g) = ALL.lock().unwrap().of(node, session) {
        g.session = Some(session.clone());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: &str = "0123456789abcdef0123456789abcdef";

    fn session(n: u64) -> Session {
        ("office-pc".into(), "Deniz".into(), n)
    }

    #[test]
    fn a_key_is_for_one_device_and_one_session() {
        let (mut all, now) = (Grants(Vec::new()), Instant::now());
        all.allow("a", KEY, now);
        assert!(all.of("b", &session(1)).is_none());
        all.of("a", &session(1)).unwrap().session = Some(session(1));
        assert!(all.of("a", &session(1)).is_some(), "comes back after the network was away");
        assert!(all.of("a", &session(2)).is_none());
        // A new permission does not open the way for the old session.
        all.allow("a", &KEY.replace('0', "f"), now);
        assert_eq!(all.0.len(), 1);
        assert!(all.of("a", &session(2)).unwrap().key != KEY);
    }

    #[test]
    fn it_ends_by_itself_and_at_once_when_told() {
        let (mut all, now) = (Grants(Vec::new()), Instant::now());
        all.allow("a", KEY, now);
        all.allow("b", KEY, now);
        let later = now + LASTS / 2;
        all.fresh(later).allow("a", KEY, later);
        assert_eq!(all.fresh(now + LASTS).0.len(), 1, "only the renewed one is left");
        all.end("a");
        assert!(all.0.is_empty());
        all.allow("a", KEY, now);
        all.allow("b", KEY, now);
        all.end("");
        assert!(all.0.is_empty());
        all.allow("a", "short", now);
        all.allow("", KEY, now);
        assert!(all.0.is_empty());
    }
}
