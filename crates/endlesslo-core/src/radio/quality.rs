//! Choose once per song. A promoted prewarm and a regenerated favorite must
//! keep the same diffusion settings even if the machine gets faster or slower.
use acemusic_mlx::GenerationOutput;

#[derive(Clone, Copy, Debug, PartialEq)]
pub(super) struct Quality {
    pub steps: u32,
    pub cfg: f32,
}

const BASE: Quality = Quality {
    steps: 16,
    cfg: 1.0,
};
const OPTIONS: [Quality; 5] = [
    BASE,
    Quality {
        steps: 20,
        cfg: 1.0,
    },
    Quality {
        steps: 24,
        cfg: 1.0,
    },
    Quality {
        steps: 16,
        cfg: 1.25,
    },
    Quality {
        steps: 24,
        cfg: 1.25,
    },
];

impl Quality {
    fn evaluations(self) -> f64 {
        // Explicit 2nd-order Midpoint takes two evaluations per step. Any CFG > 1
        // runs the backbone again with null conditioning at *every* evaluation.
        (self.steps * 2) as f64 * if self.cfg > 1.0 { 2.0 } else { 1.0 }
    }
}

#[derive(Default)]
pub(super) struct Budget {
    cost: Option<Cost>,
}

struct Cost {
    overhead: f64,
    per_eval: f64,
}

impl Budget {
    pub fn observe(&mut self, quality: Quality, output: &GenerationOutput, stalled: bool) {
        let m = &output.metrics;
        self.record(
            quality,
            output.duration_seconds as f64,
            m.wall_seconds,
            m.dit_seconds,
            stalled,
        );
    }

    fn record(&mut self, q: Quality, duration: f64, wall: f64, dit: f64, stalled: bool) {
        if stalled
            || !duration.is_finite()
            || duration < 30.0
            || !wall.is_finite()
            || !(dit > 0.0 && dit < wall)
        {
            self.cost = None;
            return;
        }
        // Seconds of work per second of music. Include LM, decoding, window
        // overlaps and callback work, but only scale DiT with solver cost.
        let overhead = (wall - dit) / duration;
        let per_eval = dit / (duration * q.evaluations());
        let mut next = Cost { overhead, per_eval };
        if let Some(prev) = &self.cost {
            // Respond to contention immediately, recover more gradually.
            next.overhead = overhead.max(0.5 * (prev.overhead + overhead));
            next.per_eval = per_eval.max(0.5 * (prev.per_eval + per_eval));
        }
        self.cost = Some(next);
    }

    pub fn choose(&self, live: bool, duration: f32, deadline: Option<f32>) -> Quality {
        let Some(cost) = &self.cost else { return BASE };
        // Live selections need a fast opening. Reserve capacity for GPU
        // contention, a longer final window, and encoding the next track.
        let mut limit: f64 = if live { 0.48 } else { 0.70 };
        if let Some(remaining) = deadline {
            limit = limit.min((remaining as f64 - 5.0) / duration as f64);
        }
        OPTIONS
            .into_iter()
            .rev()
            .find(|option| {
                (!live || option.cfg == 1.0 && option.steps <= 24)
                    && cost.overhead + cost.per_eval * option.evaluations() <= limit
            })
            .unwrap_or(BASE)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cost_includes_guidance_and_deadlines_and_reacts_to_slowdowns() {
        let mut b = Budget::default();
        assert_eq!(b.choose(false, 150., None), BASE);
        b.record(BASE, 150., 36., 16., false);
        assert_eq!(b.choose(true, 150., None).steps, 24);
        let guided = b.choose(false, 150., None);
        assert_eq!(
            guided,
            Quality {
                steps: 24,
                cfg: 1.25
            }
        );
        assert_eq!(b.choose(false, 150., Some(55.)).cfg, 1.);
        assert_eq!(b.choose(false, 150., Some(55.)).steps, 24);
        assert_eq!(b.choose(false, 150., Some(25.)), BASE);
        b.record(guided, 150., 86., 66., false);
        assert_eq!(b.choose(false, 150., None), guided);
        b.record(guided, 150., 192., 78., false);
        assert_eq!(b.choose(false, 150., None), BASE);
        b.record(BASE, 150., 30., 10., true);
        assert_eq!(b.choose(true, 150., None), BASE);
        b.record(BASE, 150., f64::NAN, 10., false);
        assert_eq!(b.choose(false, 150., None), BASE);
    }
}
