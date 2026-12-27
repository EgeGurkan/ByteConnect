//! Alt+Tab, the Windows key and their like belong to the remote computer while its window has the keyboard.
//! Windows gives them to nobody, so a hook takes them first. All other keys go their usual way.
//! Alt itself goes this way too: left alone, it opens the menu of the window, which swallows the next key.
use std::sync::{
    atomic::{AtomicI32, AtomicU32, Ordering::SeqCst},
    Once,
};
use windows_sys::Win32::{
    Foundation::{LPARAM, LRESULT, WPARAM},
    System::Threading::GetCurrentProcessId,
    UI::{
        Input::KeyboardAndMouse::*,
        WindowsAndMessaging::*,
    },
};

static TARGET: AtomicI32 = AtomicI32::new(0);
/// Which keys went over there, one bit each, so that the key-up follows them.
static TAKEN: AtomicU32 = AtomicU32::new(0);

/// `whose` is the session that asks. It does not end what another one took over.
pub fn set(target: i32, whose: i32) {
    if target == 0 {
        if TARGET.compare_exchange(whose, 0, SeqCst, SeqCst).is_ok() {
            TAKEN.store(0, SeqCst);
        }
        return;
    }
    // What another session held is up again over there.
    if TARGET.swap(target, SeqCst) != target {
        TAKEN.store(0, SeqCst);
    }
    static START: Once = Once::new();
    START.call_once(|| {
        std::thread::spawn(|| unsafe {
            let hook = SetWindowsHookExW(WH_KEYBOARD_LL, Some(on_key), std::ptr::null_mut(), 0);
            if hook.is_null() {
                return;
            }
            let mut m: MSG = std::mem::zeroed();
            while GetMessageW(&mut m, std::ptr::null_mut(), 0, 0) > 0 {}
        });
    });
}

const ALT: u32 = 16 | 32;

/// The bit of a key that may be taken, and its number on the keyboard.
fn known(vk: u16) -> Option<(u32, u16)> {
    match vk {
        VK_LWIN => Some((1, 0xe05b)),
        VK_RWIN => Some((2, 0xe05c)),
        VK_TAB => Some((4, 0x0f)),
        VK_ESCAPE => Some((8, 0x01)),
        VK_LMENU => Some((16, 0x38)),
        VK_RMENU => Some((32, 0xe038)),
        _ => None,
    }
}

/// The same for a key that Windows would keep now.
fn ours(vk: u16, alt: bool, ctrl: bool) -> Option<(u32, u16)> {
    known(vk).filter(|_| match vk {
        VK_TAB => alt,
        VK_ESCAPE => alt || ctrl,
        // Windows makes AltGr out of Ctrl and this one. It opens no menu.
        VK_RMENU => !ctrl,
        _ => true,
    })
}

fn in_front() -> bool {
    unsafe {
        let mut pid = 0;
        GetWindowThreadProcessId(GetForegroundWindow(), &mut pid);
        pid == GetCurrentProcessId()
    }
}

unsafe extern "system" fn on_key(code: i32, w: WPARAM, l: LPARAM) -> LRESULT {
    let target = TARGET.load(SeqCst);
    if code == HC_ACTION as i32 && target != 0 {
        let k = unsafe { &*(l as *const KBDLLHOOKSTRUCT) };
        let (vk, down) = (k.vkCode as u16, w as u32 == WM_KEYDOWN || w as u32 == WM_SYSKEYDOWN);
        let ctrl = unsafe { GetAsyncKeyState(VK_CONTROL as i32) } < 0;
        // Windows does not know about an Alt that was taken.
        let alt = k.flags & LLKHF_ALTDOWN != 0 || TAKEN.load(SeqCst) & ALT != 0;
        let number = ours(vk, alt, ctrl);
        if down {
            if let Some((bit, number)) = number.filter(|_| in_front()) {
                TAKEN.fetch_or(bit, SeqCst);
                crate::key(target, number, true);
                return 1;
            }
        } else if let Some((bit, number)) = known(vk) {
            if TAKEN.fetch_and(!bit, SeqCst) & bit != 0 {
                crate::key(target, number, false);
                return 1;
            }
        }
    }
    unsafe { CallNextHookEx(std::ptr::null_mut(), code, w, l) }
}

/// The language and the kind of the keyboard, as Windows numbers them.
pub fn layout() -> u32 {
    let l = unsafe { GetKeyboardLayout(GetWindowThreadProcessId(GetForegroundWindow(), std::ptr::null_mut())) } as usize as u32;
    let (language, device) = (l & 0xffff, l >> 16);
    // Turkish F is the second kind of its language, which Windows writes as F014 there.
    if language == 0x041f && device == 0xf014 { 0x1041f } else { language }
}

#[test]
fn only_the_keys_that_windows_keeps_are_taken() {
    assert_eq!(ours(VK_TAB, false, false), None);
    assert_eq!(ours(VK_TAB, true, false), Some((4, 0x0f)));
    assert_eq!(ours(VK_ESCAPE, false, false), None);
    assert_eq!(ours(VK_ESCAPE, false, true), Some((8, 0x01)));
    assert_eq!(ours(VK_LWIN, false, false), Some((1, 0xe05b)));
    assert_eq!(ours(VK_LMENU, false, true), Some((16, 0x38)));
    assert_eq!((ours(VK_RMENU, false, false), ours(VK_RMENU, false, true)), (Some((32, 0xe038)), None));
    assert_eq!(ours(0x41, true, true), None);
}