//! Playback commands, automatic transitions and the MLX worker share one
//! scheduler. CoreAudio renders independently of generation and archival.

mod generation;
mod quality;

use self::generation::Scheduler;
use crate::audio::{AudioDeck, DeckMeta, DualDeckAudioEngine};
use crate::library::{LibraryStats, RadioLibrary, TrackRecord, MIN_CACHE_BUDGET_BYTES};
use crate::stations::{station_summaries, StationSummary, STATIONS};
use serde::Serialize;
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

const CROSSFADE_STATION_SWITCH_SEC: f32 = 1.5;
const CROSSFADE_MANUAL_SKIP_SEC: f32 = 1.1;

struct PlaybackState {
    active_station: usize,
    scheduler: Scheduler,
    status_text: String,
    color_pri: [f32; 3],
    color_sec: [f32; 3],
    color_acc: [f32; 3],
    last_color_tick: Instant,
    cached_lib_stats: LibraryStats,
    last_stats_tick: Instant,
}

struct Radio {
    library: RadioLibrary,
    audio: DualDeckAudioEngine,
    // Serializes deck changes, including the check and handoff of a live
    // stream. Never held during inference, mastering or audio encoding.
    state: Mutex<PlaybackState>,
    wake: Condvar,
}

pub struct RadioCoordinator {
    radio: Arc<Radio>,
    worker_threads: Vec<std::thread::JoinHandle<()>>,
}

#[derive(Debug, Clone, Serialize)]
pub struct LikedTrackView {
    pub id: String,
    pub station_id: String,
    pub station_name: String,
    pub created_at: i64,
    pub seed: u64,
    pub bpm: f32,
    pub keyscale: String,
    pub duration_sec: f32,
    pub play_count: u32,
}

pub struct EngineSnapshotData {
    pub station_index: usize,
    pub playback_mode: i32,
    pub seek_token: u64,
    pub is_playing: bool,
    pub is_liked: bool,
    pub is_rediscovery: bool,
    pub is_generating: bool,
    pub is_crossfading: bool,
    pub volume: f32,
    pub position_sec: f32,
    pub duration_sec: f32,
    pub current_bpm: f32,
    pub output_lufs: f32,
    pub bass_energy: f32,
    pub mid_energy: f32,
    pub high_energy: f32,
    pub overall_energy: f32,
    pub spectrum_bands: [f32; 16],
    pub color_primary: [f32; 3],
    pub color_secondary: [f32; 3],
    pub color_accent: [f32; 3],
    pub cache_used_bytes: u64,
    pub cache_raw_equivalent_bytes: u64,
    pub cache_budget_bytes: u64,
    pub min_cache_budget_bytes: u64,
    pub track_seed: u64,
    pub cached_tracks_count: u32,
    pub liked_tracks_count: u32,
    pub station_ready_tracks: u32,
    pub station_id: String,
    pub station_name: String,
    pub station_subtitle: String,
    pub track_id: String,
    pub track_keyscale: String,
    pub status_text: String,
}

impl RadioCoordinator {
    pub fn new(data_dir: Option<&Path>, models_dir: Option<&Path>) -> Result<Self, String> {
        let resolved_data_dir = data_dir.map(Path::to_path_buf).unwrap_or_else(|| {
            dirs::data_dir()
                .unwrap_or_else(|| PathBuf::from("/tmp"))
                .join("EndlessLo")
        });
        let library = RadioLibrary::open(&resolved_data_dir)
            .map_err(|e| format!("Failed to open EndlessLo library: {e}"))?;
        let initial_station = library
            .saved_station_index()
            .unwrap_or(0)
            .min(STATIONS.len() - 1);
        let station = &STATIONS[initial_station];
        let state = PlaybackState {
            active_station: initial_station,
            scheduler: Scheduler::default(),
            status_text: format!("{} · 准备就绪", station.name),
            color_pri: station.color_primary,
            color_sec: station.color_secondary,
            color_acc: station.color_accent,
            last_color_tick: Instant::now(),
            cached_lib_stats: library.stats_for_station(station.id),
            last_stats_tick: Instant::now(),
        };
        let radio = Arc::new(Radio {
            audio: DualDeckAudioEngine::new(library.saved_volume().unwrap_or(0.82)),
            library,
            state: Mutex::new(state),
            wake: Condvar::new(),
        });
        // Publish the initial playback request before any speculative work can start.
        radio.advance(&mut radio.state.lock().unwrap(), 0.55, true, true);
        let mut worker_threads = vec![{
            let radio = radio.clone();
            std::thread::Builder::new()
                .name("endlesslo-eof-watcher".into())
                .spawn(move || radio.watch_end_of_track())
                .expect("failed to spawn EOF watcher")
        }];
        if models_dir != Some(Path::new("__disable_mlx__")) {
            worker_threads
                .extend(radio.spawn_generation_workers(models_dir.map(Path::to_path_buf)));
        }
        Ok(Self {
            radio,
            worker_threads,
        })
    }

