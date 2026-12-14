//! Real-time 48 kHz Dual-Deck CoreAudio mixer with:
//! - Equal-power cosine crossfade (`sin`/`cos`) on track transitions, skips, and station switches
//! - Smooth play/pause micro-fade envelope (zero clicks/pops)
//! - Procedural ambient bridge crossfading into streamed audio
//! - Producer-side loudness matching and stereo-linked peak control
//! - Band-limited polyphase device sample-rate adapter (supports 44.1 / 48 / 88.2 / 96 kHz outputs)
//! - Lock-light 60 Hz 16-band audio spectrum & energy telemetry for the Swift Metal shader

use crate::ambient::AmbientSynthesizer;
use crate::stations::AmbientProfile;
use acemusic_mlx::{DEFAULT_CEILING_DBTP, DEFAULT_TARGET_LUFS};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use quaaudio::QaaStreamDecoder;
use std::f32::consts::FRAC_PI_2;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

pub const INTERNAL_SAMPLE_RATE: u32 = 48_000;

pub(crate) mod level;
mod live;
mod resample;
pub use live::{LiveReader, LiveStreamBuffer};
use resample::{DeviceRate, HISTORY};

pub enum DeckSource {
    Qaa(Box<QaaStreamDecoder>),
    Live(LiveReader),
}

pub struct DeckMeta {
    pub track_id: String,
    pub station_index: usize,
    pub seed: u64,
    pub bpm: f32,
    pub keyscale: String,
    pub is_liked: bool,
    pub is_rediscovery: bool,
    pub is_live_stream: bool,
}

const SEEK_FRAMES: usize = INTERNAL_SAMPLE_RATE as usize * 24 / 1000;
pub(crate) const AUTO_FADE_SECONDS: f32 = 1.25;
const NEAR_END_FRAMES: usize = (INTERNAL_SAMPLE_RATE as f32 * AUTO_FADE_SECONDS) as usize;

#[derive(Clone)]
enum SeekOrigin {
    Qaa(Arc<[u8]>, usize),
    Buffered(Arc<LiveStreamBuffer>),
}

impl SeekOrigin {
    fn frames(&self) -> Option<usize> {
        match self {
            Self::Qaa(_, frames) => Some(*frames),
            Self::Buffered(buffer) => buffer.completed_frames(),
        }
        .filter(|&frames| frames > 0)
    }

    // Runs on the transport thread without either audio lock. Warm the target
    // cluster here so a jump never makes CoreAudio open a file or prime a decoder.
    fn prepare(&self, seconds: f64) -> Option<ReadHead> {
        let total = self.frames()?;
        let frame =
            ((seconds * INTERNAL_SAMPLE_RATE as f64).round() as usize).min(total.saturating_sub(1));
        let source = match self {
            Self::Qaa(bytes, _) => {
                let mut decoder = QaaStreamDecoder::new(bytes.clone()).ok()?;
                decoder.seek_to_sample(frame as u64).ok()?;
                if decoder.read_interleaved_f32(&mut [0.0; 2]).ok()? != 2 {
                    return None;
                }
                decoder.seek_to_sample(frame as u64).ok()?;
                DeckSource::Qaa(Box::new(decoder))
            }
            Self::Buffered(buffer) => DeckSource::Live(LiveReader::at(buffer.clone(), frame)?),
        };
        Some(ReadHead::new(source, frame, total))
    }
}

pub struct AudioDeck {
    pub meta: DeckMeta,
    origin: SeekOrigin,
    head: ReadHead,
    // Independent of the station crossfade. A seek can occur while a previous
    // song is still fading out without resetting either track's gain.
    seek_tail: Option<(ReadHead, Fade)>,
}

impl AudioDeck {
    pub fn from_qaa(meta: DeckMeta, bytes: Arc<[u8]>) -> Result<Self, quaaudio::QuaAudioError> {
        let decoder = QaaStreamDecoder::new(bytes.clone())?;
        let total = decoder.header().total_samples as usize;
        Ok(Self {
            meta,
            origin: SeekOrigin::Qaa(bytes, total),
            head: ReadHead::new(DeckSource::Qaa(Box::new(decoder)), 0, total),
            seek_tail: None,
        })
    }

    pub fn from_live(meta: DeckMeta, live: Arc<LiveStreamBuffer>, expected_dur_sec: f32) -> Self {
        let total = live
            .completed_frames()
            .unwrap_or_else(|| (expected_dur_sec.max(4.0) * INTERNAL_SAMPLE_RATE as f32) as usize);
        Self {
            meta,
            origin: SeekOrigin::Buffered(live.clone()),
            head: ReadHead::new(DeckSource::Live(LiveReader::new(live)), 0, total),
            seek_tail: None,
        }
    }

    pub fn position_sec(&self) -> f32 {
        self.head.cursor_frames as f32 / INTERNAL_SAMPLE_RATE as f32
    }

    pub fn duration_sec(&self) -> f32 {
        self.head.total_frames as f32 / INTERNAL_SAMPLE_RATE as f32
    }

    pub fn remaining_frames(&self) -> usize {
        self.head
            .total_frames
            .saturating_sub(self.head.cursor_frames)
    }

    pub fn is_finished(&self) -> bool {
        self.head.finished && self.seek_tail.is_none()
    }

    fn seek(&mut self, head: ReadHead, audible: bool) {
        let old = std::mem::replace(&mut self.head, head);
        self.seek_tail = audible.then(|| (old, Fade::new(SEEK_FRAMES)));
        // Respect a deliberate jump into the last few seconds.
        self.head.play_to_end = self.remaining_frames() <= NEAR_END_FRAMES + SEEK_FRAMES;
    }

    fn render_48k(&mut self, dst: &mut [f32], primary: bool) {
        self.head.render_48k(dst, primary);
        let Some((old, fade)) = &mut self.seek_tail else {
            return;
        };
        let n = (dst.len() / 2).min(fade.frames - fade.cursor);
        let mut tail = [0.0; SEEK_FRAMES * 2];
        old.render_48k(&mut tail[..2 * n], false);
        for i in 0..n {
            let (a, b) = (fade.outgoing(), fade.incoming());
            for index in [2 * i, 2 * i + 1] {
                dst[index] = tail[index] * a + dst[index] * b;
            }
            fade.cursor += 1;
        }
        if fade.cursor >= fade.frames {
            self.seek_tail = None;
        }
    }
}

