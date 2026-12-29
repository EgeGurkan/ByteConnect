//! From one sample rate to another, piece by piece.

const HALF: usize = 16;

pub struct Resampler {
    up: usize,
    down: usize,
    /// One filter for every place between two samples.
    filters: Vec<Vec<f32>>,
    last: Vec<f32>,
    phase: usize,
}

fn common(a: usize, b: usize) -> usize {
    if b == 0 {
        a
    } else {
        common(b, a % b)
    }
}

impl Resampler {
    pub fn new(from: usize, to: usize) -> Self {
        let c = common(from, to);
        let (up, down) = (to / c, from / c);
        // Tones that the lower rate cannot carry have to go.
        let cut = (to as f64 / from as f64).min(1.0) * 0.92;
        let half = (HALF as f64 / cut).ceil() as usize;
        let filters = (0..up)
            .map(|p| {
                let at = p as f64 / up as f64;
                let mut f: Vec<f64> = (0..2 * half)
                    .map(|i| {
                        let x = i as f64 - (half - 1) as f64 - at;
                        let w = (std::f64::consts::PI * x / (2 * half) as f64).cos().max(0.0);
                        let y = std::f64::consts::PI * x * cut;
                        (if y.abs() < 1e-9 { 1.0 } else { y.sin() / y }) * w * w
                    })
                    .collect();
                let sum: f64 = f.iter().sum();
                f.iter_mut().for_each(|v| *v /= sum);
                f.into_iter().map(|v| v as f32).collect()
            })
            .collect();
        Self { up, down, filters, last: vec![0.0; 2 * half - 1], phase: 0 }
    }

    pub fn run(&mut self, sound: &[f32], out: &mut Vec<f32>) {
        self.last.extend_from_slice(sound);
        let size = self.filters[0].len();
        let mut at = 0;
        while at + self.phase / self.up + size <= self.last.len() {
            at += self.phase / self.up;
            self.phase %= self.up;
            let f = &self.filters[self.phase];
            out.push(self.last[at..at + size].iter().zip(f).map(|(a, b)| a * b).sum());
            self.phase += self.down;
        }
        let gone = at.min(self.last.len());
        self.last.drain(..gone);
    }
}
