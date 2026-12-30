//! What the TV shows: the screen of this device, fitted into a picture of the chosen size, and encoded.
use hbb_common::{anyhow::anyhow, bail, log, ResultType};
use scrap::{
    codec::{Encoder, EncoderCfg},
    CodecFormat, EncodeInput, Pixfmt, VpxEncoderConfig, VpxVideoCodecId,
};
use std::time::Duration;

/// Windows gives BGRA, Android gives RGBA.
#[cfg(target_os = "android")]
const PIXELS: Pixfmt = Pixfmt::RGBA;
#[cfg(not(target_os = "android"))]
const PIXELS: Pixfmt = Pixfmt::BGRA;

#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct Rect {
    pub x: usize,
    pub y: usize,
    pub w: usize,
    pub h: usize,
}

/// The largest place for `w` x `h` in the middle of the picture. The rest stays black, so the size of the
/// picture never changes, also when a phone is turned.
pub fn fit(w: usize, h: usize, into_w: usize, into_h: usize) -> Rect {
    if w == 0 || h == 0 {
        return Rect::default();
    }
    let (fw, fh) = if w * into_h > h * into_w { (into_w, h * into_w / w) } else { (w * into_h / h, into_h) };
    let (w, h) = (fw.max(2) & !1, fh.max(2) & !1);
    Rect { x: (into_w - w) / 2 & !1, y: (into_h - h) / 2 & !1, w, h }
}

pub struct Canvas {
    pub w: usize,
    pub h: usize,
    pub data: Vec<u8>,
    place: Rect,
}

impl Canvas {
    pub fn new(w: usize, h: usize) -> Self {
        let mut c = Self { w, h, data: vec![], place: Rect::default() };
        c.clear();
        c
    }

    fn clear(&mut self) {
        self.data.clear();
        self.data.extend([0u8, 0, 0, 255].iter().cycle().take(self.w * self.h * 4));
    }

    pub fn show(&mut self, src: &[u8], stride: usize, w: usize, h: usize) -> ResultType<()> {
        if w == 0 || h == 0 || stride < w * 4 || src.len() < stride * (h - 1) + w * 4 {
            bail!("a picture of the wrong size");
        }
        let place = fit(w, h, self.w, self.h);
        if place != self.place {
            self.clear();
            self.place = place;
        }
        let line = self.w * 4;
        let start = place.y * line + place.x * 4;
        // The place is inside of the canvas, see `fit`, and the source was checked above.
        let done = unsafe {
            scrap::ARGBScale(
                src.as_ptr(),
                stride as _,
                w as _,
                h as _,
                self.data[start..].as_mut_ptr(),
                line as _,
                place.w as _,
                place.h as _,
                scrap::FilterMode::kFilterBox,
            )
        };
        if done != 0 {
            bail!("cannot scale the picture");
        }
        Ok(())
    }

    pub fn yuv<'a>(&self, encoder: &Encoder, yuv: &'a mut Vec<u8>, spare: &mut Vec<u8>) -> ResultType<EncodeInput<'a>> {
        #[cfg(target_os = "android")]
        let b = scrap::PixelBuffer::new(&self.data, self.w, self.h);
        #[cfg(not(target_os = "android"))]
        let b = scrap::PixelBuffer::new(&self.data, PIXELS, self.w, self.h);
        scrap::convert_to_yuv(&b, encoder.yuvfmt(), yuv, spare)?;
        let _ = PIXELS;
        Ok(EncodeInput::YUV(yuv))
    }
}

// ---- the encoder ----

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Codec {
    H264,
    Vp8,
}

impl Codec {
    pub fn name(self) -> &'static str {
        match self {
            Self::H264 => "h264",
            Self::Vp8 => "vp8",
        }
    }
}

/// The quality number that gives this many kbit/s. The encoders only know the number.
fn quality_for(kbps: u32, rate_of: impl Fn(f32) -> u32) -> f32 {
    let (mut low, mut high) = (0.05f32, 40f32);
    for _ in 0..24 {
        let mid = (low + high) / 2.;
        if rate_of(mid) < kbps {
            low = mid
        } else {
            high = mid
        }
    }
    low
}

/// The hardware encoders think of 30 pictures per second.
fn hardware_kbps(kbps: u32, fps: u32) -> u32 {
    kbps * 30 / fps.max(1)
}

pub struct Coder {
    pub codec: Codec,
    w: usize,
    h: usize,
    fps: u32,
    encoder: Encoder,
}