struct ReadHead {
    source: DeckSource,
    cursor_frames: usize,
    total_frames: usize,
    finished: bool,
    play_to_end: bool,
}

impl ReadHead {
    fn new(source: DeckSource, cursor_frames: usize, total_frames: usize) -> Self {
        Self {
            source,
            cursor_frames,
            total_frames,
            finished: false,
            play_to_end: false,
        }
    }

    fn fade_end(dst: &mut [f32], remaining: usize) {
        // A deliberate jump into the outro bypasses the station crossfade.
        // Taper the final 5 ms even if the target ends inside the seek fade.
        const END_RAMP: usize = INTERNAL_SAMPLE_RATE as usize / 200;
        let end = remaining.min(dst.len() / 2);
        for i in remaining.saturating_sub(END_RAMP)..end {
            let gain = (remaining - i - 1) as f32 / END_RAMP as f32;
            dst[i * 2] *= gain;
            dst[i * 2 + 1] *= gain;
        }
    }

    /// Fill `dst` (`frames * 2` interleaved floats @ 48 kHz). Pads trailing zeros on underrun/EOF.
    fn render_48k(&mut self, dst: &mut [f32], primary: bool) {
        dst.fill(0.0);
        let frames = dst.len() / 2;
        if frames == 0 || self.finished {
            return;
        }

        let start = self.cursor_frames;
        match &mut self.source {
            DeckSource::Qaa(dec) => match dec.read_interleaved_f32(dst) {
                Ok(floats_read) => {
                    let f_read = floats_read / 2;
                    self.cursor_frames += f_read;
                    if f_read < frames || self.cursor_frames >= self.total_frames {
                        self.finished = true;
                    }
                }
                Err(_) => {
                    self.finished = true;
                }
            },
            DeckSource::Live(reader) => {
                self.finished = reader.render(
                    dst,
                    &mut self.cursor_frames,
                    &mut self.total_frames,
                    primary,
                );
            }
        }
        if self.play_to_end {
            Self::fade_end(dst, self.total_frames.saturating_sub(start));
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub struct AudioTelemetry {
    pub is_playing: bool,
    pub is_crossfading: bool,
    pub ambient_active: bool,
    pub volume: f32,
    pub position_sec: f32,
    pub seek_token: u64,
    pub duration_sec: f32,
    pub output_lufs: f32,
    pub bass_energy: f32,
    pub mid_energy: f32,
    pub high_energy: f32,
    pub overall_energy: f32,
    pub spectrum_bands: [f32; 16],
}

impl Default for AudioTelemetry {
    fn default() -> Self {
        Self {
            is_playing: false,
            is_crossfading: false,
            ambient_active: false,
            volume: 0.82,
            position_sec: 0.0,
            seek_token: 0,
            duration_sec: 0.0,
            output_lufs: DEFAULT_TARGET_LUFS,
            bass_energy: 0.0,
            mid_energy: 0.0,
            high_energy: 0.0,
            overall_energy: 0.0,
            spectrum_bands: [0.0; 16],
        }
    }
}

// Independent ramps let a new stream fade in without resetting the fade
// already taking the previous song into the ambient bridge.
#[derive(Default)]
struct Fade {
    cursor: usize,
    frames: usize,
}

impl Fade {
    fn new(frames: usize) -> Self {
        Self { cursor: 0, frames }
    }

    fn incoming(&self) -> f32 {
        if self.cursor >= self.frames {
            return 1.0;
        }
        (FRAC_PI_2 * (self.cursor as f32 / self.frames as f32)).sin()
    }

    fn outgoing(&self) -> f32 {
        if self.cursor >= self.frames {
            return 0.0;
        }
        (FRAC_PI_2 * (self.cursor as f32 / self.frames as f32)).cos()
    }
}

#[derive(Default)]
struct Publication {
    telemetry: AudioTelemetry,
    meta: Option<DeckMetaSnapshot>,
    // A fresh token for every handoff, including replays and untitled Suno audio.
    token: u64,
    origin: Option<SeekOrigin>,
    pending: Option<ReadHead>,
}

type Published = Arc<Mutex<Publication>>;

struct MixerInner {
    published: Published,
    primary: Option<AudioDeck>,
    outgoing: Option<AudioDeck>,
    fade_in: Fade,
    fade_out: Fade,
    outgoing_start_gain: f32,

    want_playing: bool,
    pause_env: f32, // 0.0 (paused) .. 1.0 (playing)

    ambient: AmbientSynthesizer,
    ambient_env: f32,
    ambient_target: f32,

    // Scratch 48 kHz render buffers (pre-allocated to avoid heap allocs on CoreAudio thread!)
    scratch_pri: Vec<f32>,
    scratch_out: Vec<f32>,
    scratch_mix_48k: Vec<f32>,

    // Fractional resampler state when hardware sample rate != 48_000 Hz
    device: DeviceRate,

    // Real-time smoothed visual spectrum & loudness meter
    lp_bass: f32,
    lp_mid: f32,
    telemetry: AudioTelemetry,
}

impl MixerInner {
    // Transport publishes identity and timing together. The render callback
    // can skip a telemetry update while Swift reads it without losing audio.
    fn publish_deck(&self) {
        let meta = self.primary.as_ref().map(|d| DeckMetaSnapshot {
            track_id: d.meta.track_id.clone(),
            station_index: d.meta.station_index,
            seed: d.meta.seed,
            bpm: d.meta.bpm,
            keyscale: d.meta.keyscale.clone(),
            is_liked: d.meta.is_liked,
            is_rediscovery: d.meta.is_rediscovery,
            is_live_stream: d.meta.is_live_stream,
        });
        let mut published = self.published.lock().unwrap();
        published.meta = meta;
        published.telemetry = self.telemetry;
        published.token = published.token.wrapping_add(1).max(1);
        published.origin = self.primary.as_ref().map(|deck| deck.origin.clone());
        published.pending = None;
    }

    fn publish_meter(&self) {
        if let Ok(mut snapshot) = self.published.try_lock() {
            if snapshot.pending.is_none() {
                snapshot.telemetry = self.telemetry;
            }
        }
    }

    fn apply_seek(&mut self, approaching_eof: &AtomicBool, deck_finished: &AtomicBool) {
        let Some(deck) = &mut self.primary else {
            return;
        };
        let audible = self.pause_env > 1e-5;
        // Let the current microfade or pause ramp finish first. Repeated seeks
        // overwrite a single pending slot, preserving continuity at every block.
        if audible && (deck.seek_tail.is_some() || !self.want_playing) {
            return;
        }
        let Ok(mut published) = self.published.try_lock() else {
            return;
        };
        let Some(head) = published.pending.take() else {
            return;
        };
        approaching_eof.store(false, Ordering::SeqCst);
        deck_finished.store(false, Ordering::SeqCst);
        drop(published);
        deck.seek(head, audible);
        self.telemetry.position_sec = deck.position_sec();
        self.telemetry.duration_sec = deck.duration_sec();
    }

    fn fade_out_primary(&mut self, mut frames: usize) {
        let Some(current) = self.primary.take().filter(|deck| !deck.is_finished()) else {
            return;
        };
        // With two decks and a second skip mid-crossfade, keep the louder
        // source at its current level. A quiet opening must never jump to 1.
        let gain = self.fade_in.incoming();
        if self.outgoing.is_some() && self.outgoing_start_gain * self.fade_out.outgoing() > gain {
            return;
        }
        frames = frames.min(current.remaining_frames());
        if let DeckSource::Live(reader) = &current.head.source {
            // Skipping can stop generation. Complete the fade inside the
            // audio we already have, even if no more chunks arrive.
            frames = frames.min(
                reader
                    .buffer
                    .available_frames()
                    .saturating_sub(current.head.cursor_frames),
            );
        }
        if frames == 0 || gain == 0.0 {
            return;
        }
        self.outgoing = Some(current);
        self.outgoing_start_gain = gain;
        self.fade_out = Fade::new(frames);
    }
}

pub struct DualDeckAudioEngine {
    published: Published,
    shared: Arc<Mutex<MixerInner>>,
    volume_bits: Arc<AtomicU32>,
    approaching_eof: Arc<AtomicBool>,
    deck_finished: Arc<AtomicBool>,
    _stream: Option<cpal::Stream>,
}

// `cpal::Stream` on macOS CoreAudio wraps an AudioUnit handle safe to hold inside our controller
// as long as start/drop never happen inside the CoreAudio render callback itself.
unsafe impl Send for DualDeckAudioEngine {}
unsafe impl Sync for DualDeckAudioEngine {}

impl DualDeckAudioEngine {
    pub fn new(initial_volume: f32) -> Self {
        let mut engine = Self::without_device(initial_volume);
        engine._stream = Self::start_coreaudio_stream(
            engine.shared.clone(),
            engine.volume_bits.clone(),
            engine.approaching_eof.clone(),
            engine.deck_finished.clone(),
        );
        engine
    }

    fn without_device(initial_volume: f32) -> Self {
        let vol = initial_volume.clamp(0.0, 1.0);
        let volume_bits = Arc::new(AtomicU32::new(vol.to_bits()));
        let approaching_eof = Arc::new(AtomicBool::new(false));
        let deck_finished = Arc::new(AtomicBool::new(false));

        let telemetry = AudioTelemetry {
            volume: vol,
            ..Default::default()
        };
        let published = Arc::new(Mutex::new(Publication {
            telemetry,
            ..Default::default()
        }));
        let inner = MixerInner {
            published: published.clone(),
            primary: None,
            outgoing: None,
            fade_in: Fade::default(),
            fade_out: Fade::default(),
            outgoing_start_gain: 0.0,
            want_playing: false,
            pause_env: 0.0,
            ambient: AmbientSynthesizer::new(INTERNAL_SAMPLE_RATE),
            ambient_env: 0.0,
            ambient_target: 0.0,
            scratch_pri: vec![0.0; 8192 * 2],
            scratch_out: vec![0.0; 8192 * 2],
            scratch_mix_48k: vec![0.0; HISTORY + 8192 * 2],
            device: DeviceRate::new(INTERNAL_SAMPLE_RATE),
            lp_bass: 0.0,
            lp_mid: 0.0,
            telemetry,
        };
        let shared = Arc::new(Mutex::new(inner));

        Self {
            published,
            shared,
            volume_bits,
            approaching_eof,
            deck_finished,
            _stream: None,
        }
    }

    fn start_coreaudio_stream(
        shared: Arc<Mutex<MixerInner>>,
        volume_bits: Arc<AtomicU32>,
        approaching_eof: Arc<AtomicBool>,
        deck_finished: Arc<AtomicBool>,
    ) -> Option<cpal::Stream> {
        let host = cpal::default_host();
        let device = host.default_output_device()?;
        let default_cfg = device.default_output_config().ok()?;
        let hw_channels = default_cfg.channels() as usize;
        let hw_sr = default_cfg.sample_rate().0;
        shared.lock().unwrap().device = DeviceRate::new(hw_sr);

        let stream_cfg = cpal::StreamConfig {
            channels: default_cfg.channels(),
            sample_rate: cpal::SampleRate(hw_sr),
            buffer_size: cpal::BufferSize::Default,
        };

        let err_fn = |err| {
            eprintln!("[endlesslo-audio] CoreAudio stream error: {err}");
        };

        let stream = device
            .build_output_stream(
                &stream_cfg,
                move |output: &mut [f32], _: &cpal::OutputCallbackInfo| {
                    render_hardware_buffer(
                        output,
                        hw_channels,
                        &shared,
                        &volume_bits,
                        &approaching_eof,
                        &deck_finished,
                    );
                },
                err_fn,
                None,
            )
            .ok()?;
        stream.play().ok()?;
        Some(stream)
    }

    pub fn set_playing(&self, playing: bool) {
        if let Ok(mut g) = self.shared.lock() {
            g.want_playing = playing;
            g.telemetry.is_playing = playing;
            g.published.lock().unwrap().telemetry.is_playing = playing;
        }
    }

    pub fn is_playing(&self) -> bool {
        self.published.lock().unwrap().telemetry.is_playing
    }

    pub fn set_volume(&self, volume: f32) {
        let clamped = volume.clamp(0.0, 1.0);
        self.volume_bits.store(clamped.to_bits(), Ordering::Relaxed);
    }

    pub fn volume(&self) -> f32 {
        f32::from_bits(self.volume_bits.load(Ordering::Relaxed))
    }

    /// Crossfade smoothly from current audio into `new_deck` over `crossfade_sec` seconds,
    /// automatically fading out any active cold-start ambient bridge.
    pub fn transition_to_deck(&self, new_deck: AudioDeck, crossfade_sec: f32) {
        let mut g = self.shared.lock().unwrap();
        let fade_sec = if g.primary.is_some() {
            crossfade_sec.max(0.15)
        } else {
            0.45
        };
        let frames = (fade_sec * INTERNAL_SAMPLE_RATE as f32) as usize;
        g.fade_out_primary(frames);
        g.fade_in = Fade::new(frames);

        // Publish timing and identity together, even before the first render callback.
        g.telemetry.position_sec = new_deck.position_sec();
        g.telemetry.duration_sec = new_deck.duration_sec();
        g.telemetry.ambient_active = false;
        g.telemetry.is_crossfading = g.outgoing.is_some();
        // Attaching a late live window must respect a pause during buffering.
        if !new_deck.meta.is_live_stream {
            g.want_playing = true;
        }
        g.primary = Some(new_deck);
        g.ambient_target = 0.0;
        g.telemetry.is_playing = g.want_playing;
        self.approaching_eof.store(false, Ordering::SeqCst);
        self.deck_finished.store(false, Ordering::SeqCst);
        g.publish_deck();
    }

    /// Immediately fade out any previous station's deck while fading in the target station's
    /// procedural ambient bridge while MLX buffers the opening bars.
    pub fn engage_ambient_bridge(&self, profile: AmbientProfile, crossfade_sec: f32) {
        let mut g = self.shared.lock().unwrap();
        g.fade_out_primary((crossfade_sec.max(0.4) * INTERNAL_SAMPLE_RATE as f32) as usize);
        g.ambient.set_profile(profile);
        g.ambient_target = 1.0;
        g.telemetry.position_sec = 0.0;
        g.telemetry.duration_sec = 0.0;
        g.telemetry.ambient_active = true;
        g.telemetry.is_crossfading = g.outgoing.is_some();
        g.want_playing = true;
        g.telemetry.is_playing = true;
        self.approaching_eof.store(false, Ordering::SeqCst);
        self.deck_finished.store(false, Ordering::SeqCst);
        g.publish_deck();
    }

    pub fn update_current_liked(&self, track_id: &str, is_liked: bool) {
        if let Ok(mut g) = self.shared.lock() {
            if let Some(pri) = g.primary.as_mut() {
                if pri.meta.track_id == track_id {
                    pri.meta.is_liked = is_liked;
                    if let Some(meta) = &mut g.published.lock().unwrap().meta {
                        meta.is_liked = is_liked;
                    }
                }
            }
        }
    }

    pub fn take_approaching_eof(&self) -> bool {
        self.approaching_eof.swap(false, Ordering::SeqCst)
    }

    pub fn take_deck_finished(&self) -> bool {
        self.deck_finished.swap(false, Ordering::SeqCst)
    }

    pub fn seek(&self, token: u64, seconds: f64) -> bool {
        if !seconds.is_finite() || token == 0 {
            return false;
        }
        let origin = {
            let state = self.published.lock().unwrap();
            if state.token != token {
                return false;
            }
            state.origin.clone()
        };
        let Some(head) = origin.and_then(|source| source.prepare(seconds)) else {
            return false;
        };
        let mut state = self.published.lock().unwrap();
        if state.token != token {
            return false;
        }
        state.telemetry.position_sec = head.cursor_frames as f32 / INTERNAL_SAMPLE_RATE as f32;
        state.pending = Some(head);
        true
    }

    pub(crate) fn take_eof_events(&self) -> (bool, bool) {
        // Serialize with seek consumption. Old EOF flags cannot switch tracks
        // while a prepared target waits for the next audio block.
        let state = self.published.lock().unwrap();
        if state.pending.is_some() {
            return (false, false);
        }
        (self.take_approaching_eof(), self.take_deck_finished())
    }

    pub fn snapshot_state(&self) -> (AudioTelemetry, Option<DeckMetaSnapshot>) {
        let state = self.published.lock().unwrap();
        let mut telemetry = state.telemetry;
        if let Some(frames) = state.origin.as_ref().and_then(SeekOrigin::frames) {
            telemetry.seek_token = state.token;
            telemetry.duration_sec = frames as f32 / INTERNAL_SAMPLE_RATE as f32;
        }
        telemetry.volume = self.volume();
        (telemetry, state.meta.clone())
    }
}

#[derive(Debug, Clone)]
pub struct DeckMetaSnapshot {
    pub track_id: String,
    pub station_index: usize,
    pub seed: u64,
    pub bpm: f32,
    pub keyscale: String,
    pub is_liked: bool,
    pub is_rediscovery: bool,
    pub is_live_stream: bool,
}

fn render_hardware_buffer(
    output: &mut [f32],
    hw_channels: usize,
    shared: &Arc<Mutex<MixerInner>>,
    volume_bits: &AtomicU32,
    approaching_eof: &AtomicBool,
    deck_finished: &AtomicBool,
) {
    if hw_channels == 0 || output.is_empty() {
        return;
    }
    let Ok(mut g) = shared.try_lock() else {
        output.fill(0.0);
        return;
    };

    g.apply_seek(approaching_eof, deck_finished);

    // Fast path when fully paused and pause envelope has decayed to zero
    if !g.want_playing && g.pause_env <= 1e-5 {
        output.fill(0.0);
        g.telemetry.bass_energy *= 0.90;
        g.telemetry.mid_energy *= 0.90;
        g.telemetry.high_energy *= 0.90;
        g.telemetry.overall_energy *= 0.90;
        for b in &mut g.telemetry.spectrum_bands {
            *b *= 0.88;
        }
        g.publish_meter();
        return;
    }

    let out_frames = output.len() / hw_channels;
    // Keep fractional source frames between callbacks. Rounding up every
    // callback discarded a fraction of a sample on e.g. 44.1 kHz devices.
    let needed_48k = g.device.source_frames(out_frames);
    let mix_len = HISTORY + needed_48k * 2;
    if g.scratch_mix_48k.len() < mix_len {
        g.scratch_pri.resize(needed_48k * 2, 0.0);
        g.scratch_out.resize(needed_48k * 2, 0.0);
        g.scratch_mix_48k.resize(mix_len, 0.0);
    }

    // 1. Render primary deck & optional outgoing crossfade deck at 48 kHz
    let has_pri = g.primary.is_some();
    let has_out = g.outgoing.is_some();

    if has_pri {
        let mut pri = g.primary.take().unwrap();
        pri.render_48k(&mut g.scratch_pri[..needed_48k * 2], true);
        if let DeckSource::Live(reader) = &pri.head.source {
            g.ambient_target = 1.0 - reader.envelope;
        }
        let rem = pri.remaining_frames();
        let fin = pri.is_finished();
        g.telemetry.position_sec = pri.position_sec();
        g.telemetry.duration_sec = pri.duration_sec();

        if !fin
            && g.outgoing.is_none()
            && !pri.head.play_to_end
            && rem <= NEAR_END_FRAMES
            && !matches!(&pri.head.source, DeckSource::Live(reader) if !reader.complete())
        {
            approaching_eof.store(true, Ordering::Relaxed);
        }
        if fin {
            deck_finished.store(true, Ordering::Relaxed);
        }
        g.primary = Some(pri);
    } else {
        g.scratch_pri[..needed_48k * 2].fill(0.0);
    }

    if has_out {
        let mut out_deck = g.outgoing.take().unwrap();
        out_deck.render_48k(&mut g.scratch_out[..needed_48k * 2], false);
        if !out_deck.is_finished() {
            g.outgoing = Some(out_deck);
        }
    } else {
        g.scratch_out[..needed_48k * 2].fill(0.0);
    }

    // 2. Mix Primary + Outgoing (Equal-Power Cosine Crossfade) + Ambient Bridge + Play/Pause Envelope
    let user_vol = f32::from_bits(volume_bits.load(Ordering::Relaxed)).clamp(0.0, 1.0);
    // Protect only peaks from overlapping sources, after user attenuation.
    let vol_gain = user_vol * user_vol.sqrt();
    let ceiling = 10.0f32.powf(DEFAULT_CEILING_DBTP / 20.0);

    let pause_step = 1.0 / (0.28 * (INTERNAL_SAMPLE_RATE as f32)); // 280ms smooth play/pause ramp
    let amb_attack = 1.0 / (0.55 * (INTERNAL_SAMPLE_RATE as f32));
    let amb_release = 1.0 / (1.35 * (INTERNAL_SAMPLE_RATE as f32));

    let mut sum_sq = 0.0f32;
    let mut sum_bass = 0.0f32;
    let mut sum_mid = 0.0f32;
    let mut sum_high = 0.0f32;

    for i in 0..needed_48k {
        if g.want_playing {
            g.pause_env = (g.pause_env + pause_step).min(1.0);
        } else {
            g.pause_env = (g.pause_env - pause_step).max(0.0);
        }

        if g.ambient_env < g.ambient_target {
            g.ambient_env = (g.ambient_env + amb_attack).min(g.ambient_target);
        } else if g.ambient_env > g.ambient_target {
            g.ambient_env = (g.ambient_env - amb_release).max(g.ambient_target);
        }

        let gain_in = g.fade_in.incoming();
        let gain_out = if has_out {
            g.outgoing_start_gain * g.fade_out.outgoing()
        } else {
            0.0
        };
        if has_pri && g.fade_in.cursor < g.fade_in.frames {
            g.fade_in.cursor += 1;
        }
        if has_out && g.fade_out.cursor < g.fade_out.frames {
            g.fade_out.cursor += 1;
            if g.fade_out.cursor >= g.fade_out.frames {
                g.outgoing = None;
            }
        }

        let (amb_l, amb_r) = if g.ambient_env > 1e-4 {
            let (al, ar) = g.ambient.next_stereo();
            (al * g.ambient_env, ar * g.ambient_env)
        } else {
            (0.0, 0.0)
        };

        let raw_l = g.scratch_pri[i * 2] * gain_in + g.scratch_out[i * 2] * gain_out + amb_l;
        let raw_r =
            g.scratch_pri[i * 2 + 1] * gain_in + g.scratch_out[i * 2 + 1] * gain_out + amb_r;

        let gain = g.pause_env * vol_gain;
        let peak = raw_l.abs().max(raw_r.abs());
        let gain = if peak * gain > ceiling {
            ceiling / peak
        } else {
            gain
        };
        g.scratch_mix_48k[HISTORY + i * 2] = if raw_l.is_finite() { raw_l * gain } else { 0.0 };
        g.scratch_mix_48k[HISTORY + i * 2 + 1] = if raw_r.is_finite() { raw_r * gain } else { 0.0 };

        // Lightweight 3-band crossover & energy metering for 60 fps Metal visual reactive field
        let mono = 0.5 * (raw_l + raw_r) * g.pause_env;
        g.lp_bass += 0.018 * (mono - g.lp_bass); // ~140 Hz low-pass
        g.lp_mid += 0.14 * (mono - g.lp_mid); // ~1.2 kHz low-pass
        let bass_s = g.lp_bass;
        let mid_s = g.lp_mid - g.lp_bass;
        let high_s = mono - g.lp_mid;

        sum_sq += mono * mono;
        sum_bass += bass_s * bass_s;
        sum_mid += mid_s * mid_s;
        sum_high += high_s * high_s;
    }

    let MixerInner {
        device,
        scratch_mix_48k,
        ..
    } = &mut *g;
    device.write(&mut scratch_mix_48k[..mix_len], output, hw_channels);

    // 4. Update smoothed visual telemetry
    let inv_n = 1.0 / (needed_48k.max(1) as f32);
    let rms = (sum_sq * inv_n).sqrt();
    let bass_rms = ((sum_bass * inv_n).sqrt() * 4.2).clamp(0.0, 1.0);
    let mid_rms = ((sum_mid * inv_n).sqrt() * 5.0).clamp(0.0, 1.0);
    let high_rms = ((sum_high * inv_n).sqrt() * 7.5).clamp(0.0, 1.0);
    let overall = (rms * 3.8).clamp(0.0, 1.0);

    let smooth = 0.22f32;
    g.telemetry.bass_energy += smooth * (bass_rms - g.telemetry.bass_energy);
    g.telemetry.mid_energy += smooth * (mid_rms - g.telemetry.mid_energy);
    g.telemetry.high_energy += smooth * (high_rms - g.telemetry.high_energy);
    g.telemetry.overall_energy += smooth * (overall - g.telemetry.overall_energy);
    g.telemetry.is_crossfading = g.outgoing.is_some();
    g.telemetry.ambient_active = g.ambient_env > 0.02 && !has_pri;
    g.telemetry.volume = user_vol;
    if rms > 1e-5 {
        let est_lufs = (-0.691 + 20.0 * rms.log10()).clamp(-48.0, 0.0);
        g.telemetry.output_lufs += 0.08 * (est_lufs - g.telemetry.output_lufs);
    }

    for b in 0..16 {
        let t = (b as f32) / 15.0;
        let target_band = if t < 0.35 {
            let k = t / 0.35;
            g.telemetry.bass_energy * (1.0 - 0.3 * k) + g.telemetry.mid_energy * (0.3 * k)
        } else if t < 0.75 {
            let k = (t - 0.35) / 0.40;
            g.telemetry.mid_energy * (1.0 - 0.4 * k) + g.telemetry.high_energy * (0.4 * k)
        } else {
            let k = (t - 0.75) / 0.25;
            g.telemetry.high_energy * (1.0 - 0.25 * k) + 0.08 * g.telemetry.overall_energy
        };
        g.telemetry.spectrum_bands[b] +=
            0.25 * (target_band.clamp(0.0, 1.0) - g.telemetry.spectrum_bands[b]);
    }
    g.publish_meter();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn constant_deck(value: f32) -> AudioDeck {
        let buffer = LiveStreamBuffer::new(4.0);
        // Keep the loudness rider fixed so samples reflect only the fade.
        buffer.append(
            vec![value; 4 * INTERNAL_SAMPLE_RATE as usize],
            None,
            false,
            0.0,
        );
        AudioDeck::from_live(
            DeckMeta {
                track_id: value.to_string(),
                station_index: 0,
                seed: 0,
                bpm: 70.0,
                keyscale: String::new(),
                is_liked: false,
                is_rediscovery: false,
                is_live_stream: true,
            },
            buffer,
            4.0,
        )
    }

    fn render(engine: &DualDeckAudioEngine, frames: usize) -> Vec<f32> {
        render_at(engine, frames, INTERNAL_SAMPLE_RATE)
    }

    fn render_at(engine: &DualDeckAudioEngine, frames: usize, rate: u32) -> Vec<f32> {
        let mut samples = vec![0.0; frames * 2];
        {
            let mut g = engine.shared.lock().unwrap();
            if g.device.rate != rate {
                g.device = DeviceRate::new(rate);
            }
        }
        render_hardware_buffer(
            &mut samples,
            2,
            &engine.shared,
            &engine.volume_bits,
            &engine.approaching_eof,
            &engine.deck_finished,
        );
        samples
    }

    fn completed_deck() -> AudioDeck {
        let buffer = LiveStreamBuffer::new(12.0);
        buffer.append(vec![0.1; 96_000 * 4], None, false, 0.0);
        buffer.append(vec![-0.1; 96_000 * 4], None, false, 0.0);
        buffer.append(vec![0.2; 96_000 * 4], None, true, 0.0);
        AudioDeck::from_live(constant_deck(0.0).meta, buffer, 12.0)
    }

    fn assert_smooth(samples: &[f32], limit: f32) {
        let peak = samples
            .windows(3)
            .map(|w| (w[0] - w[2]).abs())
            .fold(0.0, f32::max);
        assert!(peak < limit, "stereo sample step {peak}");
    }

    #[test]
    fn seek_blends_across_device_callbacks_and_tracks_the_new_position() {
        for rate in [44_100, 48_000, 88_200, 96_000] {
            let engine = DualDeckAudioEngine::without_device(1.0);
            engine.set_playing(true);
            engine.transition_to_deck(completed_deck(), 1.1);
            let mut samples = render_at(&engine, rate as usize / 2, rate);
            let token = engine.snapshot_state().0.seek_token;
            assert!(engine.seek(token, 4.0));
            for _ in 0..20 {
                samples.extend(render_at(&engine, 137, rate));
            }
            assert_eq!(samples[rate as usize], 0.1);
            assert_eq!(samples.last(), Some(&-0.1));
            assert_smooth(&samples, 0.00025);
            let expected = 4.0 + (20 * 137) as f32 / rate as f32;
            assert!((engine.snapshot_state().0.position_sec - expected).abs() < 0.000022);
        }
    }

    #[test]
    fn seek_during_station_crossfade_keeps_the_outgoing_song_and_track_identity() {
        let engine = DualDeckAudioEngine::without_device(1.0);
        engine.set_playing(true);
        engine.transition_to_deck(constant_deck(0.15), 1.1);
        render(&engine, 24_000);
        engine.transition_to_deck(completed_deck(), 1.0);
        let mut samples = render(&engine, 12_000);
        let token = engine.snapshot_state().0.seek_token;
        assert!(engine.seek(token, 5.0));
        engine.update_current_liked("0", true);
        samples.extend(render(&engine, SEEK_FRAMES + 256));
        assert_smooth(&samples, 0.00025);
        let (tel, meta) = engine.snapshot_state();
        assert_eq!(tel.seek_token, token);
        assert!(tel.is_crossfading);
        assert!(meta.unwrap().is_liked);
        assert!(*samples.last().unwrap() > 0.08);
    }

    #[test]
    fn rapid_seeks_coalesce_without_interrupting_the_active_fade() {
        let engine = DualDeckAudioEngine::without_device(1.0);
        engine.set_playing(true);
        engine.transition_to_deck(completed_deck(), 1.1);
        render(&engine, 24_000);
        let token = engine.snapshot_state().0.seek_token;
        assert!(engine.seek(token, 5.0));
        let mut samples = render(&engine, 128);
        assert!(engine.seek(token, 1.0));
        assert!(engine.seek(token, 9.0));
        samples.extend(render(&engine, SEEK_FRAMES - 128));
        assert_eq!(engine.snapshot_state().0.position_sec, 9.0);
        samples.extend(render(&engine, SEEK_FRAMES + 256));
        assert_smooth(&samples, 0.0004);
        assert_eq!(samples.last(), Some(&0.2));
        assert_eq!(engine.take_eof_events(), (false, false));
    }

    #[test]
    fn seek_waits_for_complete_pcm_preserves_pause_and_invalidates_on_replay() {
        let engine = DualDeckAudioEngine::without_device(1.0);
        let deck = constant_deck(0.1);
        let SeekOrigin::Buffered(buffer) = deck.origin.clone() else {
            unreachable!()
        };
        engine.transition_to_deck(deck, 1.1);
        assert_eq!(engine.snapshot_state().0.seek_token, 0);
        assert!(!engine.seek(0, 1.0));
        assert!(!engine.seek(1, 1.0));
        buffer.append(vec![-0.1; 96_000], None, true, 1.0);
        let (tel, _) = engine.snapshot_state();
        let token = tel.seek_token;
        assert_ne!(token, 0);
        assert_eq!(tel.duration_sec, 3.0);
        assert!(!engine.seek(token, f64::NAN));
        assert!(engine.seek(token, 2.25));
        assert!(render(&engine, 512).iter().all(|&s| s == 0.0));
        assert_eq!(engine.snapshot_state().0.position_sec, 2.25);
        assert!(!engine.is_playing());
        engine.set_playing(true);
        assert_eq!(render(&engine, 24_000).last(), Some(&-0.1));
        engine.set_playing(false);
        assert!(engine.seek(token, -3.0));
        render(&engine, 14_400);
        render(&engine, 128);
        assert_eq!(engine.snapshot_state().0.position_sec, 0.0);
        engine.transition_to_deck(constant_deck(0.1), 1.1);
        assert!(!engine.seek(token, 1.0));
        assert_eq!(engine.snapshot_state().0.seek_token, 0);
    }

    #[test]
    fn automatic_handoff_keeps_the_outro_and_does_not_reshape_mastered_peaks() {
        let engine = DualDeckAudioEngine::without_device(1.);
        engine.set_playing(true);
        let buffer = LiveStreamBuffer::new(6.);
        buffer.append(vec![0.85; 6 * 96_000], None, true, 0.);
        engine.transition_to_deck(AudioDeck::from_live(constant_deck(0.).meta, buffer, 6.), 1.);
        let music = render(&engine, 6 * 48_000 - NEAR_END_FRAMES - 1);
        assert_eq!(music.last(), Some(&0.85));
        assert!(!engine.take_approaching_eof());
        render(&engine, 1);
        assert!(engine.take_approaching_eof());
        render(&engine, 4800);
        engine.transition_to_deck(constant_deck(0.), AUTO_FADE_SECONDS);
        let tail = render(&engine, NEAR_END_FRAMES - 4800);
        assert_eq!(tail[0], 0.85);
        assert!(tail.last().unwrap().abs() < 0.0001);
        assert!(!engine.snapshot_state().0.is_crossfading);
    }

    #[test]
    fn seeking_into_the_last_milliseconds_fades_to_silence_and_clears_stale_eof() {
        for position in [11.985, 12.0, 22.0] {
            let engine = DualDeckAudioEngine::without_device(1.0);
            engine.set_playing(true);
            engine.transition_to_deck(completed_deck(), 1.1);
            render(&engine, 24_000);
            let token = engine.snapshot_state().0.seek_token;
            engine.approaching_eof.store(true, Ordering::SeqCst);
            engine.deck_finished.store(true, Ordering::SeqCst);
            assert!(engine.seek(token, position));
            assert_eq!(engine.take_eof_events(), (false, false));
            let mut samples = render(&engine, 800);
            assert_eq!(engine.take_eof_events(), (false, false));
            samples.extend(render(&engine, 512));
            assert_smooth(&samples, 0.001);
            assert_eq!(samples.last(), Some(&0.0));
            assert_eq!(engine.take_eof_events(), (false, true));
            assert_eq!(engine.snapshot_state().0.position_sec, 12.0);
        }
    }

    #[test]
    fn lossless_seek_primes_the_exact_stereo_frame_without_touching_the_mixer() {
        use quaaudio::{encode_lossless_qaa, SamplePrecision};
        let pcm: Vec<i32> = (0..6 * 48_000)
            .flat_map(|i| [i % 1234, -(i % 1234)])
            .collect();
        let encoded = encode_lossless_qaa(&pcm, 2, 48_000, SamplePrecision::Int16, true).unwrap();
        let mut meta = constant_deck(0.0).meta;
        meta.is_live_stream = false;
        let engine = DualDeckAudioEngine::without_device(1.0);
        engine.transition_to_deck(AudioDeck::from_qaa(meta, encoded.into()).unwrap(), 1.1);
        render(&engine, 24_000);
        let token = engine.snapshot_state().0.seek_token;
        let guard = engine.shared.lock().unwrap();
        assert!(engine.seek(token, 4.125));
        drop(guard);
        let out = render(&engine, SEEK_FRAMES + 1);
        let frame = 198_000 + SEEK_FRAMES;
        for channel in 0..2 {
            let sample = out[SEEK_FRAMES * 2 + channel];
            assert!((sample - pcm[frame * 2 + channel] as f32 / 32768.0).abs() < 0.000002);
        }
        assert_eq!(
            engine.snapshot_state().0.position_sec,
            (frame + 1) as f32 / 48_000.0
        );
        assert!(engine.seek(token, 0.0));
        render(&engine, 48);
        assert_eq!(engine.snapshot_state().0.position_sec, 0.001);
    }

    #[test]
    fn polling_does_not_block_the_render_callback() {
        let engine = DualDeckAudioEngine::without_device(1.0);
        engine.set_playing(true);
        engine.transition_to_deck(constant_deck(0.1), 1.1);
        render(&engine, 24_000);
        let reading = engine.published.lock().unwrap();
        assert!(render(&engine, 512).iter().all(|&s| s > 0.09));
        drop(reading);
        render(&engine, 512);
        assert_eq!(engine.snapshot_state().0.position_sec, 25_024.0 / 48_000.0);
    }

    #[test]
    fn device_rate_conversion_is_independent_of_callback_size() {
        let make_engine = || {
            let engine = DualDeckAudioEngine::without_device(1.0);
            let mut deck = constant_deck(0.0);
            let buffer = LiveStreamBuffer::new(2.0);
            let samples = (0..96_000)
                .flat_map(|i| {
                    let value = 0.15 * (i as f32 * 0.18).sin();
                    [value, -value]
                })
                .collect();
            buffer.append(samples, None, true, 0.0);
            deck.head.source = DeckSource::Live(LiveReader::new(buffer));
            engine.set_playing(true);
            engine.transition_to_deck(deck, 1.1);
            engine
        };
        for rate in [44_100, 48_000, 88_200, 96_000] {
            let reference = render_at(&make_engine(), rate as usize, rate);
            let engine = make_engine();
            for (block, samples) in reference.chunks(2 * 257).enumerate() {
                let got = render_at(&engine, samples.len() / 2, rate);
                assert!(samples == got, "discontinuity at {rate} Hz, block {block}");
            }
            assert_eq!(engine.snapshot_state().0.position_sec, 1.0);
        }
    }

    #[test]
    fn interrupted_live_track_finishes_fading_within_the_buffered_tail() {
        let engine = DualDeckAudioEngine::without_device(1.0);
        engine.set_playing(true);
        engine.transition_to_deck(constant_deck(0.1), 1.1);
        // 100 ms of the initial two seconds are left and generation has stopped.
        render(&engine, 91_200);
        // The low-buffer envelope is 100 ms from the end of its 600 ms fade.
        // Remove the bridge to measure just the outgoing audio.
        engine.shared.lock().unwrap().ambient_env = 0.0;
        engine.transition_to_deck(constant_deck(0.0), 1.1);
        let tail = render(&engine, 6_000);
        assert!((tail[0] - 0.1 / 6.0).abs() < 0.0001);
        assert!((tail[4_800] - tail[0] * std::f32::consts::FRAC_1_SQRT_2).abs() < 0.0001);
        assert!(tail[9_598] < 0.0001);
        assert!(tail[9_600..].iter().all(|&x| x == 0.0));
        assert!(!engine.snapshot_state().0.is_crossfading);
    }

    #[test]
    fn stalled_generation_bridges_without_skipping_samples_or_triggering_eof() {
        let engine = DualDeckAudioEngine::without_device(1.0);
        engine.set_playing(true);
        let deck = constant_deck(0.1);
        let DeckSource::Live(reader) = &deck.head.source else {
            unreachable!()
        };
        let buffer = reader.buffer.clone();
        engine.transition_to_deck(deck, 1.1);
        for _ in 0..200 {
            render(&engine, 480);
        }
        assert_eq!(engine.snapshot_state().0.position_sec, 2.0);
        let bridge = render(&engine, 4_800);
        assert!(bridge.iter().any(|s| s.abs() > 0.0001));
        buffer.append(vec![0.2; 96_000], None, false, 2.5);
        render(&engine, 4_800);
        assert_eq!(engine.snapshot_state().0.position_sec, 2.0);
        assert!(!engine.take_deck_finished());
        assert!(!engine.take_approaching_eof());
        buffer.append(vec![0.3; 5 * 96_000], None, false, 3.0);
        let samples = render(&engine, 2 * 48_000);
        assert_eq!(engine.snapshot_state().0.position_sec, 4.0);
        assert!((samples[0]).abs() < 0.1);
        assert!((samples[150_000] - 0.3).abs() < 0.0001);
        assert_eq!(buffer.refills.load(Ordering::Relaxed), 1);
        buffer.append(vec![], None, true, 3.1);
        render(&engine, 4 * 48_000);
        assert!(engine.take_deck_finished());
        assert_eq!(engine.snapshot_state().0.position_sec, 8.0);
    }

    #[test]
    fn early_stream_handoff_preserves_the_outgoing_fade() {
        let engine = DualDeckAudioEngine::without_device(1.0);
        engine.set_playing(true);
        engine.transition_to_deck(constant_deck(0.1), 1.1);
        render(&engine, 24_000);
        engine.engage_ambient_bridge(crate::stations::STATIONS[0].ambient, 1.0);
        // Isolate the outgoing deck in the rendered samples.
        engine.shared.lock().unwrap().ambient_target = 0.0;
        let before = render(&engine, 32_000);
        engine.transition_to_deck(constant_deck(0.0), 1.25);
        let after = render(&engine, 24_000);
        assert!(before[0] > 0.05);
        assert!((after[0] - before[0] * 0.5).abs() < 0.0001);
        assert!((before.last().unwrap() - after[0]).abs() < 0.0001);
        assert!(after.windows(2).all(|p| p[1] <= p[0]));
        assert!(after[32_000..].iter().all(|&x| x == 0.0));
        assert!(!engine.snapshot_state().0.is_crossfading);
    }
}
