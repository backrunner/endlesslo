//! Append-only PCM. MLX publishes immutable chunks, so rendering never waits
//! for another thread to measure loudness or copy a large window of samples.
use super::level;
use super::INTERNAL_SAMPLE_RATE;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

const RATE: usize = INTERNAL_SAMPLE_RATE as usize;
// A normal full window commits 20.48 s. Retain a floor for short chunks
// and refills, where an unusually fast callback can underpredict the gap.
const MIN_RESERVE: usize = RATE * 512 / 100;
const BRIDGE_FRAMES: usize = RATE * 3 / 5;

type Link = Arc<OnceLock<Chunk>>;
struct Chunk {
    samples: Vec<f32>,
    next: Link,
}

struct Writer {
    tail: Link,
    last_elapsed: f64,
    gain: f32,
    limiter: f32,
}

pub struct LiveStreamBuffer {
    first: Link,
    writer: Mutex<Writer>,
    expected: usize,
    available: AtomicUsize,
    complete: AtomicBool,
    reserve: AtomicUsize,
    pub(crate) refills: AtomicUsize,
}

// Forecast the gap to the next commit, not the total time since model
// startup. On hardware below realtime, also cover the projected deficit
// over the rest of this song. A final chunk is always playable.
fn reserve_frames(total: usize, added: usize, gap: f64, expected: usize) -> usize {
    if total < MIN_RESERVE || added == 0 {
        return MIN_RESERVE;
    }
    let hop = acemusic_mlx::stages::HOP_FRAMES * RATE / acemusic_mlx::stages::FRAMES_PER_SECOND;
    let forecast = if total < hop {
        // A partial hop does not predict the cost of a full window.
        gap * 2.4
    } else {
        let render_ratio = gap * RATE as f64 / added as f64;
        let remaining = expected.saturating_sub(total) as f64 / RATE as f64;
        gap * 1.35 + remaining * (render_ratio - 1.0).max(0.0)
    };
    MIN_RESERVE.max(((forecast + 0.85) * RATE as f64).ceil() as usize)
}

impl LiveStreamBuffer {
    pub fn new(duration_sec: f32) -> Arc<Self> {
        let first = Link::default();
        Arc::new(Self {
            writer: Mutex::new(Writer {
                tail: first.clone(),
                last_elapsed: 0.0,
                gain: 1.0,
                limiter: 1.0,
            }),
            first,
            expected: (duration_sec * RATE as f32) as usize,
            available: AtomicUsize::new(0),
            complete: AtomicBool::new(false),
            reserve: AtomicUsize::new(MIN_RESERVE),
            refills: AtomicUsize::new(0),
        })
    }

    pub fn push_chunk(&self, samples: &[f32], is_final: bool) {
        self.publish(samples.to_vec(), is_final, 0.0);
    }

    pub(crate) fn publish(&self, samples: Vec<f32>, is_final: bool, elapsed: f64) -> bool {
        let gain = level::gain_for(&samples, 3.0).unwrap_or(1.0);
        self.append(samples, Some(gain), is_final, elapsed)
    }

    pub(super) fn append(
        &self,
        mut samples: Vec<f32>,
        gain: Option<f32>,
        is_final: bool,
        elapsed: f64,
    ) -> bool {
        let mut writer = self.writer.lock().unwrap();
        let prev = self.available_frames();
        let added = samples.len() / 2;
        let total = prev + added;
        let gap = (elapsed - writer.last_elapsed).max(0.0);
        let reserve = reserve_frames(total, added, gap, self.expected);
        if added > 0 {
            writer.last_elapsed = elapsed;
            if let Some(gain) = gain {
                // Never lift a quiet outro. Apply the transition before
                // publication so seeks hear exactly the same gain envelope.
                let start = if prev == 0 { gain } else { writer.gain };
                let target = if is_final {
                    start.min(gain)
                } else {
                    start + 0.35 * (gain - start)
                };
                writer.limiter = level::apply_level(&mut samples, start, target, writer.limiter);
                writer.gain = target;
            }
            let next = Link::default();
            let chunk = Chunk {
                samples,
                next: next.clone(),
            };
            assert!(writer.tail.set(chunk).is_ok());
            writer.tail = next;
            self.reserve.store(reserve, Ordering::Relaxed);
            self.available.store(total, Ordering::Release);
        }
        if is_final {
            self.complete.store(true, Ordering::Release);
        }
        total > 0 && (is_final || total >= reserve)
    }

    pub(super) fn completed_frames(&self) -> Option<usize> {
        self.complete
            .load(Ordering::Acquire)
            .then(|| self.available_frames())
    }

    pub fn available_frames(&self) -> usize {
        self.available.load(Ordering::Acquire)
    }

    #[cfg(test)]
    pub(crate) fn opening_second(&self) -> Vec<f32> {
        self.first.get().unwrap().samples[..2 * RATE].to_vec()
    }
}

pub struct LiveReader {
    pub(super) buffer: Arc<LiveStreamBuffer>,
    current: Link,
    offset: usize,
    pub(super) envelope: f32,
    waiting: bool,
}

impl LiveReader {
    pub(super) fn complete(&self) -> bool {
        self.buffer.complete.load(Ordering::Acquire)
    }

