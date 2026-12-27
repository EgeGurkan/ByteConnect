//! The first start of a version: the program unpacks itself, which takes some seconds. This is what the user
//! sees meanwhile, in the colors of the app (`glass.dart`), until its window is there.
use std::{
    mem::{size_of, zeroed},
    ptr::{null, null_mut},
    sync::atomic::{AtomicBool, Ordering::SeqCst},
    time::{Duration, Instant},
};
use tiny_skia::{
    Color, FillRule, FilterQuality, GradientStop, Paint, Path, PathBuilder, Pixmap, PixmapPaint, Point,
    RadialGradient, Shader, SpreadMode, Stroke, Transform,
};
use winapi::{
    shared::{
        minwindef::{FALSE, LPARAM, LRESULT, TRUE, UINT, WPARAM},
        windef::{DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2, HBITMAP, HDC, HWND, POINT, RECT, SIZE},
    },
    um::{libloaderapi::GetModuleHandleW, wingdi::*, winnls::GetUserDefaultUILanguage, winreg::*, winuser::*},
};

const ICON: &[u8] = include_bytes!("../../../res/128x128.png");
const WIDTH: f32 = 340.0;
const HEIGHT: f32 = 206.0;
/// Room for the shadow around it.
const EDGE: f32 = 30.0;
const ROUND: f32 = 20.0;
const BAR: (f32, f32, f32) = (190.0, 168.0, 4.0);

/// The window of the app is there, or it will never come.
static DONE: AtomicBool = AtomicBool::new(false);

struct Look {
    base: u32,
    /// Top left, right, bottom.
    glows: [u32; 3],
    border: u32,
    text: u32,
    dim: u32,
    track: u32,
    accent: u32,
}

const LIGHT: Look = Look {
    base: 0xFFDDE6F0,
    glows: [0xFF86B9F2, 0xFF93D8CC, 0xFFF8CBA8],
    border: 0x2E405E85,
    text: 0xFF121A24,
    dim: 0xFF455164,
    track: 0x1C233A57,
    accent: 0xFF005FD6,
};
const DARK: Look = Look {
    base: 0xFF0C1016,
    glows: [0xFF17447A, 0xFF115450, 0xFF4A2C31],
    border: 0x2BFFFFFF,
    text: 0xFFF1F4F8,
    dim: 0xFFBAC4D1,
    track: 0x24FFFFFF,
    accent: 0xFF5AAAFF,
};

fn color(argb: u32) -> Color {
    let [a, r, g, b] = argb.to_be_bytes();
    Color::from_rgba8(r, g, b, a)
}

fn paint(argb: u32) -> Paint<'static> {
    let mut p = Paint::default();
    p.set_color(color(argb));
    p.anti_alias = true;
    p
}

fn rounded(x: f32, y: f32, w: f32, h: f32, r: f32) -> Option<Path> {
    let r = r.min(w / 2.0).min(h / 2.0);
    // How far the handles of a curve are away for a quarter of a circle.
    let k = r * 0.5523;
    let (right, bottom) = (x + w, y + h);
    let mut p = PathBuilder::new();
    p.move_to(x + r, y);
    p.line_to(right - r, y);
    p.cubic_to(right - r + k, y, right, y + r - k, right, y + r);
    p.line_to(right, bottom - r);
    p.cubic_to(right, bottom - r + k, right - r + k, bottom, right - r, bottom);
    p.line_to(x + r, bottom);
    p.cubic_to(x + r - k, bottom, x, bottom - r + k, x, bottom - r);
    p.line_to(x, y + r);
    p.cubic_to(x, y + r - k, x + r - k, y, x + r, y);
    p.close();
    p.finish()
}

fn shadow(to: &mut Pixmap, scale: f32) {
    let (w, h) = (to.width(), to.height());
    let (half_w, half_h) = (WIDTH / 2.0 - ROUND, HEIGHT / 2.0 - ROUND);
    for (i, p) in to.data_mut().chunks_exact_mut(4).enumerate() {
        let x = (i as u32 % w) as f32 / scale - EDGE - WIDTH / 2.0;
        // A bit lower than the window itself.
        let y = (i as u32 / w) as f32 / scale - EDGE - HEIGHT / 2.0 - 6.0;
        let (dx, dy) = ((x.abs() - half_w).max(0.0), (y.abs() - half_h).max(0.0));
        let far = ((dx * dx + dy * dy).sqrt() - ROUND + 10.0).max(0.0) / (EDGE + 2.0);
        p[3] = (110.0 * (1.0 - far.min(1.0)).powi(3)) as u8;
    }
    debug_assert!(h > 0);
}

