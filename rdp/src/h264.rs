//! Video of the remote computer, decoded by the chip of the phone. Windows sends moving parts of its screen
//! this way, which is much less to send and to draw than pictures.
use ironrdp_client::h264::H264DecoderFactory;
use ironrdp_egfx::decode::{DecodeStatus, DecodedFrame, DecoderError, DecoderResult, H264Decoder, Yuv420Frame};
use std::{
    ffi::{c_char, c_void, CStr},
    ptr::null_mut,
    time::{Duration, Instant},
};

#[repr(C)]
#[derive(Default)]
struct Info {
    offset: i32,
    size: i32,
    time: i64,
    flags: u32,
}

#[link(name = "mediandk")]
extern "C" {
    fn AMediaCodec_createDecoderByType(mime: *const c_char) -> *mut c_void;
    fn AMediaCodec_delete(c: *mut c_void) -> i32;
    fn AMediaCodec_configure(c: *mut c_void, format: *const c_void, window: *mut c_void, crypto: *mut c_void, flags: u32) -> i32;
    fn AMediaCodec_start(c: *mut c_void) -> i32;
    fn AMediaCodec_stop(c: *mut c_void) -> i32;
    fn AMediaCodec_flush(c: *mut c_void) -> i32;
    fn AMediaCodec_getInputBuffer(c: *mut c_void, i: usize, size: *mut usize) -> *mut u8;
    fn AMediaCodec_getOutputBuffer(c: *mut c_void, i: usize, size: *mut usize) -> *mut u8;
    fn AMediaCodec_dequeueInputBuffer(c: *mut c_void, wait_us: i64) -> isize;
    fn AMediaCodec_queueInputBuffer(c: *mut c_void, i: usize, offset: isize, size: usize, time: u64, flags: u32) -> i32;
    fn AMediaCodec_dequeueOutputBuffer(c: *mut c_void, info: *mut Info, wait_us: i64) -> isize;
    fn AMediaCodec_releaseOutputBuffer(c: *mut c_void, i: usize, show: bool) -> i32;
    fn AMediaCodec_getOutputFormat(c: *mut c_void) -> *mut c_void;
    fn AMediaFormat_new() -> *mut c_void;
    fn AMediaFormat_delete(f: *mut c_void) -> i32;
    fn AMediaFormat_getInt32(f: *mut c_void, name: *const c_char, out: *mut i32) -> bool;
    fn AMediaFormat_setInt32(f: *mut c_void, name: *const c_char, value: i32);
    fn AMediaFormat_setString(f: *mut c_void, name: *const c_char, value: *const c_char);
}

const AVC: &CStr = c"video/avc";
/// Planes one after the other, and the two color planes mixed.
const PLANAR: i32 = 19;
const MIXED: i32 = 21;
/// Later than this it is worth nothing any more.
const LATE: Duration = Duration::from_millis(700);

fn bad(what: &str) -> DecoderError {
    DecoderError::msg(what)
}

pub struct Chip {
    codec: *mut c_void,
    time: u64,
    /// The first picture is only a test.
    tried: Option<bool>,
}

// SAFETY: the codec may be used from any thread, one at a time.
unsafe impl Send for Chip {}

impl Chip {
    fn new() -> Option<Self> {
        unsafe {
            let codec = AMediaCodec_createDecoderByType(AVC.as_ptr());
            if codec.is_null() {
                return None;
            }
            let me = Self { codec, time: 0, tried: None };
            let f = AMediaFormat_new();
            AMediaFormat_setString(f, c"mime".as_ptr(), AVC.as_ptr());
            // The real size comes with the picture.
            for (name, value) in [
                (c"width", 1920), (c"height", 1088), (c"color-format", MIXED), (c"max-input-size", 8 << 20), (c"low-latency", 1), (c"priority", 0),
                (c"vendor.qti-ext-dec-low-latency.enable", 1), (c"vendor.qti-ext-dec-picture-order.enable", 1),
            ] {
                AMediaFormat_setInt32(f, name.as_ptr(), value);
            }
            let ok = AMediaCodec_configure(codec, f, null_mut(), null_mut(), 0) == 0 && AMediaCodec_start(codec) == 0;
            AMediaFormat_delete(f);
            ok.then_some(me)
        }
    }

    fn put(&mut self, data: &[u8], end: Instant) -> DecoderResult<u64> {
        unsafe {
            loop {
                let i = AMediaCodec_dequeueInputBuffer(self.codec, 20_000);
                if i >= 0 {
                    let mut room = 0;
                    let to = AMediaCodec_getInputBuffer(self.codec, i as usize, &mut room);
                    let fits = !to.is_null() && data.len() <= room;
                    if fits {
                        std::ptr::copy_nonoverlapping(data.as_ptr(), to, data.len());
                    }
                    self.time += 1_000;
                    let n = if fits { data.len() } else { 0 };
                    return match AMediaCodec_queueInputBuffer(self.codec, i as usize, 0, n, self.time, 0) {
                        0 if fits => Ok(self.time),
                        _ => Err(bad("the picture does not fit")),
                    };
                }
                if i != -1 || Instant::now() > end {
                    return Err(bad("the decoder takes nothing"));
                }
            }
        }
    }

