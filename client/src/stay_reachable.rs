//! Keeps this device reachable for days: the computer does not go to sleep by itself, and the
//! registration at the ID server is renewed at once after sleep and after a long silence.
use crate::RendezvousMediator;
use hbb_common::{
    config::{get_online_state, option2bool, Config},
    log,
};
use std::{
    sync::Once,
    time::{Duration, Instant, SystemTime},
};

/// On unless the user turns it off. Only used while the computer has mains power.
#[cfg(windows)]
pub const OPTION_STAY_AWAKE: &str = "enable-stay-awake";
const TICK: Duration = Duration::from_secs(5);
/// A tick that takes this long means that the device slept.
const SLEPT: Duration = Duration::from_secs(30);
const OFFLINE_LIMIT: Duration = Duration::from_secs(180);

#[derive(Default)]
struct Registration {
    offline_since: Option<Instant>,
}

impl Registration {
    /// Whether to register again now.
    fn must_renew(&mut self, tick: Duration, online: bool, now: Instant) -> bool {
        if tick >= SLEPT {
            self.offline_since = None;
            return true;
        }
        if online {
            self.offline_since = None;
            return false;
        }
        let since = *self.offline_since.get_or_insert(now);
        if now.saturating_duration_since(since) < OFFLINE_LIMIT {
            return false;
        }
        self.offline_since = None;
        true
    }
}

#[cfg(windows)]
fn on_mains_power() -> bool {
    use windows::Win32::System::Power::{GetSystemPowerStatus, SYSTEM_POWER_STATUS};
    let mut s = SYSTEM_POWER_STATUS::default();
    // 0 is battery, 1 is mains, 255 is unknown (a desktop computer).
    unsafe { GetSystemPowerStatus(&mut s) }.is_err() || s.ACLineStatus != 0
}

fn run() {
    let mut registration = Registration::default();
    let mut server = crate::server_addr::Chooser::default();
    let mut last = SystemTime::now();
    let mut last_link_hb = SystemTime::now();
    #[cfg(windows)]
    let mut awake: Option<crate::platform::WakeLock> = None;
    loop {
        std::thread::sleep(TICK);
        let stopped = option2bool("stop-service", &Config::get_option("stop-service"));
        #[cfg(windows)]
        {
            let want = !stopped
                && option2bool(OPTION_STAY_AWAKE, &Config::get_option(OPTION_STAY_AWAKE))
                && on_mains_power();
            if want != awake.is_some() {
                log::info!("keep the computer awake: {want}");
                // The screen may still turn off.
                awake = want.then(|| crate::platform::WakeLock::new(false, true, false));
            }
        }
        if server.tick() {
            registration.offline_since = None;
            RendezvousMediator::restart();
        }
        let now = SystemTime::now();
        let tick = now.duration_since(last).unwrap_or(TICK);
        last = now;
        if !stopped {
            if tick >= SLEPT {
                log::info!("wake from sleep detected ({}s), refreshing ByteLink", tick.as_secs());
                crate::link::notify_network_change();
                last_link_hb = now;
            } else if now.duration_since(last_link_hb).unwrap_or(Duration::ZERO) >= Duration::from_secs(600) {
                last_link_hb = now;
                crate::link::heartbeat_async();
            }
        }
        if stopped || Config::get_option("custom-rendezvous-server").is_empty() {
            registration.offline_since = None;
            continue;
        }
        if registration.must_renew(tick, get_online_state() > 0, Instant::now()) {
            log::info!("register again, last check {}s ago", tick.as_secs());
            RendezvousMediator::restart();
        }
    }
}

pub fn start() {
    static START: Once = Once::new();
    START.call_once(|| {
        std::thread::spawn(run);
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn renews_after_sleep_and_after_a_long_silence_only() {
        let mut r = Registration::default();
        let t = Instant::now();
        assert!(!r.must_renew(TICK, true, t));
        assert!(r.must_renew(Duration::from_secs(3600), true, t));
        assert!(!r.must_renew(TICK, false, t));
        assert!(!r.must_renew(TICK, false, t + OFFLINE_LIMIT / 2));
        assert!(r.must_renew(TICK, false, t + OFFLINE_LIMIT));
        // The next try waits for the whole limit again.
        assert!(!r.must_renew(TICK, false, t + OFFLINE_LIMIT + TICK));
        // A moment online starts the count again.
        assert!(!r.must_renew(TICK, true, t + OFFLINE_LIMIT * 2));
        assert!(!r.must_renew(TICK, false, t + OFFLINE_LIMIT * 3));
    }
}