/// Everything that does not move.
fn draw(look: &Look, scale: f32, status: &str) -> Option<Pixmap> {
    let side = |v: f32| ((v + 2.0 * EDGE) * scale).round() as u32;
    let mut to = Pixmap::new(side(WIDTH), side(HEIGHT))?;
    shadow(&mut to, scale);
    let at = Transform::from_scale(scale, scale);
    let card = rounded(EDGE, EDGE, WIDTH, HEIGHT, ROUND)?;
    to.fill_path(&card, &paint(look.base), FillRule::Winding, at, None);
    // The same three lights as behind the window of the app.
    for (argb, x, y, size) in [
        (look.glows[0], 0.0, 0.0, 0.72),
        (look.glows[1], 1.02, 0.32, 0.55),
        (look.glows[2], 0.62, 1.12, 0.55),
    ] {
        let light = |part: f32| {
            let mut c = color(argb);
            c.set_alpha(part);
            c
        };
        let middle = Point::from_xy(EDGE + WIDTH * x, EDGE + HEIGHT * y);
        let shader = RadialGradient::new(
            middle,
            middle,
            WIDTH * size,
            vec![
                GradientStop::new(0.0, light(0.85)),
                GradientStop::new(0.5, light(0.32)),
                GradientStop::new(1.0, light(0.0)),
            ],
            SpreadMode::Pad,
            Transform::identity(),
        )?;
        to.fill_path(&card, &with(shader), FillRule::Winding, at, None);
    }
    let line = rounded(EDGE + 0.5, EDGE + 0.5, WIDTH - 1.0, HEIGHT - 1.0, ROUND - 0.5)?;
    to.stroke_path(&line, &paint(look.border), &Stroke::default(), at, None);

    let icon = Pixmap::decode_png(ICON).ok()?;
    let size = 60.0;
    let best = PixmapPaint { quality: FilterQuality::Bicubic, ..Default::default() };
    let place = at
        .pre_translate(EDGE + (WIDTH - size) / 2.0, EDGE + 28.0)
        .pre_scale(size / icon.width() as f32, size / icon.height() as f32);
    to.draw_pixmap(0, 0, icon.as_ref(), &best, place, None);

    for (words, y, px, weight, argb) in
        [("Byte Connect", 100.0, 20.0, FW_SEMIBOLD, look.text), (status, 130.0, 13.0, FW_NORMAL, look.dim)]
    {
        if let Some(words) = text(words, px * scale, weight, argb) {
            let x = (to.width() - words.width().min(to.width())) / 2;
            let y = ((EDGE + y) * scale).round() as i32;
            to.draw_pixmap(x as i32, y, words.as_ref(), &PixmapPaint::default(), Transform::identity(), None);
        }
    }
    let track = rounded(EDGE + (WIDTH - BAR.0) / 2.0, EDGE + BAR.1, BAR.0, BAR.2, BAR.2)?;
    to.fill_path(&track, &paint(look.track), FillRule::Winding, at, None);
    Some(to)
}

fn with(shader: Shader<'static>) -> Paint<'static> {
    Paint { shader, anti_alias: true, ..Default::default() }
}

/// The part that runs through the bar. `time` in seconds.
fn draw_bar(to: &mut Pixmap, look: &Look, scale: f32, time: f32) {
    let part = (time / 1.3).fract();
    // Slow at both ends.
    let part = part * part * (3.0 - 2.0 * part);
    let long = BAR.0 * 0.38;
    let from = part * (BAR.0 + long) - long;
    let (left, right) = (from.max(0.0), (from + long).min(BAR.0));
    if right - left < 1.0 {
        return;
    }
    let x = EDGE + (WIDTH - BAR.0) / 2.0 + left;
    if let Some(p) = rounded(x, EDGE + BAR.1, right - left, BAR.2, BAR.2) {
        to.fill_path(&p, &paint(look.accent), FillRule::Winding, Transform::from_scale(scale, scale), None);
    }
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(Some(0)).collect()
}

/// A picture that Windows can show, its first line at the top.
unsafe fn picture(dc: HDC, w: i32, h: i32) -> (HBITMAP, *mut u8) {
    let mut info: BITMAPINFO = zeroed();
    info.bmiHeader.biSize = size_of::<BITMAPINFOHEADER>() as _;
    info.bmiHeader.biWidth = w;
    info.bmiHeader.biHeight = -h;
    info.bmiHeader.biPlanes = 1;
    info.bmiHeader.biBitCount = 32;
    let mut bits = null_mut();
    let bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &mut bits, null_mut(), 0);
    (bitmap, bits as _)
}

