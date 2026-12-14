//! Procedural 48 kHz stereo atmospheric bridge textures across all 12 stations,
//! providing `0 ms` tactile warmth during cold-start model generation before smoothly fading out.

use crate::stations::AmbientProfile;
use std::f32::consts::TAU;

pub struct AmbientSynthesizer {
    profile: AmbientProfile,
    sample_rate: f32,
    rng_l: u64,
    rng_r: u64,
    lp_l: f32,
    lp_r: f32,
    bp_l: f32,
    bp_r: f32,
    crackle_env_l: f32,
    crackle_env_r: f32,
    phase_a: f32,
    phase_b: f32,
    phase_lfo: f32,
}

impl AmbientSynthesizer {
    pub fn new(sample_rate: u32) -> Self {
        Self {
            profile: AmbientProfile::VinylTape,
            sample_rate: sample_rate as f32,
            rng_l: 0x9E37_79B9_7F4A_7C15,
            rng_r: 0xBF58_476D_1CE4_E5B9,
            lp_l: 0.0,
            lp_r: 0.0,
            bp_l: 0.0,
            bp_r: 0.0,
            crackle_env_l: 0.0,
            crackle_env_r: 0.0,
            phase_a: 0.0,
            phase_b: 0.25,
            phase_lfo: 0.0,
        }
    }

    pub fn set_profile(&mut self, profile: AmbientProfile) {
        self.profile = profile;
    }

    #[inline]
    fn next_white(state: &mut u64) -> f32 {
        let mut x = *state;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        *state = x;
        ((x >> 40) as i32 - 8_388_608) as f32 / 8_388_608.0
    }