    pub fn play(&self) {
        let mut state = self.radio.state.lock().unwrap();
        if self.radio.audio.snapshot_state().1.is_none() && !state.scheduler.has_live_request() {
            self.radio.advance(&mut state, 0.45, true, true);
        } else {
            self.radio.audio.set_playing(true);
        }
    }

    pub fn set_suno(&self, enabled: bool) {
        self.radio.set_suno(enabled);
    }

    pub fn suno_enabled(&self) -> bool {
        self.radio.state.lock().unwrap().scheduler.suno_enabled
    }

    pub fn suno_request(&self) -> Option<String> {
        self.radio.suno_request()
    }

    pub fn finish_suno(&self, id: &str, pcm: Option<Vec<f32>>) -> bool {
        self.radio.finish_suno(id, pcm)
    }

    pub fn models_installed(&self) {
        self.radio.wake.notify_all();
    }

    pub fn pause(&self) {
        let _guard = self.radio.state.lock().unwrap();
        self.radio.audio.set_playing(false);
    }

    pub fn toggle_play_pause(&self) {
        if self.radio.audio.is_playing() {
            self.pause();
        } else {
            self.play();
        }
    }

    pub fn switch_station(&self, station_index: usize) {
        if station_index >= STATIONS.len() {
            return;
        }
        let mut state = self.radio.state.lock().unwrap();
        if state.active_station == station_index && self.radio.audio.is_playing() {
            return;
        }
        state.active_station = station_index;
        self.radio
            .advance(&mut state, CROSSFADE_STATION_SWITCH_SEC, true, true);
        self.radio.library.save_station_index(station_index);
    }

    pub fn seek(&self, token: u64, seconds: f64) -> bool {
        let _guard = self.radio.state.lock().unwrap();
        self.radio.audio.seek(token, seconds)
    }

    pub fn next_track(&self) {
        let mut state = self.radio.state.lock().unwrap();
        let (tel, meta) = self.radio.audio.snapshot_state();
        self.radio
            .advance(&mut state, CROSSFADE_MANUAL_SKIP_SEC, false, true);
        if let Some(meta) = meta {
            if !meta.track_id.is_empty()
                && !meta.is_liked
                && tel.duration_sec > 5.0
                && tel.position_sec < tel.duration_sec * 0.35
            {
                self.radio.library.mark_skipped_early(&meta.track_id);
            }
        }
    }

    pub fn toggle_like_current(&self) -> bool {
        let mut state = self.radio.state.lock().unwrap();
        let Some(meta) = self.radio.audio.snapshot_state().1 else {
            return false;
        };
        self.radio.toggle_like(&mut state, &meta.track_id)
    }

    pub fn toggle_like_by_id(&self, track_id: &str) -> bool {
        let mut state = self.radio.state.lock().unwrap();
        self.radio.toggle_like(&mut state, track_id)
    }

    pub fn play_track_by_id(&self, track_id: &str) -> bool {
        let mut state = self.radio.state.lock().unwrap();
        let Some(record) = self.radio.library.get_track_by_id(track_id) else {
            return false;
        };
        let Some(idx) = STATIONS.iter().position(|s| s.id == record.station_id) else {
            return false;
        };
        if !self
            .radio
            .play_cached(&mut state, record, idx, false, CROSSFADE_MANUAL_SKIP_SEC)
        {
            return false;
        }
        state.status_text = format!("{} · 收藏回放", STATIONS[idx].name);
        self.radio.library.save_station_index(idx);
        true
    }

    pub fn set_volume(&self, volume: f32) {
        self.radio.audio.set_volume(volume);
        self.radio.library.save_volume(volume);
    }

    pub fn set_cache_budget_mib(&self, budget_mib: u64) -> u64 {
        let protected = self.radio.protected_track_ids();
        let bytes = self
            .radio
            .library
            .set_cache_budget_mib(budget_mib, &protected);
        self.radio
            .refresh_cached_stats(&mut self.radio.state.lock().unwrap());
        self.radio.wake.notify_all();
        bytes
    }

