//! The window starts with Windows and waits in the notification area, unless the user turns it off.
use hbb_common::{
    config::{option2bool, LocalConfig},
    log, ResultType,
};
use std::path::PathBuf;
use winreg::{enums::*, RegKey};

pub const OPTION_START_WITH_WINDOWS: &str = "enable-start-with-windows";
pub const OPTION_START_HIDDEN: &str = "enable-start-hidden";
pub const ARG_HIDDEN: &str = "--start-hidden";
/// After an update the window comes back as it was: in the notification area, minimized or open.
pub const ARG_MINIMIZED: &str = "--start-minimized";
/// Open, but not in front of what the user is doing.
pub const ARG_SHOWN: &str = "--start-shown";
pub const START_ARGS: [&str; 3] = [ARG_HIDDEN, ARG_MINIMIZED, ARG_SHOWN];
/// The single file that the user keeps. It unpacks this program and tells it where it is.
pub const LAUNCHER_ENV: &str = "BYTECONNECT_LAUNCHER";
const RUN: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";

/// Nothing when the program was installed or started from its unpacked folder.
pub fn single_file() -> Option<PathBuf> {
    // The installed program inherits the name when the single file installed it or brought it up to date.
    // Windows would then start that file, which the service does not talk to.
    if crate::platform::is_cur_exe_the_installed() {
        return None;
    }
    std::env::var_os(LAUNCHER_ENV).map(PathBuf::from).filter(|p| p.is_file())
}

fn launcher() -> Option<PathBuf> {
    single_file().or_else(|| std::env::current_exe().ok())
}

fn command(exe: &str, hidden: bool) -> String {
    if hidden {
        format!("\"{exe}\" {ARG_HIDDEN}")
    } else {
        format!("\"{exe}\"")
    }
}

/// Brings the entry of this user in line with the settings.
pub fn apply() {
    let on = |k: &str| option2bool(k, &LocalConfig::get_option(k));
    if let Err(e) = write(on(OPTION_START_WITH_WINDOWS), on(OPTION_START_HIDDEN)) {
        log::error!("start with Windows: {e}");
    }
}

fn write(enabled: bool, hidden: bool) -> ResultType<()> {
    // The installed program has the entry, not a second copy that somebody opens once.
    if crate::platform::is_installed() && !crate::platform::is_cur_exe_the_installed() {
        return Ok(());
    }
    let (key, _) = RegKey::predef(HKEY_CURRENT_USER).create_subkey(RUN)?;
    let name = crate::get_app_name();
    let old: Option<String> = key.get_value(&name).ok();
    let new = launcher().filter(|_| enabled).map(|p| command(&p.to_string_lossy(), hidden));
    match new {
        Some(new) if old.as_ref() != Some(&new) => key.set_value(&name, &new)?,
        None if old.is_some() => key.delete_value(&name)?,
        _ => {}
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_path_with_spaces_stays_one_path() {
        assert_eq!(super::command(r"D:\Byte Connect\a.exe", true), "\"D:\\Byte Connect\\a.exe\" --start-hidden");
        assert_eq!(super::command("a.exe", false), "\"a.exe\"");
    }
}
