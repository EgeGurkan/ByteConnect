//! Whether the account of this computer has a password. Windows asks for it before somebody else gets at
//! the shared folders. Where there is none, it would ask for something that nobody can type.
use std::time::{Duration, Instant};
use windows_sys::Win32::{
    Foundation::{CloseHandle, GetLastError, ERROR_ACCOUNT_RESTRICTION},
    Security::{LogonUserW, LOGON32_LOGON_INTERACTIVE, LOGON32_PROVIDER_DEFAULT},
    System::RemoteDesktop::*,
};

/// The user may get a password while a room is on.
const AGAIN: Duration = Duration::from_secs(600);

/// Remembers the answer, because a wrong try counts for the lock of the account.
pub struct Watch {
    user: String,
    open: bool,
    asked: Option<Instant>,
}

impl Watch {
    pub const fn new() -> Self {
        Self { user: String::new(), open: false, asked: None }
    }

    /// False until somebody is signed in. Then it follows that account.
    pub fn is_open(&mut self) -> bool {
        self.follow(signed_in(), has_no_password)
    }

    fn follow(&mut self, user: Option<String>, empty: impl Fn(&str) -> bool) -> bool {
        let Some(user) = user else { return self.open };
        // Asking again is no wrong try as long as the password is still empty.
        let old = self.open && self.asked.map_or(true, |t| t.elapsed() > AGAIN);
        if user != self.user || old {
            self.open = empty(&user);
            self.user = user;
            self.asked = Some(Instant::now());
        }
        self.open
    }
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

/// The local account at the screen of this computer. An account of a company always has a password, and its
/// name comes with the name of the company, which no local account has.
fn signed_in() -> Option<String> {
    let session = unsafe { WTSGetActiveConsoleSessionId() };
    let ask = |what| unsafe {
        let (mut text, mut len) = (std::ptr::null_mut(), 0);
        if WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, session, what, &mut text, &mut len) == 0 || text.is_null() {
            return None;
        }
        let all = std::slice::from_raw_parts(text, len as usize / 2);
        let s = String::from_utf16_lossy(all).trim_end_matches('\0').to_owned();
        WTSFreeMemory(text as _);
        Some(s).filter(|s| !s.is_empty())
    };
    let (user, domain) = (ask(WTSUserName)?, ask(WTSDomainName).unwrap_or_default());
    let here = std::env::var("COMPUTERNAME").unwrap_or_default();
    Some(if domain.is_empty() || domain.eq_ignore_ascii_case(&here) { user } else { format!("{domain}\\{user}") })
}

fn has_no_password(user: &str) -> bool {
    if user.contains('\\') {
        return false;
    }
    let (user, here, none) = (wide(user), wide("."), wide(""));
    unsafe {
        let mut token = std::ptr::null_mut();
        // Not as a network logon: `forceguest` would let any password pass there.
        if LogonUserW(user.as_ptr(), here.as_ptr(), none.as_ptr(), LOGON32_LOGON_INTERACTIVE, LOGON32_PROVIDER_DEFAULT, &mut token) != 0 {
            CloseHandle(token);
            return true;
        }
        // The empty password is right, but Windows does not take it here.
        GetLastError() == ERROR_ACCOUNT_RESTRICTION
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;

    #[test]
    fn the_answer_follows_the_account_and_is_not_asked_all_the_time() {
        let (mut w, asked) = (Watch::new(), Cell::new(0));
        let empty = |u: &str| {
            asked.set(asked.get() + 1);
            u == "free"
        };
        let user = |u: &str| Some(u.to_owned());
        // Before anybody signed in after the start.
        assert!(!w.follow(None, empty) && asked.get() == 0);
        for _ in 0..5 {
            assert!(w.follow(user("free"), empty));
        }
        assert_eq!(asked.get(), 1);
        // The screen is locked, or somebody else signs in.
        assert!(w.follow(None, empty));
        for _ in 0..5 {
            assert!(!w.follow(user("safe"), empty));
        }
        assert_eq!(asked.get(), 2, "one wrong try, not one every two seconds");
        // It got a password meanwhile.
        assert!(w.follow(user("free"), empty));
        w.asked = Instant::now().checked_sub(AGAIN + Duration::from_secs(1));
        if w.asked.is_some() {
            assert!(!w.follow(user("free"), |_| false));
        }
    }

    #[test]
    fn nobody_and_a_company_account_are_not_without_a_password() {
        assert!(!has_no_password("bc-nobody-has-this-name") && !has_no_password(r"COMPANY\ege"));
    }

    /// `cargo test this_computer -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn this_computer() {
        println!("somebody is signed in: {}, without a password: {}", signed_in().is_some(), Watch::new().is_open());
    }
}