/// Windows draws it white on black, and how white a point is says how much of the color it gets.
fn text(words: &str, px: f32, weight: i32, argb: u32) -> Option<Pixmap> {
    let line: Vec<u16> = words.encode_utf16().collect();
    unsafe {
        let dc = CreateCompatibleDC(null_mut());
        let font = CreateFontW(
            -px.round() as i32,
            0,
            0,
            0,
            weight,
            0,
            0,
            0,
            DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS,
            CLIP_DEFAULT_PRECIS,
            ANTIALIASED_QUALITY,
            DEFAULT_PITCH,
            wide("Segoe UI").as_ptr(),
        );
        let old_font = SelectObject(dc, font as _);
        let mut size: SIZE = zeroed();
        GetTextExtentPoint32W(dc, line.as_ptr(), line.len() as _, &mut size);
        let (bitmap, bits) = picture(dc, size.cx.max(1), size.cy.max(1));
        let mut made = None;
        if !bits.is_null() {
            let old = SelectObject(dc, bitmap as _);
            SetTextColor(dc, 0xFFFFFF);
            SetBkColor(dc, 0);
            TextOutW(dc, 0, 0, line.as_ptr(), line.len() as _);
            GdiFlush();
            made = Pixmap::new(size.cx.max(1) as _, size.cy.max(1) as _);
            if let Some(made) = &mut made {
                let from = std::slice::from_raw_parts(bits, made.data().len());
                let [_, r, g, b] = argb.to_be_bytes();
                for (to, from) in made.data_mut().chunks_exact_mut(4).zip(from.chunks_exact(4)) {
                    let much = from[1] as u32;
                    for (to, c) in to.iter_mut().zip([r, g, b, 255]) {
                        *to = (c as u32 * much / 255) as u8;
                    }
                }
            }
            SelectObject(dc, old);
        }
        DeleteObject(bitmap as _);
        SelectObject(dc, old_font);
        DeleteObject(font as _);
        DeleteDC(dc);
        made
    }
}

fn is_dark() -> bool {
    let (mut light, mut size) = (1u32, 4u32);
    unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            wide(r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize").as_ptr(),
            wide("AppsUseLightTheme").as_ptr(),
            RRF_RT_REG_DWORD,
            null_mut(),
            &mut light as *mut _ as _,
            &mut size,
        );
    }
    light == 0
}

fn status() -> &'static str {
    // The low part is the language, whatever the country is.
    if unsafe { GetUserDefaultUILanguage() } & 0x3FF == 0x1F {
        "Hazırlanıyor..."
    } else {
        "Getting ready..."
    }
}

unsafe extern "system" fn procedure(h: HWND, msg: UINT, w: WPARAM, l: LPARAM) -> LRESULT {
    match msg {
        // It goes when the app is there.
        WM_CLOSE => 0,
        _ => DefWindowProcW(h, msg, w, l),
    }
}

