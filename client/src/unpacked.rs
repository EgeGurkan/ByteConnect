//! The single file unpacks the program into a folder of the user and runs it from there. Once the program
//! is installed nobody needs that folder any more, so the installed one removes it.
use hbb_common::log;
use std::{
    path::{Path, PathBuf},
    time::Duration,
};

/// Kept in sync with `libs/portable/src/main.rs`.
const FOLDER: &str = "Portable";
/// Renamed, and on its way out.
const LEAVING: &str = "Portable.old";
/// Written last, and again at every start of the single file.
const META: &str = "meta.toml";

fn age(p: &Path) -> Option<Duration> {
    std::fs::metadata(p).ok()?.modified().ok()?.elapsed().ok()
}

/// Whether the single file is unpacking, or starts what it unpacked, at this moment.
fn is_in_use(dir: &Path) -> bool {
    match age(&dir.join(META)) {
        Some(t) => t < Duration::from_secs(10),
        None => age(dir).map_or(true, |t| t < Duration::from_secs(600)),
    }
}

/// Returns whether nothing is left. A folder whose program still runs cannot be renamed, and stays whole.
fn remove(home: &Path) -> bool {
    let (dir, old) = (home.join(FOLDER), home.join(LEAVING));
    std::fs::remove_dir_all(&old).ok();
    if dir.is_dir() && !old.exists() && !is_in_use(&dir) && std::fs::rename(&dir, &old).is_ok() {
        std::fs::remove_dir_all(&old).ok();
    }
    !dir.exists() && !old.exists()
}

/// The service talks to the installed program only. A second copy beside it would be an empty one without a
/// connection, so it opens the installed one and ends. Returns whether it did. A newer copy stays: with it
/// the user can bring the installed one up to date.
pub fn give_way(args: &[String]) -> bool {
    use crate::platform::windows::{get_install_info, get_reg, is_cur_exe_the_installed, is_installed};
    if !is_installed() || is_cur_exe_the_installed() || !is_as_new(&get_reg("DisplayVersion"), crate::VERSION) {
        return false;
    }
    let (_, _, _, exe) = get_install_info();
    let mut cmd = std::process::Command::new(exe);
    cmd.args(args).env_remove(crate::autostart::LAUNCHER_ENV).env_remove("RUSTDESK_APPNAME");
    match cmd.spawn() {
        Ok(child) => {
            // The user started this one, so the other one may come to the front.
            unsafe { winapi::um::winuser::AllowSetForegroundWindow(child.id()) };
            true
        }
        Err(e) => {
            log::error!("The installed program does not start: {e}");
            false
        }
    }
}

fn is_as_new(installed: &str, own: &str) -> bool {
    use hbb_common::get_version_number;
    !installed.is_empty() && get_version_number(installed) >= get_version_number(own)
}

/// The installer itself runs from that folder and needs a moment to end.
pub fn clean_up() {
    if !crate::platform::is_cur_exe_the_installed() {
        return;
    }
    let Some(home) = std::env::var_os("LOCALAPPDATA").map(|d| PathBuf::from(d).join(crate::get_app_name())) else {
        return;
    };
    if !home.is_dir() {
        return;
    }
    std::thread::spawn(move || {
        for _ in 0..30 {
            if remove(&home) {
                return;
            }
            std::thread::sleep(Duration::from_secs(4));
        }
        log::info!("The unpacked files are still in use, the next start removes them");
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    fn home(name: &str) -> PathBuf {
        let home = std::env::temp_dir().join(format!("bc-unpacked-{name}-{}", std::process::id()));
        for f in ["Portable/data", "config"] {
            std::fs::create_dir_all(home.join(f)).unwrap();
            std::fs::write(home.join(f).join("x"), "x").unwrap();
        }
        home
    }

    fn unpacked_at(dir: &Path, ago: u64) {
        std::fs::write(dir.join(META), "").unwrap();
        let f = std::fs::OpenOptions::new().write(true).open(dir.join(META)).unwrap();
        f.set_modified(std::time::SystemTime::now() - Duration::from_secs(ago)).unwrap();
    }

    #[test]
    fn a_copy_gives_way_unless_it_is_newer() {
        assert!(is_as_new("1.7.16", "1.7.16") && is_as_new("1.8.0", "1.7.16"));
        assert!(!is_as_new("1.7.9", "1.7.16") && !is_as_new("", "1.7.16"));
    }

    #[test]
    fn only_the_unpacked_files_go() {
        let home = home("all");
        unpacked_at(&home.join("Portable"), 60);
        assert!(remove(&home) && remove(&home));
        assert!(!home.join("Portable").exists() && home.join("config/x").is_file());
        std::fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn a_program_that_starts_or_runs_keeps_all_its_files() {
        let home = home("busy");
        let (dir, file) = (home.join("Portable"), home.join("Portable/data/x"));
        unpacked_at(&dir, 1);
        assert!(!remove(&home) && file.is_file(), "it starts");
        unpacked_at(&dir, 60);
        let open = std::fs::File::open(&file).unwrap();
        assert!(!remove(&home) && file.is_file(), "it runs");
        drop(open);
        assert!(remove(&home));
        std::fs::remove_dir_all(home).unwrap();
    }
}
