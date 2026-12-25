//! Windows draws the menu of a tray icon as it always did: small rows close together. This one gets the
//! look of the other menus of the app: a quiet ground, plain rows with some air and a rounded mark, in
//! light or dark.
use hbb_common::config::LocalConfig;
use std::{
    mem::{size_of, transmute, zeroed},
    ptr::null_mut,
    sync::{
        atomic::{AtomicIsize, Ordering::SeqCst},
        Mutex,
    },
};
use winapi::{
    shared::{minwindef::*, windef::*},
    um::{
        libloaderapi::{GetProcAddress, LoadLibraryExA, LOAD_LIBRARY_SEARCH_SYSTEM32},
        processthreadsapi::GetCurrentThreadId,
        wingdi::*,
        winuser::*,
    },
};
use winreg::{enums::HKEY_CURRENT_USER, RegKey};

const ROW: i32 = 34;
const LINE: i32 = 9;
const SIDE: i32 = 16;

struct Look {
    frame: COLORREF,
    ground: COLORREF,
    mark: COLORREF,
    line: COLORREF,
    text: COLORREF,
}

const LIGHT: Look = Look { frame: 0xDAD6D6, ground: 0xF9F9F9, mark: 0xE9E9E9, line: 0xE2DEDE, text: 0x1B1B1B };
const DARK: Look = Look { frame: 0x4D4848, ground: 0x2E2C2C, mark: 0x403E3E, line: 0x494545, text: 0xF8F4F1 };

/// The texts of the rows in their order. A line between two of them has none.
static ROWS: Mutex<Vec<Option<Vec<u16>>>> = Mutex::new(Vec::new());
/// What handled the messages of the window before.
static BEFORE: AtomicIsize = AtomicIsize::new(0);
static FONT: AtomicIsize = AtomicIsize::new(0);
static GROUNDS: [AtomicIsize; 2] = [AtomicIsize::new(0), AtomicIsize::new(0)];

