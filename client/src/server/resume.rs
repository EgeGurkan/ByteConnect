//! A controller that was let in may come back without a password after it restarted this computer or
//! this program. The one-time password is another one by then.
//!
//! While a session runs, a note about it lies on the disk, encrypted for this machine. It counts
//! once, for the same session of the same controller, and only for a few minutes. A session that
//! somebody ended leaves no note.
use hbb_common::{
    config::{self, Config},
    get_time, log,
    tokio::time::Instant,
};
use serde_derive::{Deserialize, Serialize};
use std::{
    sync::{Arc, Mutex, Once},
    time::Duration,
};

/// Long enough for Windows to install updates on the way.
const MAX_AGE_SECS: i64 = 20 * 60;
const TICK: Duration = Duration::from_secs(20);
const SILENT: Duration = Duration::from_secs(30);

/// ID and name of the controller, and the random number of its session.
pub type Key = (String, String, u64);

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Note {
    key: Key,
    /// The one-time password that the controller used. Empty when the user of this computer let it in.
    pub password: String,
    pub tfa: bool,
    /// When the session was last alive.
    at: i64,
}

#[derive(Serialize, Deserialize, Default, Debug)]
struct Stored {
    data: String,
}

type Running = Vec<(Note, Arc<Mutex<Instant>>)>;

hbb_common::lazy_static::lazy_static! {
    static ref RUNNING: Mutex<Running> = Default::default();
    /// From before the restart.
    static ref LEFT: Mutex<Vec<Note>> = Mutex::new(load());
}

fn file() -> std::path::PathBuf {
    Config::path(format!("{}_resume.toml", crate::get_app_name()))
}

fn load() -> Vec<Note> {
    let f: Stored = config::load_path(file());
    let (text, ok, _) = hbb_common::password_security::decrypt_str_or_original(&f.data, "00");
    std::fs::remove_file(file()).ok();
    if ok { serde_json::from_str(&text).unwrap_or_default() } else { vec![] }
}

fn write(running: &Running) {
    if running.is_empty() {
        std::fs::remove_file(file()).ok();
        return;
    }
    let notes: Vec<&Note> = running.iter().map(|(n, _)| n).collect();
    let text = serde_json::to_string(&notes).unwrap_or_default();
    let data = hbb_common::password_security::encrypt_str_or_original(&text, "00", 1 << 16);
    if let Err(e) = config::store_path(file(), Stored { data }) {
        log::error!("resume: {e}");
    }
}

/// `alive` is when something came from the controller last.
pub fn remember(key: Key, password: String, tfa: bool, alive: Arc<Mutex<Instant>>) {
    // The number is the secret of the session. Old controllers send none.
    if key.2 == 0 {
        return;
    }
    hbb_common::lazy_static::initialize(&LEFT);
    let mut all = RUNNING.lock().unwrap();
    all.retain(|(n, _)| n.key != key);
    all.push((Note { key, password, tfa, at: get_time() / 1000 }, alive));
    write(&all);
    static START: Once = Once::new();
    START.call_once(|| {
        std::thread::spawn(|| loop {
            std::thread::sleep(TICK);
            let now = get_time() / 1000;
            let mut all = RUNNING.lock().unwrap();
            if all.is_empty() {
                continue;
            }
            for (n, alive) in all.iter_mut() {
                if alive.lock().unwrap().elapsed() < SILENT {
                    n.at = now;
                }
            }
            all.retain(|(n, _)| now - n.at < MAX_AGE_SECS);
            write(&all);
        });
    });
}

/// Somebody ended the session on purpose.
pub fn forget(key: &Key) {
    let mut all = RUNNING.lock().unwrap();
    let before = all.len();
    all.retain(|(n, _)| n.key != *key);
    if all.len() != before {
        write(&all);
    }
}

fn pick(left: &mut Vec<Note>, key: &Key, now: i64, password_fits: impl Fn(&str) -> bool) -> Option<Note> {
    left.retain(|n| (0..MAX_AGE_SECS).contains(&(now - n.at)));
    let i = left.iter().position(|n| n.key == *key && n.key.2 != 0 && (n.password.is_empty() || password_fits(&n.password)))?;
    Some(left.remove(i))
}

/// The password of such a session, for the proof that the controller knows it.
pub fn password_of(key: &Key) -> Option<String> {
    LEFT.lock().unwrap().iter().find(|n| n.key == *key && n.key.2 != 0).map(|n| n.password.clone()).filter(|p| !p.is_empty())
}

/// Each note counts once.
pub fn take(key: &Key, password_fits: impl Fn(&str) -> bool) -> Option<Note> {
    pick(&mut LEFT.lock().unwrap(), key, get_time() / 1000, password_fits)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn note(session: u64, password: &str, at: i64) -> Note {
        Note { key: ("office-pc".into(), "Deniz".into(), session), password: password.into(), tfa: false, at }
    }

    #[test]
    fn the_same_session_comes_back_once_and_soon() {
        let key = |id: &str, s| (id.to_owned(), "Deniz".to_owned(), s);
        let fits = |p: &str| p == "abc123";
        let all = || vec![note(7, "abc123", 1000), note(8, "", 1000)];
        let mut left = all();
        assert!(pick(&mut left, &key("office-pc", 7), 1100, fits).is_some());
        assert!(pick(&mut left, &key("office-pc", 7), 1100, fits).is_none(), "counts once");
        // Let in by the user of the computer, so there is no password.
        assert!(pick(&mut left, &key("office-pc", 8), 1100, |_| false).is_some());
        // Another session, another device, another password, too late, a clock that went back.
        assert!(pick(&mut all(), &key("office-pc", 9), 1100, fits).is_none());
        assert!(pick(&mut all(), &key("evil", 7), 1100, fits).is_none());
        assert!(pick(&mut all(), &key("office-pc", 7), 1100, |p| p == "other").is_none());
        assert!(pick(&mut all(), &key("office-pc", 7), 1000 + MAX_AGE_SECS, fits).is_none());
        assert!(pick(&mut all(), &key("office-pc", 7), 900, fits).is_none());
        assert!(pick(&mut vec![note(0, "", 1000)], &key("office-pc", 0), 1100, fits).is_none());
    }
}