    /// Render one 48 kHz stereo sample pair `(left, right)` softly calibrated (~ -30 LUFS).
    pub fn next_stereo(&mut self) -> (f32, f32) {
        let wl = Self::next_white(&mut self.rng_l);
        let wr = Self::next_white(&mut self.rng_r);
        let dt = 1.0 / self.sample_rate;

        self.phase_lfo = (self.phase_lfo + 0.14 * dt).fract();
        let lfo = (TAU * self.phase_lfo).sin();

        match self.profile {
            AmbientProfile::VinylTape => {
                // Warm pink/brown tape floor + gentle 33 RPM vinyl micro-dust
                self.lp_l = 0.985 * self.lp_l + 0.015 * wl;
                self.lp_r = 0.985 * self.lp_r + 0.015 * wr;
                if wl > 0.99935 {
                    self.crackle_env_l = 0.035;
                }
                if wr > 0.99935 {
                    self.crackle_env_r = 0.035;
                }
                self.crackle_env_l *= 0.92;
                self.crackle_env_r *= 0.92;

                self.phase_a = (self.phase_a + 110.0 * dt).fract();
                self.phase_b = (self.phase_b + 164.81 * dt).fract();
                let warm_pad =
                    0.008 * (TAU * self.phase_a).sin() + 0.006 * (TAU * self.phase_b).sin();

                let l = 0.045 * self.lp_l + self.crackle_env_l * wl + warm_pad;
                let r = 0.045 * self.lp_r + self.crackle_env_r * wr + warm_pad;
                (l, r)
            }
            AmbientProfile::SoftRain => {
                // Velvet windowpane rain + warm room resonance
                self.lp_l = 0.93 * self.lp_l + 0.07 * wl;
                self.lp_r = 0.93 * self.lp_r + 0.07 * wr;
                self.bp_l = 0.82 * self.bp_l + 0.18 * (wl - self.lp_l);
                self.bp_r = 0.82 * self.bp_r + 0.18 * (wr - self.lp_r);
                if wl > 0.9988 {
                    self.crackle_env_l = 0.022;
                }
                if wr > 0.9988 {
                    self.crackle_env_r = 0.022;
                }
                self.crackle_env_l *= 0.965;
                self.crackle_env_r *= 0.965;
                let swell = 0.85 + 0.15 * lfo;
                let l = swell * (0.030 * self.lp_l + 0.018 * self.bp_l)
                    + self.crackle_env_l * self.bp_l;
                let r = swell * (0.030 * self.lp_r + 0.018 * self.bp_r)
                    + self.crackle_env_r * self.bp_r;
                (l, r)
            }
            AmbientProfile::AnalogChorusAir => {
                // Dreamy analog Juno chorus air + soft tape floor
                self.lp_l = 0.975 * self.lp_l + 0.025 * wl;
                self.lp_r = 0.975 * self.lp_r + 0.025 * wr;
                self.phase_a = (self.phase_a + (220.0 + 0.6 * lfo) * dt).fract();
                self.phase_b = (self.phase_b + (329.63 - 0.6 * lfo) * dt).fract();
                let pad_l = 0.013 * (TAU * self.phase_a).sin() + 0.009 * (TAU * self.phase_b).cos();
                let pad_r = 0.013 * (TAU * self.phase_a).cos() + 0.009 * (TAU * self.phase_b).sin();
                (0.032 * self.lp_l + pad_l, 0.032 * self.lp_r + pad_r)
            }
            AmbientProfile::BreezeStream => {
                // Soft bamboo breeze + harmonic fifth air
                self.lp_l = 0.965 * self.lp_l + 0.035 * wl;
                self.lp_r = 0.965 * self.lp_r + 0.035 * wr;
                let breeze = 0.72 + 0.28 * lfo;
                self.phase_a = (self.phase_a + 146.83 * dt).fract();
                self.phase_b = (self.phase_b + 220.0 * dt).fract();
                let tone = 0.009 * (TAU * self.phase_a).sin() + 0.007 * (TAU * self.phase_b).sin();
                (
                    breeze * 0.036 * self.lp_l + tone,
                    breeze * 0.036 * self.lp_r + tone,
                )
            }
            AmbientProfile::CoastalSurf => {
                // Gentle distant ocean surf wave cycle
                self.lp_l = 0.972 * self.lp_l + 0.028 * wl;
                self.lp_r = 0.972 * self.lp_r + 0.028 * wr;
                let wave = 0.55 + 0.45 * (0.5 + 0.5 * lfo);
                (wave * 0.044 * self.lp_l, wave * 0.044 * self.lp_r)
            }
            AmbientProfile::CosmicTape => {
                // Deep warm cassette floor + subtle celestial fifth drone
                self.lp_l = 0.988 * self.lp_l + 0.012 * wl;
                self.lp_r = 0.988 * self.lp_r + 0.012 * wr;
                self.phase_a = (self.phase_a + 130.81 * dt).fract();
                self.phase_b = (self.phase_b + 196.00 * dt).fract();
                let drone = (0.85 + 0.15 * lfo)
                    * (0.012 * (TAU * self.phase_a).sin() + 0.009 * (TAU * self.phase_b).sin());
                (0.035 * self.lp_l + drone, 0.035 * self.lp_r + drone)
            }
            AmbientProfile::HearthCrackle => {
                // Cozy low-passed wood-hearth rumble + gentle warm ember crackles
                self.lp_l = 0.990 * self.lp_l + 0.010 * wl;
                self.lp_r = 0.990 * self.lp_r + 0.010 * wr;
                self.bp_l = 0.88 * self.bp_l + 0.12 * (wl - self.lp_l);
                self.bp_r = 0.88 * self.bp_r + 0.12 * (wr - self.lp_r);
                if wl > 0.9991 {
                    self.crackle_env_l = 0.042;
                }
                if wr > 0.9991 {
                    self.crackle_env_r = 0.042;
                }
                self.crackle_env_l *= 0.94;
                self.crackle_env_r *= 0.94;
                let glow = 0.82 + 0.18 * lfo;
                let l = glow * 0.055 * self.lp_l + self.crackle_env_l * self.bp_l;
                let r = glow * 0.055 * self.lp_r + self.crackle_env_r * self.bp_r;
                (l, r)
            }
            AmbientProfile::LibraryAir => {
                // Quiet wood-paneled library air + ultra-faint antique record patina
                self.lp_l = 0.986 * self.lp_l + 0.014 * wl;
                self.lp_r = 0.986 * self.lp_r + 0.014 * wr;
                if wl > 0.9996 {
                    self.crackle_env_l = 0.018;
                }
                if wr > 0.9996 {
                    self.crackle_env_r = 0.018;
                }
                self.crackle_env_l *= 0.93;
                self.crackle_env_r *= 0.93;
                self.phase_a = (self.phase_a + 130.81 * dt).fract();
                self.phase_b = (self.phase_b + 196.00 * dt).fract();
                let room_tone =
                    0.006 * (TAU * self.phase_a).sin() + 0.004 * (TAU * self.phase_b).sin();
                let l = 0.036 * self.lp_l + self.crackle_env_l * wl + room_tone;
                let r = 0.036 * self.lp_r + self.crackle_env_r * wr + room_tone;
                (l, r)
            }
            AmbientProfile::TapeMist => {
                // Soft pastel dream-pop stereo chorus mist + silky tape floor
                self.lp_l = 0.980 * self.lp_l + 0.020 * wl;
                self.lp_r = 0.980 * self.lp_r + 0.020 * wr;
                self.phase_a = (self.phase_a + (164.81 + 0.45 * lfo) * dt).fract();
                self.phase_b = (self.phase_b + (246.94 - 0.45 * lfo) * dt).fract();
                let pad_l = 0.011 * (TAU * self.phase_a).sin() + 0.008 * (TAU * self.phase_b).sin();
                let pad_r = 0.011 * (TAU * self.phase_a).cos() + 0.008 * (TAU * self.phase_b).cos();
                (0.034 * self.lp_l + pad_l, 0.034 * self.lp_r + pad_r)
            }
            AmbientProfile::CartridgeHum => {
                // Warm low-passed evening console air + soft rounded 16-bit harmonic shimmer
                self.lp_l = 0.982 * self.lp_l + 0.018 * wl;
                self.lp_r = 0.982 * self.lp_r + 0.018 * wr;
                self.phase_a = (self.phase_a + 261.63 * dt).fract();
                self.phase_b = (self.phase_b + 392.00 * dt).fract();
                let breath = 0.65 + 0.35 * lfo;
                let chime_l = breath
                    * (0.008 * (TAU * self.phase_a).sin() + 0.005 * (TAU * self.phase_b).sin());
                let chime_r = breath
                    * (0.008 * (TAU * self.phase_a).sin() + 0.005 * (TAU * self.phase_b).cos());
                (0.032 * self.lp_l + chime_l, 0.032 * self.lp_r + chime_r)
            }
            AmbientProfile::GladeWind => {
                // Gentle sunlit woodland breeze + soft airy open-fifth harp shimmer
                self.lp_l = 0.968 * self.lp_l + 0.032 * wl;
                self.lp_r = 0.968 * self.lp_r + 0.032 * wr;
                let breeze = 0.68 + 0.32 * lfo;
                self.phase_a = (self.phase_a + 146.83 * dt).fract();
                self.phase_b = (self.phase_b + 293.66 * dt).fract();
                let shimmer = (0.75 + 0.25 * lfo)
                    * (0.007 * (TAU * self.phase_a).sin() + 0.004 * (TAU * self.phase_b).sin());
                (
                    breeze * 0.035 * self.lp_l + shimmer,
                    breeze * 0.035 * self.lp_r + shimmer,
                )
            }
            AmbientProfile::WarmNightRoom => {
                // Ultra-deep brownian bedroom stillness + slow sleepy warm cushion
                self.lp_l = 0.992 * self.lp_l + 0.008 * wl;
                self.lp_r = 0.992 * self.lp_r + 0.008 * wr;
                self.phase_a = (self.phase_a + 87.31 * dt).fract();
                self.phase_b = (self.phase_b + 130.81 * dt).fract();
                let breath = 0.78 + 0.22 * lfo;
                let cushion = breath
                    * (0.011 * (TAU * self.phase_a).sin() + 0.007 * (TAU * self.phase_b).sin());
                (0.048 * self.lp_l + cushion, 0.048 * self.lp_r + cushion)
            }
        }
    }
}
