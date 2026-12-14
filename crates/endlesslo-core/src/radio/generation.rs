//! One generation worker. Only the selected track can attach a deck. A pre-warm
//! stream can become that track without restarting its model session.

use super::quality::{Budget, Quality};
use super::{PlaybackState, Radio};
use crate::audio::{AudioDeck, DeckMeta, LiveStreamBuffer};
use crate::library::MIN_ROTATION_SEC;
use crate::stations::{compose_random_recipe, GeneratedTrackRecipe, STATIONS};
use acemusic_mlx::{
    AceError, AceMusicEngine, AudioStreamChunk, EngineConfig, GenerationOutput, GenerationRequest,
    SAMPLE_RATE,
};
use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc};
use std::thread::{self, JoinHandle};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const ACTIVE_STATION_WARM_TARGET: usize = 2;
const INACTIVE_STATION_WARM_TARGET: usize = 1;

struct Plan {
    id: String,
    station: usize,
    recipe: GeneratedTrackRecipe,
    quality: Quality,
}

impl Plan {
    fn new(station: usize, budget: &Budget, live: bool, deadline: Option<f32>) -> Self {
        let recipe = compose_random_recipe(&STATIONS[station]);
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        let id = format!("{}_{:x}_{}", recipe.station_id, now.as_nanos(), recipe.seed);
        Self {
            id,
            station,
            quality: budget.choose(live, recipe.duration_seconds, deadline),
            recipe,
        }
    }

    fn request(&self) -> GenerationRequest {
        GenerationRequest {
            prompt: self.recipe.prompt.clone(),
            instrumental: true,
            duration_seconds: self.recipe.duration_seconds,
            bpm: Some(self.recipe.bpm),
            time_signature: Some((4, 4)),
            keyscale: Some(self.recipe.keyscale.clone()),
            seed: Some(self.recipe.seed),
            steps: self.quality.steps,
            cfg_scale: self.quality.cfg,
            streaming_first_chunk: false,
            fast_plan: true,
            // Run the same mastering pass on the archive thread, off the
            // path between a cancelled job and the next live request.
            master_target_lufs: None,
            ..GenerationRequest::default()
        }
    }
}