impl Coder {
    fn quality(codec: Codec, w: usize, h: usize, kbps: u32, fps: u32) -> f32 {
        match codec {
            #[cfg(feature = "hwcodec")]
            Codec::H264 => quality_for(hardware_kbps(kbps, fps), |q| scrap::hwcodec::HwRamEncoder::calc_bitrate(w, h, q, true)),
            _ => {
                let base = scrap::codec::base_bitrate(w as _, h as _) as f32;
                quality_for(kbps, |q| (base * q) as u32)
            }
        }
    }

    pub fn new(codec: Codec, w: usize, h: usize, kbps: u32, fps: u32) -> ResultType<Self> {
        let quality = Self::quality(codec, w, h, kbps, fps);
        let config = match codec {
            #[cfg(feature = "hwcodec")]
            Codec::H264 => {
                let found = scrap::hwcodec::HwRamEncoder::try_get(CodecFormat::H264).ok_or_else(|| anyhow!("no H.264 encoder"))?;
                EncoderCfg::HWRAM(scrap::hwcodec::HwRamEncoderConfig {
                    name: found.name,
                    mc_name: found.mc_name,
                    width: w,
                    height: h,
                    quality,
                    keyframe_interval: None,
                })
            }
            #[cfg(not(feature = "hwcodec"))]
            Codec::H264 => return Err(anyhow!("no {:?} encoder", CodecFormat::H264)),
            Codec::Vp8 => EncoderCfg::VPX(VpxEncoderConfig {
                width: w as _,
                height: h as _,
                quality,
                codec: VpxVideoCodecId::VP8,
                keyframe_interval: None,
            }),
        };
        Ok(Self { codec, w, h, fps, encoder: Encoder::new(config, false)? })
    }

    pub fn set_kbps(&mut self, kbps: u32) {
        let q = Self::quality(self.codec, self.w, self.h, kbps, self.fps);
        self.encoder.set_quality(q).ok();
    }

    /// Whole picture or not, its time, and the data. Some encoders give a picture only with the next one.
    pub fn encode(&mut self, canvas: &Canvas, yuv: &mut Vec<u8>, spare: &mut Vec<u8>, ms: i64) -> ResultType<Vec<(bool, i64, Vec<u8>)>> {
        use base::message_proto::video_frame::Union;
        let input = canvas.yuv(&self.encoder, yuv, spare)?;
        let frames = match self.encoder.encode_to_message(input, ms) {
            Ok(f) => f,
            Err(e) if e.to_string().contains("no valid frame") => return Ok(vec![]),
            Err(e) => return Err(e),
        };
        Ok(match frames.union {
            Some(Union::H264s(f)) | Some(Union::Vp8s(f)) => f.frames.into_iter().map(|f| (f.key, f.pts, f.data.to_vec())).collect(),
            _ => vec![],
        })
    }
}

/// What this device can encode at this size, the best one first.
pub fn codecs(w: usize, h: usize, fps: u32) -> Vec<Codec> {
    let mut all = vec![];
    #[cfg(feature = "hwcodec")]
    if scrap::codec::enable_hwcodec_option() {
        match Coder::new(Codec::H264, w, h, 4000, fps) {
            Ok(_) => all.push(Codec::H264),
            Err(e) => log::info!("cast without the hardware encoder: {e}"),
        }
    }
    all.push(Codec::Vp8);
    all
}

// ---- the screen ----

#[derive(Debug, Clone)]
pub struct Display {
    pub name: String,
    pub w: usize,
    pub h: usize,
    pub primary: bool,
}

pub use screen::{displays, Eye};

#[cfg(windows)]
mod screen {
    use super::*;
    use scrap::{Capturer, Frame, TraitCapturer, TraitPixelBuffer};
    use std::time::Instant;

    pub fn displays() -> Vec<Display> {
        scrap::Display::all()
            .unwrap_or_default()
            .iter()
            .map(|d| Display { name: d.name(), w: d.width(), h: d.height(), primary: d.is_primary() })
            .collect()
    }

    pub struct Eye {
        display: String,
        capturer: Option<Capturer>,
        origin: (i32, i32),
        size: (usize, usize),
        tried: Option<Instant>,
        opened: Instant,
        seen: bool,
        cursor: Option<base::message_proto::CursorData>,
        /// The picture below the cursor, and which cursor it is.
        under: Option<(Rect, Vec<u8>)>,
        drawn: Option<(u64, i32, i32)>,
    }

    impl Eye {
        pub fn new(display: &str) -> Self {
            Self {
                display: display.to_owned(),
                capturer: None,
                origin: (0, 0),
                size: (0, 0),
                tried: None,
                opened: Instant::now(),
                seen: false,
                cursor: None,
                under: None,
                drawn: None,
            }
        }

        pub fn seen(&self) -> bool {
            self.seen
        }

        pub fn over(&self) -> bool {
            false
        }