    pub fn prune_ephemeral_cache(&self) {
        let protected = self.radio.protected_track_ids();
        let _ = self.radio.library.clear_ephemeral_tracks(&protected);
        self.radio
            .refresh_cached_stats(&mut self.radio.state.lock().unwrap());
        self.radio.wake.notify_all();
    }

    pub fn stations_summary(&self) -> Vec<StationSummary> {
        station_summaries()
    }

    pub fn liked_tracks_view(&self) -> Vec<LikedTrackView> {
        self.radio
            .library
            .list_liked_tracks()
            .into_iter()
            .map(|r| {
                let st_name = STATIONS
                    .iter()
                    .find(|s| s.id == r.station_id)
                    .map(|s| s.name)
                    .unwrap_or("深夜自习")
                    .to_string();
                LikedTrackView {
                    id: r.id,
                    station_id: r.station_id,
                    station_name: st_name,
                    created_at: r.created_at,
                    seed: r.seed,
                    bpm: r.bpm,
                    keyscale: r.keyscale,
                    duration_sec: r.duration_sec,
                    play_count: r.play_count,
                }
            })
            .collect()
    }

    pub fn snapshot(&self) -> EngineSnapshotData {
        let mut st = self.radio.state.lock().unwrap();
        let idx = st.active_station;
        let station = &STATIONS[idx];
        let (tel, meta_opt) = self.radio.audio.snapshot_state();

        // Smoothly interpolate shader chromatic triad (`1.6 s` organic color transition across stations!)
        let dt = st.last_color_tick.elapsed().as_secs_f32().clamp(0.0, 0.1);
        st.last_color_tick = Instant::now();
        let alpha = (dt * 3.2).clamp(0.0, 1.0);
        for c in 0..3 {
            st.color_pri[c] += alpha * (station.color_primary[c] - st.color_pri[c]);
            st.color_sec[c] += alpha * (station.color_secondary[c] - st.color_sec[c]);
            st.color_acc[c] += alpha * (station.color_accent[c] - st.color_acc[c]);
        }

        if st.last_stats_tick.elapsed() > Duration::from_millis(800) {
            st.cached_lib_stats = self.radio.library.stats_for_station(station.id);
            st.last_stats_tick = Instant::now();
        }
        let lib_stats = st.cached_lib_stats;

        let playback_mode = if !tel.is_playing {
            0 // PAUSED
        } else if tel.ambient_active {
            2 // AMBIENT_BRIDGE
        } else if meta_opt.as_ref().is_some_and(|m| m.is_live_stream) {
            3 // STREAMING_LIVE
        } else {
            1 // PLAYING_CACHED
        };

        let (track_id, track_seed, track_key, cur_bpm, is_liked, is_rediscovery) = match &meta_opt {
            Some(m) => (
                m.track_id.clone(),
                m.seed,
                m.keyscale.clone(),
                m.bpm,
                m.is_liked,
                m.is_rediscovery,
            ),
            None => (
                String::new(),
                0u64,
                String::new(),
                ((station.bpm_range.0 + station.bpm_range.1) / 2) as f32,
                false,
                false,
            ),
        };

        EngineSnapshotData {
            station_index: idx,
            playback_mode,
            seek_token: tel.seek_token,
            is_playing: tel.is_playing,
            is_liked,
            is_rediscovery,
            is_generating: st.scheduler.is_generating(),
            is_crossfading: tel.is_crossfading,
            volume: tel.volume,
            position_sec: tel.position_sec,
            duration_sec: tel.duration_sec,
            current_bpm: cur_bpm,
            output_lufs: tel.output_lufs,
            bass_energy: tel.bass_energy,
            mid_energy: tel.mid_energy,
            high_energy: tel.high_energy,
            overall_energy: tel.overall_energy,
            spectrum_bands: tel.spectrum_bands,
            color_primary: st.color_pri,
            color_secondary: st.color_sec,
            color_accent: st.color_acc,
            cache_used_bytes: lib_stats.cache_used_bytes,
            cache_raw_equivalent_bytes: lib_stats.cache_raw_equivalent_bytes,
            cache_budget_bytes: lib_stats.cache_budget_bytes,
            min_cache_budget_bytes: MIN_CACHE_BUDGET_BYTES,
            track_seed,
            cached_tracks_count: lib_stats.total_tracks,
            liked_tracks_count: lib_stats.liked_tracks,
            station_ready_tracks: lib_stats.station_unplayed_tracks,
            station_id: station.id.to_string(),
            station_name: station.name.to_string(),
            station_subtitle: station.subtitle.to_string(),
            track_id,
            track_keyscale: track_key,
            status_text: st.status_text.clone(),
        }
    }
}