    pub(super) fn new(buffer: Arc<LiveStreamBuffer>) -> Self {
        Self {
            current: buffer.first.clone(),
            buffer,
            offset: 0,
            envelope: 1.0,
            waiting: false,
        }
    }

    pub(super) fn at(buffer: Arc<LiveStreamBuffer>, mut frame: usize) -> Option<Self> {
        if frame >= buffer.completed_frames()? {
            return None;
        }
        let mut reader = Self::new(buffer);
        loop {
            let chunk = reader.current.get()?;
            let frames = chunk.samples.len() / 2;
            if frame < frames {
                reader.offset = frame;
                return Some(reader);
            }
            frame -= frames;
            reader.current = chunk.next.clone();
        }
    }

    pub(super) fn render(
        &mut self,
        dst: &mut [f32],
        cursor: &mut usize,
        total: &mut usize,
        primary: bool,
    ) -> bool {
        let complete = self.buffer.complete.load(Ordering::Acquire);
        let available = self.buffer.available_frames();
        *total = if complete {
            available
        } else {
            self.buffer.expected.max(available)
        };
        let ahead = available.saturating_sub(*cursor);
        if self.waiting && !complete && ahead < self.buffer.reserve.load(Ordering::Relaxed) {
            return false;
        }
        self.waiting = false;
        let take = ahead.min(dst.len() / 2);
        let mut done = 0;
        while done < take {
            // The release of 'available' follows publication of all these links.
            let Some(chunk) = self.current.get() else {
                break;
            };
            let n = (chunk.samples.len() / 2 - self.offset).min(take - done);
            for i in 0..n {
                let from = (self.offset + i) * 2;
                let to = (done + i) * 2;
                if primary {
                    // Fade into ambient before running dry. If a window arrives
                    // during the fade, rise smoothly from the current level.
                    let ceiling = if complete {
                        1.0
                    } else {
                        ((ahead - done - i) as f32 / BRIDGE_FRAMES as f32).min(1.0)
                    };
                    self.envelope = (self.envelope + 1.0 / BRIDGE_FRAMES as f32).min(ceiling);
                }
                let level = self.envelope;
                dst[to] = chunk.samples[from] * level;
                dst[to + 1] = chunk.samples[from + 1] * level;
            }
            done += n;
            self.offset += n;
            if self.offset == chunk.samples.len() / 2 {
                self.current = chunk.next.clone();
                self.offset = 0;
            }
        }
        *cursor += done;
        if primary && !complete && *cursor == available {
            self.waiting = true;
            self.envelope = 0.0;
            self.buffer.refills.fetch_add(1, Ordering::Relaxed);
        }
        complete && *cursor >= available
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_quiet_opening_gets_at_most_three_db_and_a_soft_outro_stays_soft() {
        let tone = |level: f32| {
            (0..RATE)
                .flat_map(|i| {
                    let x = level * (std::f32::consts::TAU * 440. * i as f32 / RATE as f32).sin();
                    [x, -x]
                })
                .collect::<Vec<f32>>()
        };
        let buffer = LiveStreamBuffer::new(3.);
        buffer.publish(tone(0.001), false, 1.);
        let first = buffer.first.get().unwrap();
        assert!((first.samples.iter().copied().fold(0., f32::max) - 0.001413).abs() < 1e-6);
        buffer.publish(tone(0.4), false, 2.);
        let gain = buffer.writer.lock().unwrap().gain;
        buffer.publish(tone(0.001), true, 3.);
        assert_eq!(buffer.writer.lock().unwrap().gain, gain);
    }

    #[test]
    fn a_slow_generator_needs_more_than_a_single_hop_of_audio() {
        let hop = RATE * 2048 / 100;
        let duration = RATE * 160;
        let fast = reserve_frames(hop, hop - MIN_RESERVE, 3.5, duration);
        let slow = reserve_frames(hop, hop - MIN_RESERVE, 20.0, duration);
        assert!(fast <= hop);
        assert!(slow > hop);
        // Even when the model remains slower than playback the reserve
        // eventually covers the smaller remaining part of the track.
        assert!(reserve_frames(6 * hop, hop, 25.0, duration) < 6 * hop);
    }

    #[test]
    fn completed_short_tail_bypasses_the_refill_threshold() {
        let buffer = LiveStreamBuffer::new(120.0);
        assert!(!buffer.append(vec![0.1; RATE * 2], None, false, 1.0));
        let mut reader = LiveReader::new(buffer.clone());
        let (mut pos, mut duration) = (0, 0);
        let mut out = vec![0.0; RATE * 2];
        assert!(!reader.render(&mut out, &mut pos, &mut duration, true));
        assert_eq!(pos, RATE);
        assert!(buffer.append(vec![0.1; RATE], None, true, 10.0));
        out.fill(0.0);
        assert!(reader.render(&mut out, &mut pos, &mut duration, true));
        assert_eq!(pos, RATE * 3 / 2);
        assert_eq!(pos, duration);
        assert!(out[RATE - 1] > 0.0);
        assert!(out[RATE..].iter().all(|x| *x == 0.0));
    }
}