        fn open(&mut self) -> ResultType<()> {
            let mut all = scrap::Display::all()?;
            let at = all.iter().position(|d| d.name() == self.display).or_else(|| all.iter().position(|d| d.is_primary())).unwrap_or(0);
            if at >= all.len() {
                bail!("no screen");
            }
            let d = all.remove(at);
            self.origin = d.origin();
            self.size = (d.width(), d.height());
            let mut c = Capturer::new(d)?;
            if !scrap::codec::enable_directx_capture() {
                c.set_gdi();
            }
            #[cfg(feature = "vram")]
            c.set_output_texture(false);
            self.capturer = Some(c);
            self.opened = Instant::now();
            Ok(())
        }

        /// Whether the picture is another one now.
        pub fn look(&mut self, canvas: &mut Canvas) -> bool {
            if self.capturer.is_none() && self.tried.map_or(true, |t| t.elapsed() > Duration::from_millis(500)) {
                self.tried = Some(Instant::now());
                if let Err(e) = self.open() {
                    // For example while Windows asks for the password. The last picture stays.
                    log::debug!("cast: no picture of the screen: {e}");
                }
            }
            let mut fresh = false;
            if let Some(c) = &mut self.capturer {
                match c.frame(Duration::ZERO) {
                    Ok(Frame::PixelBuffer(b)) if !b.data().is_empty() => {
                        self.under = None;
                        match canvas.show(b.data(), b.stride()[0], b.width(), b.height()) {
                            Ok(()) => (fresh, self.seen) = (true, true),
                            Err(e) => log::error!("cast: {e}"),
                        }
                    }
                    Ok(_) => {}
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        if !self.seen && !c.is_gdi() && self.opened.elapsed() > Duration::from_secs(1) {
                            c.set_gdi();
                        }
                    }
                    Err(e) => {
                        log::debug!("cast: the screen has changed: {e}");
                        self.capturer = None;
                    }
                }
            }
            self.pointer(canvas, fresh) || fresh
        }

        /// The picture of the screen comes without the mouse pointer.
        fn pointer(&mut self, canvas: &mut Canvas, fresh: bool) -> bool {
            if !self.seen {
                return false;
            }
            let now = crate::get_cursor().ok().flatten().zip(crate::get_cursor_pos()).map(|(c, (x, y))| (c, x, y));
            if now == self.drawn && !fresh {
                return false;
            }
            if let Some((r, old)) = self.under.take() {
                for (i, line) in old.chunks_exact(r.w * 4).enumerate() {
                    let at = ((r.y + i) * canvas.w + r.x) * 4;
                    canvas.data[at..at + line.len()].copy_from_slice(line);
                }
            }
            self.drawn = now;
            let Some((id, x, y)) = now else { return true };
            if self.cursor.as_ref().map_or(true, |c| c.id != id) {
                self.cursor = crate::get_cursor_data(id).ok();
            }
            if let Some(c) = &self.cursor {
                let (x, y) = (x - self.origin.0 - c.hotx, y - self.origin.1 - c.hoty);
                self.under = draw(canvas, self.size, &c.colors, (c.width, c.height), (x, y));
            }
            true
        }
    }

    /// Puts a small picture (RGBA) at a place of the screen and gives back what was there.
    pub(super) fn draw(canvas: &mut Canvas, screen: (usize, usize), colors: &[u8], (w, h): (i32, i32), (x, y): (i32, i32)) -> Option<(Rect, Vec<u8>)> {
        let place = canvas.place;
        if screen.0 == 0 || w <= 0 || h <= 0 || colors.len() < (w * h * 4) as usize {
            return None;
        }
        let scale = place.w as f64 / screen.0 as f64;
        let edge = |v: i32, most: usize| ((v as f64 * scale).round().max(0.) as usize).min(most);
        let (left, right) = (edge(x, place.w), edge(x + w, place.w));
        let (top, bottom) = (edge(y, place.h), edge(y + h, place.h));
        if left >= right || top >= bottom {
            return None;
        }
        let r = Rect { x: place.x + left, y: place.y + top, w: right - left, h: bottom - top };
        let mut old = Vec::with_capacity(r.w * r.h * 4);
        for row in 0..r.h {
            let at = ((r.y + row) * canvas.w + r.x) * 4;
            let line = &mut canvas.data[at..at + r.w * 4];
            old.extend_from_slice(line);
            let sy = (((top + row) as f64 + 0.5) / scale - y as f64).clamp(0., (h - 1) as f64) as usize;
            for (col, p) in line.chunks_exact_mut(4).enumerate() {
                let sx = (((left + col) as f64 + 0.5) / scale - x as f64).clamp(0., (w - 1) as f64) as usize;
                let c = &colors[(sy * w as usize + sx) * 4..][..4];
                let a = c[3] as u32;
                for (to, from) in [(0, 2), (1, 1), (2, 0)] {
                    p[to] = ((c[from] as u32 * a + p[to] as u32 * (255 - a)) / 255) as u8;
                }
            }
        }
        Some((r, old))
    }
}