impl Radio {
    fn protected_track_ids(&self) -> HashSet<String> {
        self.audio
            .snapshot_state()
            .1
            .into_iter()
            .map(|m| m.track_id)
            .collect()
    }

    fn refresh_cached_stats(&self, state: &mut PlaybackState) {
        state.cached_lib_stats = self
            .library
            .stats_for_station(STATIONS[state.active_station].id);
        state.last_stats_tick = Instant::now();
    }

    fn toggle_like(&self, state: &mut PlaybackState, id: &str) -> bool {
        if id.is_empty() {
            return false;
        }
        let liked = if let Some(value) = state.scheduler.pending_likes.get_mut(id) {
            *value = !*value;
            *value
        } else {
            let liked = self.library.toggle_like(id).unwrap_or(false);
            self.refresh_cached_stats(state);
            self.wake.notify_all();
            liked
        };
        self.audio.update_current_liked(id, liked);
        liked
    }

    fn play_cached(
        &self,
        state: &mut PlaybackState,
        record: TrackRecord,
        station_index: usize,
        rediscovery: bool,
        fade: f32,
    ) -> bool {
        let Ok(bytes) = self.library.track_bytes(&record) else {
            return false;
        };
        let Ok(deck) = AudioDeck::from_qaa(
            DeckMeta {
                track_id: record.id,
                station_index,
                seed: record.seed,
                bpm: record.bpm,
                keyscale: record.keyscale,
                is_liked: record.is_liked,
                is_rediscovery: rediscovery,
                is_live_stream: false,
            },
            bytes,
        ) else {
            return false;
        };
        state.active_station = station_index;
        state.scheduler.select_cached(station_index);
        self.library.mark_played(&deck.meta.track_id);
        self.audio.transition_to_deck(deck, fade);
        let station = &STATIONS[station_index];
        state.status_text = if rediscovery {
            format!("{} · 跨日重现", station.name)
        } else {
            format!("{} · 正在播放", station.name)
        };
        self.refresh_cached_stats(state);
        self.wake.notify_all();
        true
    }

    fn advance(&self, state: &mut PlaybackState, fade: f32, allow_replay: bool, allow_live: bool) {
        if state.scheduler.suno_enabled {
            if allow_live {
                self.request_live(state, fade);
            }
            return;
        }
        let idx = state.active_station;
        let station = &STATIONS[idx];
        let current = self.audio.snapshot_state().1;
        if let Some(picked) = self.library.pick_next_track_for_station(
            station.id,
            current.as_ref().map(|m| m.track_id.as_str()),
            allow_replay,
        ) {
            if self.play_cached(
                state,
                picked.record,
                idx,
                picked.is_cross_day_rediscovery,
                fade,
            ) {
                return;
            }
        }
        // Before EOF, keep the last few seconds playing if there is no successor yet.
        if allow_live || state.scheduler.can_promote(idx) {
            self.request_live(state, fade);
        }
    }

    fn watch_end_of_track(&self) {
        loop {
            std::thread::sleep(Duration::from_millis(60));
            let mut state = self.state.lock().unwrap();
            if state.scheduler.shutdown {
                return;
            }
            // Taking the flags and replacing the deck must be one operation:
            // a user skip or station switch invalidates the previous deck's EOF.
            let (near_end, finished) = self.audio.take_eof_events();
            if !(near_end || finished) {
                continue;
            }
            let (tel, meta) = self.audio.snapshot_state();
            if !tel.is_playing || meta.is_none() || (tel.is_crossfading && !finished) {
                continue;
            }
            let fade = if finished {
                0.8
            } else {
                (tel.duration_sec - tel.position_sec).clamp(0.15, crate::audio::AUTO_FADE_SECONDS)
            };
            self.advance(&mut state, fade, true, finished);
        }
    }
}

impl Drop for RadioCoordinator {
    fn drop(&mut self) {
        self.radio.state.lock().unwrap().scheduler.stop();
        self.radio.wake.notify_all();
        for worker in self.worker_threads.drain(..) {
            let _ = worker.join();
        }
    }
}
