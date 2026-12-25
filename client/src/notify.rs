//! Notifications of Windows under the own name and icon.
use hbb_common::{log, ResultType};
use std::sync::Once;
use tauri_winrt_notification::{Sound, Toast};
use winreg::{enums::HKEY_CURRENT_USER, RegKey};

/// Windows takes the name and the icon of a notification from here.
fn register() -> ResultType<()> {
    let path = format!(r"Software\Classes\AppUserModelId\{}", crate::get_app_name());
    let (key, _) = RegKey::predef(HKEY_CURRENT_USER).create_subkey(path)?;
    key.set_value("DisplayName", &"Byte Connect")?;
    let icon = std::env::current_exe()?.with_file_name(r"data\flutter_assets\assets\icon.png");
    if icon.is_file() {
        key.set_value("IconUri", &icon.to_string_lossy().to_string())?;
    }
    Ok(())
}

pub fn show(title: &str, text: &str) {
    static REGISTER: Once = Once::new();
    REGISTER.call_once(|| {
        if let Err(e) = register() {
            log::error!("notifications: {e}");
        }
    });
    let done = Toast::new(&crate::get_app_name())
        .title(title)
        .text1(text)
        .sound(Some(Sound::IM))
        .on_activated(|| {
            crate::platform::windows::show_main_window();
            let event = serde_json::json!({ "name": "notification_clicked" }).to_string();
            crate::flutter::push_global_event(crate::flutter::APP_TYPE_MAIN, event);
            Ok(())
        })
        .show();
    if let Err(e) = done {
        log::error!("notification: {e}");
    }
}

/// While the window is in front, the sound alone is enough.
pub fn sound() {
    #[link(name = "winmm")]
    extern "system" {
        fn PlaySoundW(name: *const u16, module: isize, flags: u32) -> i32;
    }
    const SND_ASYNC: u32 = 1;
    const SND_NODEFAULT: u32 = 2;
    const SND_ALIAS: u32 = 0x10000;
    let name: Vec<u16> = "Notification.IM\0".encode_utf16().collect();
    let other: Vec<u16> = "SystemNotification\0".encode_utf16().collect();
    unsafe {
        if PlaySoundW(name.as_ptr(), 0, SND_ALIAS | SND_ASYNC | SND_NODEFAULT) == 0 {
            PlaySoundW(other.as_ptr(), 0, SND_ALIAS | SND_ASYNC);
        }
    }
}