/// What the user chose in the app, else what Windows shows.
fn is_dark() -> bool {
    match LocalConfig::get_option("theme").as_str() {
        "dark" => true,
        "light" => false,
        _ => RegKey::predef(HKEY_CURRENT_USER)
            .open_subkey(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize")
            .and_then(|k| k.get_value::<u32, _>("AppsUseLightTheme"))
            .map_or(false, |light| light == 0),
    }
}

fn scaled(n: i32) -> i32 {
    n * unsafe { GetDpiForSystem() } as i32 / 96
}

/// The one that Windows uses for menus.
unsafe fn font() -> HFONT {
    if FONT.load(SeqCst) == 0 {
        let mut all: NONCLIENTMETRICSW = zeroed();
        all.cbSize = size_of::<NONCLIENTMETRICSW>() as _;
        SystemParametersInfoW(SPI_GETNONCLIENTMETRICS, all.cbSize, &mut all as *mut _ as _, 0);
        FONT.store(CreateFontIndirectW(&all.lfMenuFont) as _, SeqCst);
    }
    FONT.load(SeqCst) as _
}

/// The frame of the menu, which Windows draws, has to be light or dark too.
unsafe fn prepare(menu: HMENU, dark: bool) {
    let theme = LoadLibraryExA(b"uxtheme.dll\0".as_ptr() as _, null_mut(), LOAD_LIBRARY_SEARCH_SYSTEM32);
    if !theme.is_null() {
        // Without names, but the same since 2019: SetPreferredAppMode and FlushMenuThemes.
        let (mode, flush) = (GetProcAddress(theme, 135 as _), GetProcAddress(theme, 136 as _));
        if !mode.is_null() && !flush.is_null() {
            transmute::<_, extern "system" fn(i32) -> i32>(mode)(if dark { 2 } else { 3 });
            transmute::<_, extern "system" fn()>(flush)();
        }
    }
    let ground = &GROUNDS[dark as usize];
    if ground.load(SeqCst) == 0 {
        ground.store(CreateSolidBrush(if dark { DARK } else { LIGHT }.ground) as _, SeqCst);
    }
    let mut info: MENUINFO = zeroed();
    info.cbSize = size_of::<MENUINFO>() as _;
    info.fMask = MIM_BACKGROUND;
    info.hbrBack = ground.load(SeqCst) as _;
    SetMenuInfo(menu, &info);
}

/// Windows 11 rounds the corners of the menus that it draws itself. This one has to be asked for.
unsafe fn round(menu: HWND, look: &Look) {
    let dwm = LoadLibraryExA(b"dwmapi.dll\0".as_ptr() as _, null_mut(), LOAD_LIBRARY_SEARCH_SYSTEM32);
    if menu.is_null() || dwm.is_null() {
        return;
    }
    let set = GetProcAddress(dwm, b"DwmSetWindowAttribute\0".as_ptr() as _);
    if !set.is_null() {
        let set: extern "system" fn(HWND, u32, *const u32, u32) -> i32 = transmute(set);
        const CORNERS: u32 = 33;
        const FRAME: u32 = 34;
        const ROUND: u32 = 2;
        set(menu, CORNERS, &ROUND, 4);
        set(menu, FRAME, &look.frame, 4);
    }
}

/// The window in which Windows shows the menu of this thread.
unsafe fn shown() -> HWND {
    let class: Vec<u16> = "#32768\0".encode_utf16().collect();
    let mut window = null_mut();
    loop {
        window = FindWindowExW(null_mut(), window, class.as_ptr(), null_mut());
        if window.is_null() || GetWindowThreadProcessId(window, null_mut()) == GetCurrentThreadId() {
            return window;
        }
    }
}

unsafe fn measure(window: HWND, m: &mut MEASUREITEMSTRUCT) {
    let rows = ROWS.lock().unwrap();
    let Some(Some(text)) = rows.get(m.itemData as usize) else {
        m.itemHeight = scaled(LINE) as _;
        return;
    };
    let dc = GetDC(window);
    let old = SelectObject(dc, font() as _);
    let mut size: SIZE = zeroed();
    GetTextExtentPoint32W(dc, text.as_ptr(), text.len() as _, &mut size);
    SelectObject(dc, old);
    ReleaseDC(window, dc);
    m.itemHeight = scaled(ROW) as _;
    // Windows adds the place for a check mark.
    let wide = (size.cx + 2 * scaled(SIDE)).max(scaled(150));
    m.itemWidth = (wide - GetSystemMetrics(SM_CXMENUCHECK)).max(1) as _;
}

unsafe fn paint(d: &DRAWITEMSTRUCT, look: &Look) {
    let fill = |r: &RECT, color: COLORREF| {
        let brush = CreateSolidBrush(color);
        FillRect(d.hDC, r, brush);
        DeleteObject(brush as _);
    };
    let mut r = d.rcItem;
    fill(&r, look.ground);
    let rows = ROWS.lock().unwrap();
    let Some(Some(text)) = rows.get(d.itemData as usize) else {
        let middle = (r.top + r.bottom) / 2;
        fill(&RECT { left: r.left + scaled(10), right: r.right - scaled(10), top: middle, bottom: middle + scaled(1) }, look.line);
        return;
    };
    if d.itemState & ODS_SELECTED != 0 {
        let brush = CreateSolidBrush(look.mark);
        let old = (SelectObject(d.hDC, brush as _), SelectObject(d.hDC, GetStockObject(NULL_PEN as _)));
        let (x, y, round) = (scaled(4), scaled(2), scaled(9));
        RoundRect(d.hDC, r.left + x, r.top + y, r.right - x + 1, r.bottom - y + 1, round, round);
        SelectObject(d.hDC, old.1);
        SelectObject(d.hDC, old.0);
        DeleteObject(brush as _);
    }
    let old = SelectObject(d.hDC, font() as _);
    SetBkMode(d.hDC, TRANSPARENT as _);
    SetTextColor(d.hDC, look.text);
    r.left += scaled(SIDE);
    DrawTextW(d.hDC, text.as_ptr(), text.len() as _, &mut r, DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX);
    SelectObject(d.hDC, old);
}

unsafe extern "system" fn handle(window: HWND, message: UINT, w: WPARAM, l: LPARAM) -> LRESULT {
    match message {
        WM_INITMENUPOPUP => prepare(w as _, is_dark()),
        WM_MEASUREITEM if l != 0 && (*(l as *const MEASUREITEMSTRUCT)).CtlType == ODT_MENU => {
            measure(window, &mut *(l as *mut MEASUREITEMSTRUCT));
            return TRUE as _;
        }
        WM_DRAWITEM if l != 0 && (*(l as *const DRAWITEMSTRUCT)).CtlType == ODT_MENU => {
            let d = &*(l as *const DRAWITEMSTRUCT);
            let look = if is_dark() { &DARK } else { &LIGHT };
            // The window of the menu is there only now.
            if d.itemAction & ODA_DRAWENTIRE != 0 && d.itemData == 0 {
                round(shown(), look);
            }
            paint(d, look);
            return TRUE as _;
        }
        _ => {}
    }
    CallWindowProcW(transmute(BEFORE.load(SeqCst)), window, message, w, l)
}

/// `window` is the one that owns the icon and gets the messages of its `menu`.
pub fn dress(window: isize, menu: isize) {
    let (window, menu) = (window as HWND, menu as HMENU);
    let mut rows = vec![];
    unsafe {
        for i in 0..GetMenuItemCount(menu).max(0) {
            let mut text = vec![0u16; 200];
            let mut item: MENUITEMINFOW = zeroed();
            item.cbSize = size_of::<MENUITEMINFOW>() as _;
            item.fMask = MIIM_FTYPE | MIIM_STRING;
            item.dwTypeData = text.as_mut_ptr();
            item.cch = text.len() as _;
            if GetMenuItemInfoW(menu, i as _, TRUE, &mut item) == 0 {
                return;
            }
            text.truncate(item.cch as _);
            rows.push((item.fType & MFT_SEPARATOR == 0).then(|| text));
            item.fMask = MIIM_FTYPE | MIIM_DATA;
            item.fType |= MFT_OWNERDRAW;
            item.dwItemData = i as _;
            SetMenuItemInfoW(menu, i as _, TRUE, &item);
        }
        *ROWS.lock().unwrap() = rows;
        if BEFORE.load(SeqCst) == 0 {
            // First, because the next message may come at once.
            BEFORE.store(GetWindowLongPtrW(window, GWLP_WNDPROC) as _, SeqCst);
            SetWindowLongPtrW(window, GWLP_WNDPROC, handle as usize as _);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Draws the rows into a picture in memory and returns some of its points.
    unsafe fn drawn(look: &Look, state: UINT, row: usize) -> Vec<COLORREF> {
        let screen = GetDC(null_mut());
        let (dc, picture) = (CreateCompatibleDC(screen), CreateCompatibleBitmap(screen, 200, 40));
        let old = SelectObject(dc, picture as _);
        let mut d: DRAWITEMSTRUCT = zeroed();
        d.CtlType = ODT_MENU;
        d.hDC = dc;
        d.itemState = state;
        d.itemData = row as _;
        d.rcItem = RECT { left: 0, top: 0, right: 200, bottom: 40 };
        paint(&d, look);
        let mut all = vec![GetPixel(dc, 1, 1), GetPixel(dc, 100, 20)];
        all.extend((0..200 * 40).map(|i| GetPixel(dc, i % 200, i / 200)));
        SelectObject(dc, old);
        DeleteObject(picture as _);
        DeleteDC(dc);
        ReleaseDC(null_mut(), screen);
        all
    }

    #[test]
    fn a_menu_is_drawn_in_light_and_dark() {
        unsafe {
            let menu = CreatePopupMenu();
            let text = |s: &str| s.encode_utf16().chain([0]).collect::<Vec<u16>>();
            AppendMenuW(menu, MF_STRING, 1, text("Byte Connect").as_ptr());
            AppendMenuW(menu, MF_SEPARATOR, 0, null_mut());
            AppendMenuW(menu, MF_STRING, 2, text("\u{c7}\u{131}k\u{131}\u{15f}").as_ptr());
            let class = text("STATIC");
            let window = CreateWindowExW(0, class.as_ptr(), null_mut(), 0, 0, 0, 0, 0, null_mut(), null_mut(), null_mut(), null_mut());
            dress(window as _, menu as _);
            let rows: Vec<Option<String>> = ROWS.lock().unwrap().iter().map(|r| r.as_ref().map(|t| String::from_utf16_lossy(t))).collect();
            assert_eq!(rows, [Some("Byte Connect".to_owned()), None, Some("\u{c7}\u{131}k\u{131}\u{15f}".to_owned())]);
            let mut m: MEASUREITEMSTRUCT = zeroed();
            m.CtlType = ODT_MENU;
            for (row, height) in [(0, ROW), (1, LINE), (2, ROW)] {
                m.itemData = row;
                assert_eq!(SendMessageW(window, WM_MEASUREITEM, 0, &mut m as *mut _ as _), 1);
                assert_eq!(m.itemHeight as i32, scaled(height));
            }
            for look in [&LIGHT, &DARK] {
                let plain = drawn(look, 0, 0);
                assert_eq!(plain[0], look.ground);
                assert!(plain.contains(&look.text) && !plain.contains(&look.mark));
                let marked = drawn(look, ODS_SELECTED, 0);
                assert!(marked[0] == look.ground && marked.contains(&look.mark), "the mark does not reach the edge");
                assert_eq!(drawn(look, 0, 1)[1], look.line);
            }
            // Everything else still goes to the window itself.
            assert_eq!(SendMessageW(window, WM_GETTEXTLENGTH, 0, 0), 0);
            DestroyMenu(menu);
            DestroyWindow(window);
        }
    }
}