// A stop token can still leave a sustained note or a beat at the boundary.
// Protect only active endpoints. Never trim silence or infer a cadence from RMS.
fn finish_ending(pcm: &mut [f32], bpm: f32) -> bool {
    let rate = SAMPLE_RATE as usize;
    let frames = pcm.len() / 2;
    let end = frames.saturating_sub(rate * 15 / 1000); // exclude engine de-click ramp
    if end < rate / 10 {
        return false;
    }
    let power = |n: usize| {
        let slice = &pcm[end.saturating_sub(n) * 2..end * 2];
        slice.iter().map(|v| v * v).sum::<f32>() / slice.len() as f32
    };
    // Ignore quiet room tone and tails already down by at least 24 dB.
    let last = power(rate / 10);
    let reference = power(rate * 6);
    if last < 1e-5 || last < 0.004 * reference {
        return false;
    }
    // A sustained ending needs a longer release than an already fading note.
    let beats = if last > 0.1 * reference { 2.0 } else { 1.0 };
    let n = ((beats * 60.0 / bpm * rate as f32).round() as usize).clamp(2, frames);
    for (i, pair) in pcm[(frames - n) * 2..]
        .as_chunks_mut::<2>()
        .0
        .iter_mut()
        .enumerate()
    {
        let gain = 0.5 + 0.5 * (std::f32::consts::PI * i as f32 / (n - 1) as f32).cos();
        pair[0] *= gain;
        pair[1] *= gain;
    }
    true
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Purpose {
    Live,
    Prewarm,
    Favorite,
}

struct Job {
    plan: Arc<Plan>,
    buffer: Arc<LiveStreamBuffer>,
    cancelled: AtomicBool,
}

impl Job {
    fn cancelled(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }

    fn cancel(&self) {
        // Never reset a cancellation flag. A later request gets its own token.
        self.cancelled.store(true, Ordering::Release);
    }
}

struct Running {
    job: Arc<Job>,
    purpose: Purpose,
    ready: bool,
    attached: bool,
    remote: Remote,
}

#[derive(Default)]
enum Remote {
    #[default]
    Local,
    Waiting,
    Received(Vec<f32>),
}

struct Archive {
    plan: Arc<Plan>,
    output: GenerationOutput,
    played: bool,
    liked: bool,
}

#[derive(Default)]
pub(super) struct Scheduler {
    // A single replaceable slot coalesces rapid skips, including during model load.
    requested: Option<usize>,
    budget: Budget,
    running: Option<Running>,
    deferred: VecDeque<Arc<Plan>>,
    archives: usize,
    pub(super) pending_likes: HashMap<String, bool>,
    pub(super) shutdown: bool,
    pub(super) suno_enabled: bool,
}

impl Scheduler {
    pub(super) fn has_live_request(&self) -> bool {
        self.requested.is_some()
            || self
                .running
                .as_ref()
                .is_some_and(|r| r.purpose == Purpose::Live && !r.job.cancelled())
    }

    pub(super) fn is_generating(&self) -> bool {
        self.requested.is_some() || self.running.is_some() || self.archives != 0
    }

    pub(super) fn stop(&mut self) {
        self.shutdown = true;
        self.requested = None;
        if let Some(r) = &self.running {
            r.job.cancel();
        }
    }

    pub(super) fn select_cached(&mut self, station: usize) {
        self.requested = None;
        if let Some(r) = &mut self.running {
            match r.purpose {
                Purpose::Favorite => {}
                Purpose::Prewarm if r.job.plan.station == station => {}
                Purpose::Live if self.pending_likes.get(&r.job.plan.id) == Some(&true) => {
                    // Cached playback does not need the GPU. Finish this favorite
                    // in place unless a new foreground request preempts it.
                    r.purpose = Purpose::Favorite;
                }
                _ => r.job.cancel(),
            }
        }
    }

    pub(super) fn can_promote(&self, station: usize) -> bool {
        self.running.as_ref().is_some_and(|r| {
            r.purpose == Purpose::Prewarm
                && r.ready
                && !r.job.cancelled()
                && r.job.plan.station == station
        })
    }

    fn select_live(&mut self, station: usize) {
        if let Some(r) = &mut self.running {
            if r.purpose == Purpose::Prewarm && r.job.plan.station == station && !r.job.cancelled()
            {
                // Even if no audio has arrived yet, the current inference is
                // already working on exactly the next track we need.
                r.purpose = Purpose::Live;
                self.requested = None;
                return;
            }
            r.job.cancel();
        }
        self.requested = Some(station);
    }

    fn start(&mut self, plan: Arc<Plan>, purpose: Purpose) -> Arc<Job> {
        debug_assert!(self.running.is_none());
        let job = Arc::new(Job {
            buffer: LiveStreamBuffer::new(plan.recipe.duration_seconds),
            plan,
            cancelled: AtomicBool::new(false),
        });
        self.running = Some(Running {
            job: job.clone(),
            purpose,
            ready: false,
            attached: false,
            remote: if self.suno_enabled && purpose == Purpose::Live {
                Remote::Waiting
            } else {
                Remote::Local
            },
        });
        job
    }
}

impl Radio {
    pub(super) fn set_suno(&self, enabled: bool) {
        let mut state = self.state.lock().unwrap();
        if state.scheduler.suno_enabled == enabled {
            return;
        }
        state.scheduler.suno_enabled = enabled;
        if enabled {
            // The explicit command starts a fresh track, even with warm local audio.
            if let Some(r) = &state.scheduler.running {
                r.job.cancel();
            }
            self.request_live(&mut state, 1.1);
        }
        self.wake.notify_all();
    }

    pub(super) fn suno_request(&self) -> Option<String> {
        let state = self.state.lock().unwrap();
        let s = &state.scheduler;
        let r = s.running.as_ref()?;
        if !s.suno_enabled || r.job.cancelled() || !matches!(r.remote, Remote::Waiting) {
            return None;
        }
        let plan = &r.job.plan;
        let recipe = &plan.recipe;
        Some(serde_json::json!({
            "id": plan.id,
            "description": format!("{} BPM, {}, {}", recipe.bpm, recipe.keyscale, recipe.prompt),
            "duration": recipe.duration_seconds.round() as u32,
        }).to_string())
    }

    pub(super) fn finish_suno(&self, id: &str, pcm: Option<Vec<f32>>) -> bool {
        let mut state = self.state.lock().unwrap();
        let s = &mut state.scheduler;
        let Some(r) = s.running.as_mut() else {
            return false;
        };
        if !s.suno_enabled
            || r.job.cancelled()
            || r.job.plan.id != id
            || !matches!(r.remote, Remote::Waiting)
        {
            return false;
        }
        if let Some(samples) = pcm {
            r.remote = Remote::Received(samples);
        } else {
            // The same job continues locally. Never retry a charge on an ambiguous result.
            s.suno_enabled = false;
        }
        self.wake.notify_all();
        true
    }

    fn wait_for_suno(&self, job: &Job) -> Option<Vec<f32>> {
        let state = self.state.lock().unwrap();
        let (mut state, timeout) = self
            .wake
            .wait_timeout_while(state, Duration::from_secs(420), |state| {
                let s = &state.scheduler;
                s.suno_enabled
                    && !job.cancelled()
                    && matches!(s.running.as_ref().unwrap().remote, Remote::Waiting)
            })
            .unwrap();
        if job.cancelled() {
            return None;
        }
        if timeout.timed_out() {
            state.scheduler.suno_enabled = false;
        }
        match std::mem::take(&mut state.scheduler.running.as_mut()?.remote) {
            Remote::Received(pcm) => Some(pcm),
            _ => None,
        }
    }

    // Playback and download rights are separate on Suno. The stream has no
    // local library ID, favorite or archive, and lives only as long as the deck.
    fn play_suno(&self, job: &Job, pcm: Vec<f32>) {
        let seconds = (pcm.len() / 2) as f32 / SAMPLE_RATE as f32;
        job.buffer.publish(pcm, true, 0.0);
        let mut state = self.state.lock().unwrap();
        state.scheduler.running = None;
        if !job.cancelled() {
            self.start_deck(job, String::new(), seconds, 1.25);
            state.status_text = format!("{} · Suno", STATIONS[job.plan.station].name);
        }
    }

    pub(super) fn request_live(&self, state: &mut PlaybackState, fade: f32) {
        let idx = state.active_station;
        state.scheduler.select_live(idx);
        if state
            .scheduler
            .running
            .as_ref()
            .is_some_and(|r| r.purpose == Purpose::Live && r.ready && !r.job.cancelled())
        {
            self.audio.set_playing(true);
            self.attach_live(state, fade);
        } else {
            self.audio
                .engage_ambient_bridge(STATIONS[idx].ambient, fade);
            state.status_text = format!("{} · 氛围预热 · 实时谱曲中", STATIONS[idx].name);
        }
        self.wake.notify_all();
    }

    fn attach_live(&self, state: &mut PlaybackState, fade: f32) {
        let Some(r) = &mut state.scheduler.running else {
            return;
        };
        if r.attached || r.purpose != Purpose::Live || r.job.cancelled() || !r.ready {
            return;
        }
        let plan = &r.job.plan;
        debug_assert_eq!(plan.station, state.active_station);
        r.attached = true;
        state.scheduler.pending_likes.insert(plan.id.clone(), false);
        self.start_deck(&r.job, plan.id.clone(), plan.recipe.duration_seconds, fade);
        state.status_text = format!("{} · 实时流式播放", STATIONS[plan.station].name);
    }

    fn start_deck(&self, job: &Job, track_id: String, duration: f32, fade: f32) {
        let plan = &job.plan;
        let deck = AudioDeck::from_live(
            DeckMeta {
                track_id,
                station_index: plan.station,
                seed: plan.recipe.seed,
                bpm: plan.recipe.bpm,
                keyscale: plan.recipe.keyscale.clone(),
                is_liked: false,
                is_rediscovery: false,
                is_live_stream: true,
            },
            job.buffer.clone(),
            duration,
        );
        self.audio.transition_to_deck(deck, fade);
    }

    fn receive_chunk(&self, job: &Arc<Job>, chunk: AudioStreamChunk) {
        if job.cancelled() {
            return;
        }
        if !job
            .buffer
            .publish(chunk.pcm_interleaved_f32, chunk.is_final, chunk.elapsed_sec)
        {
            return;
        }
        let mut state = self.state.lock().unwrap();
        let Some(r) = &mut state.scheduler.running else {
            return;
        };
        if !Arc::ptr_eq(job, &r.job) || job.cancelled() || r.ready {
            return;
        }
        r.ready = true;
        self.attach_live(&mut state, 1.25);
    }

    fn generate_local(
        &self,
        engine: &AceMusicEngine,
        job: &Arc<Job>,
    ) -> Result<GenerationOutput, AceError> {
        let plan = &job.plan;
        let tail_room = 8.0 * 60.0 / plan.recipe.bpm;
        let mut output = engine.generate_windowed(
            &plan.request(),
            tail_room,
            &mut |chunk| {
                // The final callback precedes the engine's de-click ramp.
                // Publish the same finished tail to the deck and the archive.
                if !chunk.is_final {
                    self.receive_chunk(job, chunk);
                }
            },
            &|| job.cancelled(),
        )?;
        let published = job.buffer.available_frames() * 2;
        let tail = &mut output.pcm_interleaved_f32[published..];
        let tapered = finish_ending(tail, plan.recipe.bpm);
        if !job.cancelled() {
            self.receive_chunk(
                job,
                AudioStreamChunk {
                    pcm_interleaved_f32: tail.to_vec(),
                    sample_rate: output.sample_rate,
                    chunk_index: output.metrics.windows.saturating_sub(1),
                    is_final: true,
                    elapsed_sec: output.metrics.wall_seconds,
                },
            );
            eprintln!(
                "[endlesslo-mlx] steps={} cfg={} target={:.2}s audio={:.2}s wall={:.2}s dit={:.2}s first={:.2}s taper={tapered} refills={}",
                plan.quality.steps, plan.quality.cfg, plan.recipe.duration_seconds, output.duration_seconds,
                output.metrics.wall_seconds, output.metrics.dit_seconds, output.metrics.time_to_first_audio_sec,
                job.buffer.refills.load(Ordering::Relaxed),
            );
        }
        Ok(output)
    }

    fn next_job(&self) -> Option<Arc<Job>> {
        let mut state = self.state.lock().unwrap();
        loop {
            let idx = state.active_station;
            let s = &mut state.scheduler;
            if s.shutdown {
                return None;
            }
            if let Some(requested) = s.requested.take() {
                let plan = Plan::new(requested, &s.budget, true, None);
                return Some(s.start(Arc::new(plan), Purpose::Live));
            }
            // Do not double-fill the warm pool while a track is being encoded.
            // A live request above can always bypass an outstanding archive.
            if s.archives == 0 {
                if let Some(saved) = s.deferred.pop_front() {
                    return Some(s.start(saved, Purpose::Favorite));
                }
                // Never spend credits on speculative tracks. Avoid loading the
                // local model just to fill the cache during a Suno session.
                let current = self.audio.snapshot_state().1;
                let station_count = if s.suno_enabled
                    || !self
                        .library
                        .can_prewarm(current.as_ref().map(|m| m.track_id.as_str()))
                {
                    0
                } else {
                    STATIONS.len()
                };
                for offset in 0..station_count {
                    let station = (idx + offset) % STATIONS.len();
                    let target = if offset == 0 {
                        ACTIVE_STATION_WARM_TARGET
                    } else {
                        INACTIVE_STATION_WARM_TARGET
                    };
                    let ready = self
                        .library
                        .count_unplayed_for_station(STATIONS[station].id);
                    if ready < target {
                        let deadline = (offset == 0 && ready == 0).then(|| {
                            let (tel, _) = self.audio.snapshot_state();
                            tel.duration_sec - tel.position_sec
                        });
                        let plan = Plan::new(station, &s.budget, false, deadline);
                        return Some(s.start(Arc::new(plan), Purpose::Prewarm));
                    }
                }
            }
            state = self.wake.wait(state).unwrap();
        }
    }

    fn finish_job(
        &self,
        job: &Arc<Job>,
        result: Result<GenerationOutput, AceError>,
    ) -> Option<Archive> {
        let mut state = self.state.lock().unwrap();
        let s = &mut state.scheduler;
        let running = s.running.take().expect("worker owns a running job");
        debug_assert!(Arc::ptr_eq(&running.job, job));
        let plan = &job.plan;
        let liked = s.pending_likes.get(&plan.id) == Some(&true);
        match result {
            Ok(output) if !job.cancelled() || liked => {
                if !job.cancelled() {
                    s.budget.observe(
                        plan.quality,
                        &output,
                        job.buffer.refills.load(Ordering::Relaxed) > 0,
                    );
                }
                let played = running.attached || running.purpose == Purpose::Favorite;
                if !played && output.duration_seconds < MIN_ROTATION_SEC {
                    return None;
                }
                s.archives += 1;
                if running.purpose == Purpose::Live && !job.cancelled() {
                    state.status_text = format!("{} · 正在播放", STATIONS[plan.station].name);
                }
                Some(Archive {
                    plan: plan.clone(),
                    output,
                    played,
                    liked,
                })
            }
            Err(_) if job.cancelled() && liked && !s.shutdown => {
                // Retain only the recipe and ID. Regenerate from the same seed
                // after foreground work, without ever attaching this job again.
                s.deferred.push_back(plan.clone());
                None
            }
            Err(err) if !job.cancelled() && !matches!(err, AceError::Cancelled) => {
                s.budget = Budget::default();
                eprintln!("[endlesslo-mlx] generation error: {err}");
                s.pending_likes.remove(&plan.id);
                if running.attached {
                    job.buffer.push_chunk(&[], true);
                } else if running.purpose == Purpose::Live {
                    // Keep the bridge's request ahead of speculative work even
                    // when inference fails before producing a playable window.
                    s.requested = Some(plan.station);
                }
                // A transport command can wake this backoff immediately.
                drop(
                    self.wake
                        .wait_timeout(state, Duration::from_secs(1))
                        .unwrap(),
                );
                None
            }
            _ => {
                s.pending_likes.remove(&plan.id);
                None
            }
        }
    }

    fn archive(&self, mut archive: Archive) {
        let plan = archive.plan;
        let out = &mut archive.output;
        crate::audio::level::master(&mut out.pcm_interleaved_f32);
        let saved = self.library.store_lossless_qaa_track(
            &plan.id,
            plan.recipe.station_id,
            &plan.recipe.prompt,
            plan.recipe.bpm,
            &plan.recipe.keyscale,
            out.duration_seconds,
            out.seed,
            &out.pcm_interleaved_f32,
            out.sample_rate,
            archive.played,
            archive.liked,
            &self.protected_track_ids(),
        );

        let mut state = self.state.lock().unwrap();
        state.scheduler.archives -= 1;
        let final_like = state.scheduler.pending_likes.remove(&plan.id);
        if let Err(err) = saved {
            eprintln!("[endlesslo] archive error: {err}");
        } else if final_like.is_some_and(|liked| liked != archive.liked) {
            let _ = self.library.toggle_like(&plan.id);
        }
        self.refresh_cached_stats(&mut state);
        self.wake.notify_all();
    }

    pub(super) fn spawn_generation_workers(
        self: &Arc<Self>,
        models_dir: Option<PathBuf>,
    ) -> [JoinHandle<()>; 2] {
        let (tx, rx) = mpsc::channel();
        let radio = self.clone();
        let archive = thread::Builder::new()
            .name("endlesslo-archive".into())
            .spawn(move || {
                while let Ok(track) = rx.recv() {
                    radio.archive(track);
                }
            })
            .expect("failed to spawn archive worker");

        let radio = self.clone();
        let generator = thread::Builder::new()
            .name("endlesslo-mlx-generator".into())
            .spawn(move || {
                let mut engine = None;
                while let Some(job) = radio.next_job() {
                    if let Some(pcm) = radio.wait_for_suno(&job) {
                        radio.play_suno(&job, pcm);
                        continue;
                    }
                    while engine.is_none() && !job.cancelled() {
                        match AceMusicEngine::new(models_dir.as_deref(), EngineConfig::default()) {
                            Ok(loaded) => engine = Some(loaded),
                            Err(err) => {
                                let mut state = radio.state.lock().unwrap();
                                if !job.cancelled() {
                                    state.status_text = format!("MLX 模型待就绪: {err}");
                                    drop(
                                        radio
                                            .wake
                                            .wait_timeout(state, Duration::from_secs(5))
                                            .unwrap(),
                                    );
                                }
                            }
                        }
                    }
                    let result = if job.cancelled() {
                        Err(AceError::Cancelled)
                    } else {
                        radio.generate_local(engine.as_ref().unwrap(), &job)
                    };
                    if let Some(track) = radio.finish_job(&job, result) {
                        if tx.send(track).is_err() {
                            break;
                        }
                    }
                }
            })
            .expect("failed to spawn MLX worker");
        [generator, archive]
    }
}

#[cfg(test)]
#[path = "generation_tests.rs"]
mod tests;
