//! Causal stereo polyphase FIR. Build the table once, before starting CoreAudio.
//! The prefix of the mix buffer holds the last TAPS source frames across calls.
use super::INTERNAL_SAMPLE_RATE;
use std::f64::consts::PI;

const TAPS: usize = 160;
pub(super) const HISTORY: usize = TAPS * 2;
const SOURCE: u64 = INTERNAL_SAMPLE_RATE as u64;

pub(super) struct DeviceRate {
    pub rate: u32,
    phase: u64,
    kernels: Vec<[f32; TAPS]>,
}

impl DeviceRate {
    pub fn new(rate: u32) -> Self {
        let rate = rate.max(8_000);
        let mut gcd = rate;
        let mut b = INTERNAL_SAMPLE_RATE;
        while b != 0 {
            (gcd, b) = (b, gcd % b);
        }
        // Exact phases for common hardware rates (147 at 44.1 kHz).
        let phases = if rate == INTERNAL_SAMPLE_RATE {
            0
        } else {
            (rate / gcd).min(2048)
        };
        // Leave room for the Blackman transition band below the lower Nyquist.
        let cutoff = (rate.min(INTERNAL_SAMPLE_RATE) as f64 / SOURCE as f64 - 0.043).max(0.1);
        let kernels = (0..phases)
            .map(|p| {
                let frac = p as f64 / phases as f64;
                let taps: [f64; TAPS] = std::array::from_fn(|i| {
                    let x = i as f64 - (TAPS / 2 - 1) as f64 - frac;
                    let w = PI * x / (TAPS / 2) as f64;
                    let window = 0.42 + 0.5 * w.cos() + 0.08 * (2.0 * w).cos();
                    let sinc = if x == 0.0 {
                        cutoff
                    } else {
                        (PI * cutoff * x).sin() / (PI * x)
                    };
                    window * sinc
                });
                let dc: f64 = taps.iter().sum();
                taps.map(|x| (x / dc) as f32)
            })
            .collect();
        Self {
            rate,
            phase: 0,
            kernels,
        }
    }

    pub fn source_frames(&self, output_frames: usize) -> usize {
        ((self.phase + output_frames as u64 * SOURCE) / self.rate as u64) as usize
    }

    pub fn write(&mut self, mix: &mut [f32], output: &mut [f32], channels: usize) {
        if self.rate == INTERNAL_SAMPLE_RATE {
            let samples = &mix[HISTORY..];
            if channels == 2 {
                output.copy_from_slice(samples);
            } else {
                for (dst, pair) in output
                    .chunks_exact_mut(channels)
                    .zip(samples.as_chunks::<2>().0.iter())
                {
                    write_frame(dst, pair[0], pair[1]);
                }
            }
            return;
        }
        let rate = u64::from(self.rate);
        let mut phase = self.phase;
        for dst in output.chunks_exact_mut(channels) {
            let start = (phase / rate) as usize * 2;
            let kernel =
                &self.kernels[((phase % rate) * self.kernels.len() as u64 / rate) as usize];
            // Filter deviations from the center sample for exact DC gain.
            let (a, b) = (mix[start + TAPS - 2], mix[start + TAPS - 1]);
            let (mut l, mut r) = (0.0, 0.0);
            for (pair, weight) in mix[start..start + HISTORY]
                .as_chunks::<2>()
                .0
                .iter()
                .zip(kernel)
            {
                l += (pair[0] - a) * weight;
                r += (pair[1] - b) * weight;
            }
            // Reconstruction can overshoot the original samples.
            write_frame(dst, (a + l).clamp(-1.0, 1.0), (b + r).clamp(-1.0, 1.0));
            phase += SOURCE;
        }
        self.phase = phase % rate;
        mix.copy_within(mix.len() - HISTORY.., 0);
    }
}

fn write_frame(dst: &mut [f32], l: f32, r: f32) {
    dst[0] = l;
    if dst.len() > 1 {
        dst[1] = r;
        dst[2..].fill(0.0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn passband_and_alias_rejection_on_headphones() {
        for (input, probe) in [
            (8000., 4100.),
            (16000., 12100.),
            (18000., 14100.),
            (20000., 16100.),
            (23000., 21100.),
        ] {
            let mut src = DeviceRate::new(44_100);
            let mut mix = vec![0.; HISTORY + 2 * 48_000];
            for (i, frame) in mix[HISTORY..].as_chunks_mut::<2>().0.iter_mut().enumerate() {
                frame[0] = (0.5 * (2.0 * PI * input * i as f64 / 48000.).sin()) as f32;
            }
            let mut out = vec![0.; 2 * 44_100];
            src.write(&mut mix, &mut out, 2);
            assert!(out.as_chunks::<2>().0.iter().all(|s| s[1] == 0.));
            // Analyze 0.9 s, excluding the initial filter delay.
            let level = |hz: f64| {
                let mut re = 0.;
                let mut im = 0.;
                for (i, frame) in out[8820..].as_chunks::<2>().0.iter().enumerate() {
                    let (sin, cos) = (2.0 * PI * hz * i as f64 / 44100.).sin_cos();
                    re += cos * frame[0] as f64;
                    im += sin * frame[0] as f64;
                }
                20.0 * (4.0 * re.hypot(im) / 39690.).log10()
            };
            eprintln!(
                "{input} Hz gain {:.5} dB, {probe} Hz image {:.1} dB",
                level(input),
                level(probe)
            );
            if input < 22050. {
                assert!(level(input).abs() < 0.02);
            }
            assert!(level(probe) < -75.);
        }
    }
}
