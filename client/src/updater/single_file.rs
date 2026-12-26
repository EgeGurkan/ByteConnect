//! Replaces the single file that the user keeps, when the program is not installed.
use hbb_common::{bail, log, ResultType};
use std::path::{Path, PathBuf};

fn beside(launcher: &Path, ending: &str) -> PathBuf {
    let mut name = launcher.file_stem().unwrap_or_default().to_os_string();
    name.push(ending);
    launcher.with_file_name(name)
}

/// A virus scanner looks into a new program for a moment. Nobody can move the file meanwhile.
fn rename(from: &Path, to: &Path) -> std::io::Result<()> {
    let mut tries = 40;
    loop {
        match std::fs::rename(from, to) {
            Err(_) if tries > 0 => {
                tries -= 1;
                std::thread::sleep(std::time::Duration::from_millis(250));
            }
            result => return result,
        }
    }
}

/// The old file stays until the new one is in its place, so that a failure leaves a working program.
fn replace(launcher: &Path, new_file: &Path, sha256: &str) -> ResultType<PathBuf> {
    let (next, old) = (beside(launcher, ".new.exe"), beside(launcher, ".old.exe"));
    let copied = std::fs::copy(new_file, &next)
        .map_err(Into::into)
        .and_then(|_| super::download::verify_file_sha256(&next, sha256));
    if let Err(err) = copied {
        std::fs::remove_file(&next).ok();
        return Err(err);
    }
    std::fs::remove_file(&old).ok();
    let moved = rename(launcher, &old).and_then(|_| {
        rename(&next, launcher).map_err(|err| {
            rename(&old, launcher).ok();
            err
        })
    });
    if let Err(err) = moved {
        std::fs::remove_file(&next).ok();
        return Err(err.into());
    }
    Ok(old)
}

/// Removes leftovers from an earlier single-file self-update after the old process has exited.
pub(crate) fn cleanup_old_files() {
    if let Some(launcher) = crate::autostart::single_file() {
        cleanup_beside(&launcher);
    }
}

fn cleanup_beside(launcher: &Path) {
    for ending in [".old.exe", ".new.exe"] {
        let p = beside(launcher, ending);
        if p.is_file() {
            std::fs::remove_file(&p).ok();
        }
    }
}

/// Ends this program when it succeeds: the new file stops what is left of it and starts again.
pub fn replace_and_restart(new_file: &Path, sha256: &str) -> ResultType<()> {
    let Some(launcher) = crate::autostart::single_file() else {
        bail!("The program was not started from its single file");
    };
    let start_arg = crate::platform::windows::main_window_start_arg();
    let old = replace(&launcher, new_file, sha256)?;
    let mut command = std::process::Command::new(&launcher);
    command.arg(start_arg);
    if let Err(err) = command.spawn() {
        std::fs::remove_file(&launcher).ok();
        rename(&old, &launcher).ok();
        return Err(err.into());
    }
    log::info!("Updated {}", launcher.display());
    std::fs::remove_file(&old).ok();
    super::remove_update_file(new_file);
    std::process::exit(0);
}

#[cfg(test)]
mod tests {
    use super::*;
    // SHA-256 of "new".
    const NEW: &str = "11507a0e2f5e69d5dfa40a62a1bd7b6ee57e6bcd85c67c9b8431b36fff21c437";

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("bc-single-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("Byte Connect.exe"), "old").unwrap();
        std::fs::write(dir.join("download"), "new").unwrap();
        dir
    }

    #[test]
    fn the_new_file_takes_the_place_of_the_old_one() {
        let dir = folder("ok");
        let launcher = dir.join("Byte Connect.exe");
        let old = replace(&launcher, &dir.join("download"), NEW).unwrap();
        assert_eq!(std::fs::read_to_string(&launcher).unwrap(), "new");
        assert_eq!(std::fs::read_to_string(old).unwrap(), "old");
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_file_that_somebody_reads_is_replaced_later() {
        use std::os::windows::fs::OpenOptionsExt;
        let dir = folder("busy");
        let launcher = dir.join("Byte Connect.exe");
        // Reading is shared, moving is not.
        let reader = std::fs::OpenOptions::new().read(true).share_mode(1).open(&launcher).unwrap();
        let end = std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(600));
            drop(reader);
        });
        replace(&launcher, &dir.join("download"), NEW).unwrap();
        end.join().unwrap();
        assert_eq!(std::fs::read_to_string(&launcher).unwrap(), "new");
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_wrong_file_changes_nothing() {
        let dir = folder("bad");
        let launcher = dir.join("Byte Connect.exe");
        assert!(replace(&launcher, &dir.join("download"), &"0".repeat(64)).is_err());
        assert_eq!(std::fs::read_to_string(&launcher).unwrap(), "old");
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 2);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn leftover_old_and_new_files_are_cleaned_up() {
        let dir = folder("cleanup");
        let launcher = dir.join("Byte Connect.exe");
        let old = beside(&launcher, ".old.exe");
        let next = beside(&launcher, ".new.exe");
        std::fs::write(&old, "old").unwrap();
        std::fs::write(&next, "new").unwrap();
        cleanup_beside(&launcher);
        assert!(!old.exists() && !next.exists() && launcher.exists());
        std::fs::remove_dir_all(dir).unwrap();
    }
}
