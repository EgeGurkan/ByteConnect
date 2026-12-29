//! GTCRN: a very small network. It was taught at 16 kHz, where one piece is 512 samples. At 48 kHz, 1536
//! samples have the same tones at the same places, so the voice keeps its sound above 8 kHz as well: that
//! part gets the strength that the network gives to the highest tones it knows.

use realfft::num_complex::Complex;
use realfft::{ComplexToReal, RealFftPlanner, RealToComplex};
use std::sync::Arc;
use tract_onnx::prelude::*;

use crate::Engine;

const SIZE: usize = 1536;
const HOP: usize = SIZE / 2;
const KNOWN: usize = 257;
const MODEL: &[u8] = include_bytes!("../gtcrn.onnx");

type Net = SimplePlan<TypedFact, Box<dyn TypedOp>, Graph<TypedFact, Box<dyn TypedOp>>>;

pub struct Gtcrn {
    net: Net,
    memory: [Tensor; 3],
    window: Vec<f32>,
    there: Arc<dyn RealToComplex<f32>>,
    back: Arc<dyn ComplexToReal<f32>>,
    before: Vec<f32>,
    rest: Vec<f32>,
    time: Vec<f32>,
    tones: Vec<Complex<f32>>,
    high: f32,
}

impl Gtcrn {
    pub fn new() -> anyhow::Result<Self> {
        let shapes: [&[usize]; 3] = [&[2, 1, 16, 16, 33], &[2, 3, 1, 1, 16], &[2, 1, 33, 16]];
        let mut onnx = tract_onnx::onnx();
        crate::gru::known(&mut onnx);
        let mut model = onnx
            .model_for_read(&mut &MODEL[..])?
            .with_input_fact(0, f32::fact([1, KNOWN, 1, 2]).into())?;
        for (i, s) in shapes.iter().enumerate() {
            model = model.with_input_fact(i + 1, f32::fact(*s).into())?;
        }
        let net = model.into_optimized()?.into_runnable()?;
        let zero = |s: &[usize]| Tensor::zero::<f32>(s);
        let mut plan = RealFftPlanner::<f32>::new();
        Ok(Self {
            net,
            memory: [zero(shapes[0])?, zero(shapes[1])?, zero(shapes[2])?],
            window: (0..SIZE)
                .map(|i| (0.5 - 0.5 * (std::f32::consts::TAU * i as f32 / SIZE as f32).cos()).sqrt())
                .collect(),
            there: plan.plan_fft_forward(SIZE),
            back: plan.plan_fft_inverse(SIZE),
            before: vec![0.0; HOP],
            rest: vec![0.0; HOP],
            time: vec![0.0; SIZE],
            tones: vec![Complex::default(); SIZE / 2 + 1],
            high: 1.0,
        })
    }
}

impl Engine for Gtcrn {
    fn hop(&self) -> usize {
        HOP
    }

    fn run(&mut self, noisy: &[f32], clean: &mut [f32]) -> anyhow::Result<()> {
        for i in 0..HOP {
            self.time[i] = self.before[i] * self.window[i];
            self.time[HOP + i] = noisy[i] * self.window[HOP + i];
        }
        self.before.copy_from_slice(noisy);
        self.there.process(&mut self.time, &mut self.tones)?;

        // Three times the samples make every tone three times as large.
        let part = SIZE as f32 / 512.0;
        let mut input = Tensor::zero::<f32>(&[1, KNOWN, 1, 2])?;
        for (i, v) in input.as_slice_mut::<f32>()?.chunks_mut(2).enumerate() {
            v[0] = self.tones[i].re / part;
            v[1] = self.tones[i].im / part;
        }
        let [a, b, c] = &self.memory;
        let mut out = self.net.run(tvec!(
            input.into(),
            a.clone().into(),
            b.clone().into(),
            c.clone().into()
        ))?;
        for m in self.memory.iter_mut().rev() {
            *m = out.pop().ok_or_else(|| anyhow::anyhow!("no memory"))?.into_tensor();
        }
        let (mut was, mut is) = (1e-9f32, 0.0f32);
        for (i, v) in out[0].as_slice::<f32>()?.chunks(2).enumerate().take(KNOWN) {
            let new = Complex::new(v[0] * part, v[1] * part);
            if i >= 160 {
                was += self.tones[i].norm_sqr();
                is += new.norm_sqr();
            }
            self.tones[i] = new;
        }
        self.high += ((is / was).sqrt().min(1.0) - self.high) * 0.6;
        for t in &mut self.tones[KNOWN..] {
            *t *= self.high;
        }
        self.tones[0].im = 0.0;
        self.tones[SIZE / 2].im = 0.0;
        self.back.process(&mut self.tones, &mut self.time)?;
        for i in 0..HOP {
            clean[i] = self.rest[i] + self.time[i] * self.window[i] / SIZE as f32;
            self.rest[i] = self.time[HOP + i] * self.window[HOP + i] / SIZE as f32;
        }
        Ok(())
    }
}