    /// The picture that was put in, and none from before.
    fn picture(&mut self, data: &[u8]) -> DecoderResult<Yuv420Frame> {
        // Some send the length in front of each piece and not the mark that the chip looks for.
        let marked;
        let data = if data.starts_with(&[0, 0, 1]) || data.starts_with(&[0, 0, 0, 1]) {
            data
        } else {
            marked = with_marks(data).ok_or_else(|| bad("not a video"))?;
            &marked
        };
        let end = Instant::now() + LATE;
        let mine = self.put(data, end)? as i64;
        loop {
            let mut info = Info::default();
            let i = unsafe { AMediaCodec_dequeueOutputBuffer(self.codec, &mut info, 20_000) };
            if i >= 0 {
                let p = if info.time >= mine { Some(self.read(i as usize, &info)) } else { None };
                unsafe { AMediaCodec_releaseOutputBuffer(self.codec, i as usize, false) };
                if let Some(p) = p {
                    return p;
                }
            } else if i < -3 {
                return Err(bad("the decoder failed"));
            }
            if Instant::now() > end {
                return Err(bad("the decoder is late"));
            }
        }
    }

    fn read(&self, i: usize, info: &Info) -> DecoderResult<Yuv420Frame> {
        let (mut w, mut h, mut stride, mut rows, mut kind) = (0, 0, 0, 0, 0);
        let (mut left, mut right, mut top, mut bottom) = (0, -1, 0, -1);
        unsafe {
            let f = AMediaCodec_getOutputFormat(self.codec);
            if f.is_null() {
                return Err(bad("no format"));
            }
            for (name, to) in [
                (c"width", &mut w), (c"height", &mut h), (c"stride", &mut stride), (c"slice-height", &mut rows), (c"color-format", &mut kind),
                (c"crop-left", &mut left), (c"crop-right", &mut right), (c"crop-top", &mut top), (c"crop-bottom", &mut bottom),
            ] {
                AMediaFormat_getInt32(f, name.as_ptr(), to);
            }
            AMediaFormat_delete(f);
        }
        let (stride, rows) = (stride.max(w) as usize, rows.max(h) as usize);
        if left == 0 && top == 0 && right >= 0 && bottom >= 0 {
            (w, h) = (right + 1, bottom + 1);
        }
        let all = unsafe {
            let mut size = 0;
            let p = AMediaCodec_getOutputBuffer(self.codec, i, &mut size);
            let (from, n) = (info.offset.max(0) as usize, info.size.max(0) as usize);
            if p.is_null() || from + n > size {
                return Err(bad("no picture"));
            }
            std::slice::from_raw_parts(p.add(from), n)
        };
        planes(all, w as usize, h as usize, stride, rows, kind)
    }

    fn works(&mut self) -> bool {
        if self.tried.is_none() {
            self.tried = Some(self.picture(TRIAL).is_ok_and(|p| (p.width(), p.height()) == (320, 240)));
            unsafe { AMediaCodec_flush(self.codec) };
        }
        self.tried == Some(true)
    }
}

/// The three planes that the converter wants.
fn planes(all: &[u8], w: usize, h: usize, stride: usize, rows: usize, kind: i32) -> DecoderResult<Yuv420Frame> {
    let (cw, ch) = (w.div_ceil(2), h.div_ceil(2));
    let short = || bad("the picture is short");
    let y = all.get(..stride * h).ok_or_else(short)?;
    let colors = all.get(stride * rows..).ok_or_else(short)?;
    let (mut u, mut v) = (Vec::with_capacity(cw * ch), Vec::with_capacity(cw * ch));
    match kind {
        PLANAR => {
            let half = stride / 2;
            for (out, from) in [(&mut u, 0), (&mut v, half * (rows / 2))] {
                for row in 0..ch {
                    out.extend_from_slice(colors.get(from + row * half..).and_then(|r| r.get(..cw)).ok_or_else(short)?);
                }
            }
        }
        // 0x7f420888 is "some 4:2:0", which is mixed in every buffer of this kind that is known.
        MIXED | 0x7f42_0888 | 0x7fa3_0c04 => {
            for row in 0..ch {
                let r = colors.get(row * stride..).and_then(|r| r.get(..cw * 2)).ok_or_else(short)?;
                u.extend(r.iter().step_by(2));
                v.extend(r.iter().skip(1).step_by(2));
            }
        }
        _ => return Err(bad("unknown colors")),
    }
    let side = |n: usize| u16::try_from(n).map_err(|_| bad("too big"));
    Yuv420Frame::new(side(w)?, side(h)?, y.to_vec(), stride, u, v, cw)
}

fn with_marks(mut data: &[u8]) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(data.len() + 16);
    while !data.is_empty() {
        let (n, rest) = data.split_first_chunk::<4>()?;
        let n = u32::from_be_bytes(*n) as usize;
        out.extend_from_slice(&[0, 0, 0, 1]);
        out.extend_from_slice(rest.get(..n)?);
        data = &rest[n..];
    }
    Some(out)
}

impl H264Decoder for Chip {
    fn decode(&mut self, data: &[u8]) -> DecoderResult<DecodedFrame> {
        self.picture(data).map(|p| p.to_rgba())
    }

    fn submit(&mut self, data: &[u8]) -> DecoderResult<DecodeStatus> {
        self.picture(data).map(|p| DecodeStatus::Ready(p.into()))
    }

    /// Without a chip that does its work at once the remote computer sends pictures.
    fn wait_until_ready(&mut self) -> bool {
        self.works()
    }

    fn reset(&mut self) {
        unsafe { AMediaCodec_flush(self.codec) };
    }
}

impl Drop for Chip {
    fn drop(&mut self) {
        unsafe {
            AMediaCodec_stop(self.codec);
            AMediaCodec_delete(self.codec);
        }
    }
}

pub fn factory() -> H264DecoderFactory {
    H264DecoderFactory::new(|| Chip::new().map(|c| Box::new(c) as Box<dyn H264Decoder>))
}

/// One gray picture of 320 x 240.
const TRIAL: &[u8] = include_bytes!("trial.h264");