#[cfg(target_os = "android")]
mod screen {
    use super::*;
    use scrap::android::ffi;
    use std::time::Instant;

    pub fn displays() -> Vec<Display> {
        vec![]
    }

    pub struct Eye {
        raw: Vec<u8>,
        seen: bool,
        on: Instant,
    }

    impl Eye {
        pub fn new(_display: &str) -> Self {
            ffi::set_tap(true);
            Self { raw: vec![], seen: false, on: Instant::now() }
        }

        pub fn seen(&self) -> bool {
            self.seen
        }

        /// Android or the user has taken back the permission. It is off for a moment too while the device turns.
        pub fn over(&self) -> bool {
            self.on.elapsed() > Duration::from_secs(4)
        }

        pub fn look(&mut self, canvas: &mut Canvas) -> bool {
            if ffi::is_video_on() {
                self.on = Instant::now();
            }
            if !ffi::take_tap_video(&mut self.raw) {
                return false;
            }
            let (w, h, _) = scrap::screen_size();
            let (w, h) = (w as usize, h as usize);
            let stride = if h == 0 { 0 } else { self.raw.len() / h };
            // While it turns, the picture and the size do not belong together.
            if stride < w * 4 || stride > w * 4 + 1024 {
                return false;
            }
            match canvas.show(&self.raw, stride, w, h) {
                Ok(()) => self.seen = true,
                Err(e) => {
                    log::error!("cast: {e}");
                    return false;
                }
            }
            true
        }
    }

    impl Drop for Eye {
        fn drop(&mut self) {
            ffi::set_tap(false);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_screen_of_any_shape_fits() {
        assert_eq!(fit(2560, 1440, 1920, 1080), Rect { x: 0, y: 0, w: 1920, h: 1080 });
        assert_eq!(fit(1080, 2400, 1920, 1080), Rect { x: 716, y: 0, w: 486, h: 1080 });
        assert_eq!(fit(3440, 1440, 1280, 720), Rect { x: 0, y: 92, w: 1280, h: 534 });
        for (w, h) in [(1, 1), (1, 9000), (9000, 1), (1366, 768), (1080, 1920)] {
            let r = fit(w, h, 1280, 720);
            assert!(r.w >= 2 && r.h >= 2 && r.x + r.w <= 1280 && r.y + r.h <= 720, "{r:?}");
        }
    }

    #[test]
    fn a_picture_stands_in_the_middle_of_black() {
        let mut c = Canvas::new(320, 180);
        let red: Vec<u8> = [0u8, 0, 255, 255].iter().cycle().take(90 * 200 * 4).copied().collect();
        c.show(&red, 360, 90, 200).unwrap();
        let at = |c: &Canvas, x: usize, y: usize| c.data[(y * 320 + x) * 4 + 2];
        assert!(at(&c, 160, 90) > 250);
        assert_eq!((at(&c, 10, 90), at(&c, 310, 90)), (0, 0));
        // Turned: nothing of the old one stays.
        c.show(&red, 800, 200, 90).unwrap();
        assert!(at(&c, 10, 90) > 250 && at(&c, 160, 2) == 0);
        assert!(c.show(&red, 800, 200, 91).is_err());
    }

    #[cfg(windows)]
    #[test]
    fn the_pointer_leaves_no_trace() {
        let mut c = Canvas::new(320, 180);
        let grey = vec![100u8; 640 * 360 * 4];
        c.show(&grey, 2560, 640, 360).unwrap();
        let before = c.data.clone();
        let arrow: Vec<u8> = [255u8, 0, 0, 255].iter().cycle().take(32 * 32 * 4).copied().collect();
        for (x, y) in [(100, 100), (-10, -10), (630, 350), (-40, 0), (700, 700)] {
            let under = screen::draw(&mut c, (640, 360), &arrow, (32, 32), (x, y));
            assert_eq!(under.is_some(), x > -32 && x < 640);
            let Some((r, old)) = under else { continue };
            // Red.
            assert_eq!(c.data[(r.y * 320 + r.x) * 4..][..3], [0, 0, 255]);
            for (i, line) in old.chunks_exact(r.w * 4).enumerate() {
                let at = ((r.y + i) * 320 + r.x) * 4;
                c.data[at..at + line.len()].copy_from_slice(line);
            }
            assert!(c.data == before);
        }
    }

    #[test]
    fn the_quality_follows_the_speed() {
        let q = quality_for(6000, |q| (2073. * q) as u32);
        assert!((2073. * q - 6000.).abs() < 20., "{q}");
    }
}
