//! Loudness matching and stereo-linked peak control on the producer threads.
//! The mixer can play a single mastered track at unity without reshaping peaks.
use acemusic_mlx::{measure_integrated_lufs_48k, DEFAULT_CEILING_DBTP, DEFAULT_TARGET_LUFS};
use std::f64::consts::PI;

const BLOCK: usize = 240; // 5 ms at 48 kHz
const TAPS: usize = 24;

pub(crate) fn master(samples: &mut [f32]) {
    let gain = gain_for(samples, 18.0).unwrap_or(1.0);
    apply_level(samples, gain, gain, 1.0);
}

pub(super) fn gain_for(samples: &[f32], max_boost: f32) -> Option<f32> {
    measure_integrated_lufs_48k(samples)
        .map(|lufs| 10f32.powf((DEFAULT_TARGET_LUFS - lufs).clamp(-18.0, max_boost) / 20.0))
}

// Three intersample estimates plus the original sample = 4x peak detection.
// A short windowed sinc suffices for detection, not used in the audio itself.
fn peak_filters() -> [[f32; TAPS]; 3] {
    std::array::from_fn(|phase| {
        let taps: [f64; TAPS] = std::array::from_fn(|i| {
            let x = i as f64 - (TAPS / 2 - 1) as f64 - (phase + 1) as f64 / 4.;
            let window = 0.5 + 0.5 * (PI * x / (TAPS / 2) as f64).cos();
            window * (PI * x).sin() / (PI * x)
        });
        let sum: f64 = taps.iter().sum();
        taps.map(|x| (x / sum) as f32)
    })
}

fn peak_limits(samples: &[f32]) -> Vec<f32> {
    let filters = peak_filters();
    // Allow for gain interpolation, estimation error and PCM quantization.
    let ceiling = 10f32.powf((DEFAULT_CEILING_DBTP - 0.1) / 20.0);
    let norm = filters
        .iter()
        .map(|taps| taps.iter().map(|x| x.abs()).sum::<f32>())
        .fold(1., f32::max);
    let mut limits = Vec::with_capacity(samples.len().div_ceil(2 * BLOCK));
    for start in (0..samples.len()).step_by(2 * BLOCK) {
        // Include the FIR support on both sides of a block boundary.
        let area =
            &samples[start.saturating_sub(TAPS)..(start + 2 * BLOCK + TAPS).min(samples.len())];
        let mut peak = area.iter().fold(0f32, |a, x| a.max(x.abs()));
        // Triangle inequality: even fully constructive interpolation is safe.
        if peak * norm > ceiling {
            for window in area.windows(2 * TAPS).step_by(2) {
                for filter in &filters {
                    let (mut l, mut r) = (0., 0.);
                    for (frame, w) in window.as_chunks::<2>().0.iter().zip(filter) {
                        l += frame[0] * w;
                        r += frame[1] * w;
                    }
                    peak = peak.max(l.abs()).max(r.abs());
                }
            }
        }
        limits.push(if peak > ceiling { ceiling / peak } else { 1.0 });
    }
    limits
}

// Return the final limiter gain for the next live window. Both endpoints
// of a ramp respect this block's cap. Look ahead one block, release over 100 ms.
pub(super) fn apply_level(samples: &mut [f32], from: f32, to: f32, previous: f32) -> f32 {
    let ramp = (samples.len() / 2).clamp(1, 24_000);
    for (i, pair) in samples.as_chunks_mut::<2>().0.iter_mut().enumerate() {
        let gain = from + (to - from) * ((i + 1).min(ramp) as f32 / ramp as f32);
        for sample in pair {
            *sample = if sample.is_finite() {
                *sample * gain
            } else {
                0.
            };
        }
    }
    let limits = peak_limits(samples);
    let mut last = previous;
    for (i, block) in samples.chunks_mut(2 * BLOCK).enumerate() {
        let a = last.min(limits[i]);
        let b = (a + 0.05 * (1.0 - a))
            .min(limits[i])
            .min(limits.get(i + 1).copied().unwrap_or(1.));
        if a < 1.0 || b < 1.0 {
            let step = (b - a) / (block.len() / 2) as f32;
            for (j, pair) in block.as_chunks_mut::<2>().0.iter_mut().enumerate() {
                let gain = a + step * j as f32;
                pair[0] *= gain;
                pair[1] *= gain;
            }
        }
        last = b;
    }
    last
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn intersample_peaks_get_stereo_linked_gain_without_flattening_quiet_transients() {
        // Quarter-rate sine at 45 degrees: samples peak at 0.8, waveform at 1.13.
        let mut tone = [0.8, -0.4, 0.8, -0.4, -0.8, 0.4, -0.8, 0.4].repeat(BLOCK * 3);
        assert!(peak_limits(&tone).iter().all(|&cap| cap < 0.8));
        apply_level(&mut tone, 1., 1., 1.);
        assert!(tone
            .as_chunks::<2>()
            .0
            .iter()
            .all(|pair| pair[0] == -2.0 * pair[1]));
        assert!(peak_limits(&tone).iter().all(|&cap| cap > 0.999));
        let mut clean = vec![0.; 4 * BLOCK];
        clean[BLOCK * 2] = 0.85;
        let original = clean.clone();
        apply_level(&mut clean, 1., 1., 1.);
        assert_eq!(clean, original);
        clean[10] = f32::NAN;
        master(&mut clean);
        assert!(clean.iter().all(|v| v.is_finite()));
    }
}
