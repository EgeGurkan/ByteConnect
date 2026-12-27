//! The speaker of this computer is off for as long as somebody is connected who wants to hear its sound
//! alone. What programs play still goes to them: Windows records it before the switch.
use hbb_common::{anyhow::Result, log};
use std::{collections::HashSet, sync::Mutex};
use windows::Win32::{
    Media::Audio::{eConsole, eRender, Endpoints::IAudioEndpointVolume, IMMDeviceEnumerator, MMDeviceEnumerator},
    System::Com::{CoCreateInstance, CoInitializeEx, CoTaskMemFree, CLSCTX_ALL, COINIT_MULTITHREADED},
};
use windows::core::{HSTRING, PCWSTR};

lazy_static::lazy_static! {
    static ref WANTED: Mutex<HashSet<i32>> = Default::default();
    /// The device that was turned off here.
    static ref OFF: Mutex<Option<HSTRING>> = Default::default();
}

/// A connection asks for it, or does not any more.
pub fn quiet(conn: i32, on: bool) {
    let changed = {
        let mut wanted = WANTED.lock().unwrap();
        if on { wanted.insert(conn) } else { wanted.remove(&conn) }
    };
    if changed {
        std::thread::spawn(settle);
    }
}

fn settle() {
    // One after the other, each with what is wanted by then.
    let mut off = OFF.lock().unwrap();
    let wanted = !WANTED.lock().unwrap().is_empty();
    if wanted == off.is_some() {
        return;
    }
    match if wanted { turn_off() } else { turn_on(off.take()) } {
        Ok(device) => *off = device,
        Err(e) => log::info!("speaker stays as it is: {e}"),
    }
}

fn turn_off() -> Result<Option<HSTRING>> {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let all: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        let device = all.GetDefaultAudioEndpoint(eRender, eConsole)?;
        let volume: IAudioEndpointVolume = device.Activate(CLSCTX_ALL, None)?;
        // Off already, so nobody has to turn it on again later.
        if volume.GetMute()?.as_bool() {
            return Ok(None);
        }
        let id = device.GetId()?;
        let name = HSTRING::from_wide(id.as_wide());
        CoTaskMemFree(Some(id.0 as _));
        volume.SetMute(true, std::ptr::null())?;
        Ok(Some(name))
    }
}

fn turn_on(device: Option<HSTRING>) -> Result<Option<HSTRING>> {
    let Some(device) = device else { return Ok(None) };
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
        let all: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        let volume: IAudioEndpointVolume = all.GetDevice(PCWSTR(device.as_ptr()))?.Activate(CLSCTX_ALL, None)?;
        volume.SetMute(false, std::ptr::null())?;
    }
    Ok(None)
}

/// The program ends. No output from here on.
pub fn give_back() {
    if let Ok(mut off) = OFF.try_lock() {
        let _ = turn_on(off.take());
    }
}