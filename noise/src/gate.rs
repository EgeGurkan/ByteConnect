//! Silence while nobody speaks. The cheapest of them: what is heard together with the voice stays.

use crate::Engine;

const HOP: usize = 480;

pub struct Gate {
    /// How loud the room is, in dB.
    floor: f32,
    open_for: u32,
    gain: f32,
}

impl Default for Gate {
    fn default() -> Self {
        Self { floor: -50.0, open_for: 0, gain: 0.0 }
    }
}

impl Engine for Gate {
    fn hop(&self) -> usize {
        HOP
    }

    fn run(&mut self, noisy: &[f32], clean: &mut [f32]) -> anyhow::Result<()> {
        let db = loudness(noisy);
        // Down at once, up slowly: a voice has pauses, a noise has none.
        self.floor += (db - self.floor) * if db < self.floor { 0.2 } else { 0.004 };
        clean.copy_from_slice(noisy);
        self.pass(clean, db, (self.floor + 9.0).clamp(-58.0, -24.0));
        Ok(())
    }
}

/// In dB, where 0 is a whole number of the size of 1.
pub fn loudness(sound: &[f32]) -> f32 {
    let power = sound.iter().map(|v| v * v).sum::<f32>() / sound.len() as f32;
    10.0 * (power + 1e-10).log10()
}

impl Gate {
    /// Ten milliseconds. Opens at once above the limit, and closes a while after the last word.
    pub fn pass(&mut self, sound: &mut [f32], db: f32, limit: f32) {
        self.open_for = if db > limit { 30 } else { self.open_for.saturating_sub(1) };
        let n = sound.len() as f32;
        let (want, step) = if self.open_for > 0 { (1.0, 2.0 / n) } else { (0.0, 0.1 / n) };
        for s in sound {
            self.gain = if self.gain < want {
                (self.gain + step).min(want)
            } else {
                (self.gain - step).max(want)
            };
            *s *= self.gain;
        }
    }
}