unsafe fn show() -> Option<()> {
    // Sharp on every screen. Only this thread: nothing else here has a window.
    SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    let mut mouse: POINT = zeroed();
    GetCursorPos(&mut mouse);
    let mut screen: MONITORINFO = zeroed();
    screen.cbSize = size_of::<MONITORINFO>() as _;
    GetMonitorInfoW(MonitorFromPoint(mouse, MONITOR_DEFAULTTOPRIMARY), &mut screen);
    let RECT { left, top, right, bottom } = screen.rcWork;

    let me = GetModuleHandleW(null());
    let class = wide("ByteConnectStart");
    let mut c: WNDCLASSW = zeroed();
    c.lpfnWndProc = Some(procedure);
    c.hInstance = me;
    c.hCursor = LoadCursorW(null_mut(), IDC_APPSTARTING);
    c.lpszClassName = class.as_ptr();
    RegisterClassW(&c);
    let name = wide("Byte Connect");
    let h = CreateWindowExW(
        WS_EX_LAYERED | WS_EX_TOOLWINDOW,
        class.as_ptr(),
        name.as_ptr(),
        WS_POPUP,
        (left + right) / 2,
        (top + bottom) / 2,
        1,
        1,
        null_mut(),
        null_mut(),
        me,
        null_mut(),
    );
    if h.is_null() {
        return None;
    }
    let scale = (GetDpiForWindow(h) as f32 / 96.0).clamp(1.0, 4.0);
    let look = if is_dark() { &DARK } else { &LIGHT };
    let still = draw(look, scale, status())?;
    let (w, hh) = (still.width() as i32, still.height() as i32);
    let mut place = POINT { x: (left + right - w) / 2, y: (top + bottom - hh) / 2 };
    let mut size = SIZE { cx: w, cy: hh };
    let dc = CreateCompatibleDC(null_mut());
    let (bitmap, bits) = picture(dc, w, hh);
    if bits.is_null() {
        return None;
    }
    SelectObject(dc, bitmap as _);
    let bits = std::slice::from_raw_parts_mut(bits, (w * hh * 4) as usize);
    let (start, mut leaving) = (Instant::now(), None);
    let mut first = true;
    loop {
        let mut msg: MSG = zeroed();
        while PeekMessageW(&mut msg, null_mut(), 0, 0, PM_REMOVE) != FALSE {
            DispatchMessageW(&msg);
        }
        if DONE.load(SeqCst) && leaving.is_none() {
            leaving = Some(Instant::now());
        }
        let gone = leaving.map_or(0.0, |t: Instant| t.elapsed().as_secs_f32() / 0.15);
        if gone >= 1.0 {
            break;
        }
        let mut now = still.clone();
        draw_bar(&mut now, look, scale, start.elapsed().as_secs_f32());
        for (to, from) in bits.chunks_exact_mut(4).zip(now.data().chunks_exact(4)) {
            to.copy_from_slice(&[from[2], from[1], from[0], from[3]]);
        }
        let there = (start.elapsed().as_secs_f32() / 0.18).min(1.0) * (1.0 - gone);
        let mut blend = BLENDFUNCTION {
            BlendOp: AC_SRC_OVER,
            BlendFlags: 0,
            SourceConstantAlpha: (there * 255.0) as u8,
            AlphaFormat: AC_SRC_ALPHA,
        };
        UpdateLayeredWindow(h, null_mut(), &mut place, &mut size, dc, &mut POINT { x: 0, y: 0 }, 0, &mut blend, ULW_ALPHA);
        if first {
            first = false;
            ShowWindow(h, SW_SHOW);
        }
        std::thread::sleep(Duration::from_millis(16));
    }
    DestroyWindow(h);
    DeleteDC(dc);
    DeleteObject(bitmap as _);
    Some(())
}

pub fn setup() {
    std::thread::spawn(|| unsafe { show() });
}

struct Wanted {
    pid: u32,
    found: bool,
}

unsafe extern "system" fn is_app(h: HWND, to: LPARAM) -> i32 {
    let to = &mut *(to as *mut Wanted);
    let mut pid = 0;
    GetWindowThreadProcessId(h, &mut pid);
    let mut r: RECT = zeroed();
    if pid == to.pid && IsWindowVisible(h) != FALSE && GetWindowRect(h, &mut r) != FALSE && r.right - r.left > 200 {
        to.found = true;
        return FALSE;
    }
    TRUE
}

/// Stays until the window of the app is there, so that the screen is not empty in between.
pub fn wait_for(app: &mut std::process::Child) {
    let start = Instant::now();
    let mut look = Wanted { pid: app.id(), found: false };
    while !look.found && start.elapsed() < Duration::from_secs(15) && matches!(app.try_wait(), Ok(None)) {
        std::thread::sleep(Duration::from_millis(40));
        unsafe { EnumWindows(Some(is_app), &mut look as *mut _ as _) };
    }
    DONE.store(true, SeqCst);
    std::thread::sleep(Duration::from_millis(220));
}

#[test]
fn it_is_drawn_in_every_size() {
    for (name, look) in [("light", &LIGHT), ("dark", &DARK)] {
        for scale in [1.0, 1.5, 2.0] {
            let mut p = draw(look, scale, status()).unwrap();
            draw_bar(&mut p, look, scale, 0.6);
            let (w, h) = (p.width(), p.height());
            // Nothing in the corner, all of it in the middle.
            assert_eq!((p.pixel(0, 0).unwrap().alpha(), p.pixel(w / 2, h / 2).unwrap().alpha()), (0, 255));
            // To look at it.
            if let Ok(dir) = std::env::var("BYTECONNECT_START_PICTURES") {
                p.save_png(format!("{dir}/{name}-{scale}.png")).unwrap();
            }
        }
    }
}
