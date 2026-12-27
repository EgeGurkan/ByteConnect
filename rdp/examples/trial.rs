//! Makes `src/trial.h264`, the picture that tells whether the chip of a phone can decode at once.
use ironrdp_egfx::encode::{EncodeFrame, H264Encoder, OpenH264Encoder};

fn main() {
    let gray = [128u8, 128, 128, 255].repeat(320 * 240);
    let data = OpenH264Encoder::new().unwrap().encode(EncodeFrame { data: &gray, width: 320, height: 240 }).unwrap();
    println!("{} bytes", data.len());
    std::fs::write("src/trial.h264", data).unwrap();
}
