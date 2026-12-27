//! The black window of the privacy mode. It covers every screen for whoever sits in front of them; Windows
//! leaves it out of every recording, so the other side sees what is behind it. It runs in a process of its own,
//! which ends with the one that started it: nobody stays in front of a black screen.
use hbb_common::{bail, log, ResultType};
use std::{cell::RefCell, io::Error, mem::size_of, ptr::null_mut};
use winapi::{
    shared::{
        minwindef::{FALSE, LPARAM, LRESULT, UINT, WPARAM},
        windef::{HWND, RECT},
    },
    um::{
        handleapi::CloseHandle,
        libloaderapi::GetModuleHandleW,
        processthreadsapi::*,
        securitybaseapi::{DuplicateTokenEx, SetTokenInformation},
        synchapi::WaitForSingleObject,
        winbase::DETACHED_PROCESS,
        wingdi::{GetStockObject, BLACK_BRUSH},
        winnt::*,
        winuser::*,
    },
};

use super::win_topmost_window::{
    get_monitor_rects, PRIVACY_WINDOW_CLASS, PRIVACY_WINDOW_NAME, WM_RUSTDESK_HIDE_WINDOWS, WM_RUSTDESK_SHOW_WINDOWS,
};

pub const ARG: &str = "--privacy-window";
/// Not in any recording. Windows 10 2004 and newer.
const WDA_EXCLUDEFROMCAPTURE: u32 = 0x11;

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(Some(0)).collect()
}

/// Starts it and gives the handles of its process and thread.
pub(super) fn start() -> ResultType<(HANDLE, HANDLE)> {
    let exe = std::env::current_exe()?.to_string_lossy().to_string();
    let mut line = wide(&format!("\"{exe}\" {ARG} {}", std::process::id()));
    let (exe, mut desktop) = (wide(&exe), wide("winsta0\\default"));
    unsafe {
        let mut info: STARTUPINFOW = std::mem::zeroed();
        info.cb = size_of::<STARTUPINFOW>() as _;
        info.lpDesktop = desktop.as_mut_ptr();
        let mut made: PROCESS_INFORMATION = std::mem::zeroed();
        let mut token = high_token();
        let ok = CreateProcessAsUserW(
            token,
            exe.as_ptr(),
            line.as_mut_ptr(),
            null_mut(),
            null_mut(),
            FALSE,
            DETACHED_PROCESS,
            null_mut(),
            null_mut(),
            &mut info,
            &mut made,
        );
        let error = Error::last_os_error();
        if !token.is_null() {
            CloseHandle(std::mem::replace(&mut token, null_mut()));
        }
        if ok == FALSE {
            bail!("Failed to start the privacy window: {error}");
        }
        Ok((made.hProcess, made.hThread))
    }
}

/// The start menu and the task bar are above all usual windows. A program for accessibility may be above them,
/// and the service may give itself that right. Null means as this process, which has to be enough without it.
unsafe fn high_token() -> HANDLE {
    let (mut own, mut new) = (null_mut(), null_mut());
    if OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY, &mut own) == FALSE {
        return null_mut();
    }
    let ok = DuplicateTokenEx(own, MAXIMUM_ALLOWED, null_mut(), SecurityImpersonation, TokenPrimary, &mut new);
    CloseHandle(own);
    if ok == FALSE {
        return null_mut();
    }
    let on: u32 = 1;
    if SetTokenInformation(new, TokenUIAccess, &on as *const _ as _, size_of::<u32>() as _) == FALSE {
        log::warn!("The privacy window stays under the start menu: {}", Error::last_os_error());
    }
    new
}

thread_local! {
    static WINDOWS: RefCell<Vec<HWND>> = Default::default();
    static SHOWN: RefCell<bool> = Default::default();
}

/// The process itself. It ends together with `parent`.
pub fn run(parent: u32) {
    unsafe {
        let parent = OpenProcess(SYNCHRONIZE, FALSE, parent);
        if parent.is_null() {
            return;
        }
        let class = wide(PRIVACY_WINDOW_CLASS);
        let mut c: WNDCLASSW = std::mem::zeroed();
        c.lpfnWndProc = Some(procedure);
        c.hInstance = GetModuleHandleW(std::ptr::null());
        c.hbrBackground = GetStockObject(BLACK_BRUSH as _) as _;
        c.lpszClassName = class.as_ptr();
        RegisterClassW(&c);
        let mut covered: Vec<[i32; 4]> = Vec::new();
        let mut msg: MSG = std::mem::zeroed();
        while WaitForSingleObject(parent, 0) != 0 {
            let screens = screens();
            if screens != covered {
                // The new ones first, so that nothing shows in between.
                let new: Option<Vec<HWND>> = screens.iter().map(|r| cover(&class, r)).collect();
                let Some(new) = new else { return };
                for old in WINDOWS.with(|w| w.replace(new)) {
                    DestroyWindow(old);
                }
                covered = screens;
            }
            if SHOWN.with(|s| *s.borrow()) {
                show(true);
            }
            MsgWaitForMultipleObjects(1, &parent, FALSE, 500, QS_ALLINPUT);
            while PeekMessageW(&mut msg, null_mut(), 0, 0, PM_REMOVE) != FALSE {
                if msg.message == WM_QUIT {
                    return;
                }
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
        }
    }
}

fn screens() -> Vec<[i32; 4]> {
    let all = get_monitor_rects().unwrap_or_default();
    all.iter().map(|r: &RECT| [r.left, r.top, r.right - r.left, r.bottom - r.top]).collect()
}

/// One window over one screen. The mouse goes through it, because the other side works behind it.
unsafe fn cover(class: &[u16], r: &[i32; 4]) -> Option<HWND> {
    let name = wide(PRIVACY_WINDOW_NAME);
    let h = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT,
        class.as_ptr(),
        name.as_ptr(),
        WS_POPUP,
        r[0],
        r[1],
        r[2],
        r[3],
        null_mut(),
        null_mut(),
        GetModuleHandleW(std::ptr::null()),
        null_mut(),
    );
    if h.is_null() {
        return None;
    }
    // Without this the other side would see black, too.
    if SetLayeredWindowAttributes(h, 0, 255, LWA_ALPHA) == FALSE
        || SetWindowDisplayAffinity(h, WDA_EXCLUDEFROMCAPTURE) == FALSE
    {
        DestroyWindow(h);
        return None;
    }
    Some(h)
}

unsafe fn show(on: bool) {
    SHOWN.with(|s| *s.borrow_mut() = on);
    let all = WINDOWS.with(|w| w.borrow().clone());
    let flags = SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | if on { SWP_SHOWWINDOW } else { SWP_HIDEWINDOW };
    for h in all {
        // Again and again to the front: other windows may want to be there, too.
        SetWindowPos(h, HWND_TOPMOST, 0, 0, 0, 0, flags);
    }
}

unsafe extern "system" fn procedure(h: HWND, msg: UINT, w: WPARAM, l: LPARAM) -> LRESULT {
    match msg {
        WM_RUSTDESK_SHOW_WINDOWS => show(true),
        WM_RUSTDESK_HIDE_WINDOWS => show(false),
        WM_CLOSE => {}
        WM_NCHITTEST => return HTTRANSPARENT,
        _ => return DefWindowProcW(h, msg, w, l),
    }
    0
}