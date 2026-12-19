use super::*;
use crate::audio::INTERNAL_SAMPLE_RATE;
use crate::library::RadioLibrary;
use crate::radio::RadioCoordinator;
use std::path::Path;
use std::time::Instant;

struct TempLibrary(PathBuf);
impl Drop for TempLibrary {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}
fn setup(live: bool) -> (TempLibrary, RadioCoordinator) {
    let path = std::env::temp_dir().join(format!("endlesslo_skip_{:016x}", rand::random::<u64>()));
    std::fs::create_dir(&path).unwrap();
    let dir = TempLibrary(path);
    RadioLibrary::open(&dir.0).unwrap().save_volume(0.0);
    let models = (!live).then(|| Path::new("__disable_mlx__"));
    let coord = RadioCoordinator::new(Some(&dir.0), models).unwrap();
    (dir, coord)
}

fn wait_until(label: &str, mut condition: impl FnMut() -> bool) {
    let start = Instant::now();
    while !condition() {
        assert!(
            start.elapsed() < Duration::from_secs(180),
            "timeout: {label}"
        );
        thread::sleep(Duration::from_millis(10));
    }
}

#[test]
#[ignore = "Requires the local MLX model and CoreAudio"]
fn live_mlx_skip_priority() {
    let (_dir, coord) = setup(true);
    let radio = &coord.radio;
    let start = Instant::now();
    wait_until("initial live deck", || coord.snapshot().position_sec > 0.05);
    let first = coord.snapshot();
    assert_eq!(first.playback_mode, 3);
    assert_eq!(first.cached_tracks_count, 0);
    println!(
        "[skip] first music after {:.3}s",
        start.elapsed().as_secs_f32()
    );

    let skip = Instant::now();
    coord.next_track();
    wait_until("next live deck", || coord.snapshot().position_sec > 0.0);
    let second = coord.snapshot();
    println!("[skip] live -> live {:.3}s", skip.elapsed().as_secs_f32());
    assert_ne!(first.track_id, second.track_id);
    assert_eq!(second.playback_mode, 3);
    assert_eq!(second.cached_tracks_count, 0);
    assert!(coord.toggle_like_current());
    let opening = radio
        .state
        .lock()
        .unwrap()
        .scheduler
        .running
        .as_ref()
        .unwrap()
        .job
        .buffer
        .opening_second();

    for index in [2, 1, 4] {
        coord.switch_station(index);
        thread::sleep(Duration::from_millis(120));
    }
    let skip = Instant::now();
    coord.next_track();
    wait_until("last request after burst", || {
        coord.snapshot().position_sec > 0.0
    });
    let last = coord.snapshot();
    println!(
        "[skip] burst -> final live {:.3}s",
        skip.elapsed().as_secs_f32()
    );
    assert_eq!(last.station_index, 4);
    assert!(last.track_id.starts_with("ocean_breeze_"));
    assert!(!last.is_liked);
    assert_eq!(last.cached_tracks_count, 0);
    wait_until("new foreground archived before deferred favorite", || {
        assert_eq!(coord.snapshot().track_id, last.track_id);
        assert!(radio.library.get_track_by_id(&first.track_id).is_none());
        radio.library.get_track_by_id(&last.track_id).is_some()
    });
    assert!(radio.library.get_track_by_id(&second.track_id).is_none());
    println!(
        "[skip] current song archived at {:.2}s",
        skip.elapsed().as_secs_f32()
    );
    wait_until("deferred favorite saved", || {
        !coord.liked_tracks_view().is_empty()
    });
    let kept = radio.library.get_track_by_id(&second.track_id).unwrap();
    assert_eq!(kept.seed, second.track_seed);
    assert!(kept.is_liked);
    let mut decoder = radio.library.open_stream_decoder(&kept).unwrap();
    let mut actual = vec![0.0; opening.len()];
    assert_eq!(
        decoder.read_interleaved_f32(&mut actual).unwrap(),
        opening.len()
    );
    let dot = |a: &[f32], b: &[f32]| {
        a.iter()
            .zip(b)
            .map(|(&x, &y)| x as f64 * y as f64)
            .sum::<f64>()
    };
    let similarity =
        dot(&opening, &actual) / (dot(&opening, &opening) * dot(&actual, &actual)).sqrt();
    println!(
        "[skip] deferred song {:.2}s, opening similarity {:.5}",
        kept.duration_sec, similarity
    );
    assert!(
        similarity > 0.99,
        "regenerated favorite differs from heard audio"
    );
    wait_until("same station prewarm ready", || {
        radio.state.lock().unwrap().scheduler.can_promote(4)
    });
    let prewarm = radio
        .state
        .lock()
        .unwrap()
        .scheduler
        .running
        .as_ref()
        .unwrap()
        .job
        .clone();
    let skip = Instant::now();
    coord.next_track();
    let promoted = coord.snapshot();
    assert_eq!(promoted.track_id, prewarm.plan.id);
    assert_eq!(promoted.playback_mode, 3);
    wait_until("promoted stream makes progress", || {
        coord.snapshot().position_sec > 0.0
    });
    println!(
        "[skip] buffered prewarm -> live {:.3}s",
        skip.elapsed().as_secs_f32()
    );
    let replay = Instant::now();
    assert!(coord.play_track_by_id(&second.track_id));
    assert_eq!(coord.snapshot().track_id, second.track_id);
    assert!(prewarm.cancelled());
    wait_until("replay makes progress", || {
        coord.snapshot().position_sec > 0.0
    });
    println!(
        "[skip] live -> cached {:.3}s",
        replay.elapsed().as_secs_f32()
    );
    thread::sleep(Duration::from_secs(2));
    assert_eq!(coord.snapshot().track_id, second.track_id);
}

#[test]
fn start_waits_for_the_next_window_and_keeps_ambient_for_slow_inference() {
    let (_dir, coord) = setup(false);
    let radio = &coord.radio;
    for (elapsed, playable) in [(2.3, true), (4.1, false)] {
        let job = radio.next_job().unwrap();
        let mut first = chunk();
        first.pcm_interleaved_f32.truncate(2 * 61_440);
        first.elapsed_sec = 0.7;
        radio.receive_chunk(&job, first);
        assert!(coord.snapshot().track_id.is_empty());
        let mut second = chunk();
        second.pcm_interleaved_f32.truncate(2 * 184_320);
        second.elapsed_sec = elapsed;
        radio.receive_chunk(&job, second);
        assert_eq!(!coord.snapshot().track_id.is_empty(), playable);
        coord.next_track();
        radio.finish_job(&job, Err(AceError::Cancelled));
    }
}

#[test]
fn all_stations_use_full_length_promotable_streams() {
    for idx in 0..STATIONS.len() {
        for _ in 0..32 {
            let plan = Plan::new(idx, &Budget::default(), true, None);
            let request = plan.request();
            assert!(!request.streaming_first_chunk);
            assert_eq!((request.steps, request.cfg_scale), (16, 1.0));
            assert_eq!(request.duration_seconds, plan.recipe.duration_seconds);
            assert!((120.0..=180.0).contains(&request.duration_seconds));
            assert_eq!(request.time_signature, Some((4, 4)));
            let phrases = request.duration_seconds * plan.recipe.bpm / (8.0 * 4.0 * 60.0);
            assert!((phrases - phrases.round()).abs() < 0.0001);
            assert!(request.instrumental && request.lyrics.is_empty());
        }
    }
}

fn chunk() -> AudioStreamChunk {
    AudioStreamChunk {
        pcm_interleaved_f32: vec![0.001; 2 * 245_760],
        sample_rate: INTERNAL_SAMPLE_RATE,
        chunk_index: 0,
        is_final: false,
        elapsed_sec: 0.9,
    }
}

#[test]
fn latest_request_wins_even_with_a_late_callback_and_an_archive_in_progress() {
    let (_dir, coord) = setup(false);
    let radio = &coord.radio;
    let old = radio.next_job().unwrap();
    radio.receive_chunk(&old, chunk());
    assert_eq!(coord.snapshot().track_id, old.plan.id);
    coord.next_track();
    assert!(old.cancelled());
    coord.switch_station(2);
    coord.next_track();
    coord.switch_station(5);
    radio.receive_chunk(&old, chunk());
    assert!(coord.snapshot().track_id.is_empty());
    radio.finish_job(&old, Err(AceError::Cancelled));
    {
        let mut state = radio.state.lock().unwrap();
        assert!(state.scheduler.pending_likes.is_empty());
        assert_eq!(state.scheduler.requested, Some(5));
        state.scheduler.archives = 1;
    }
    let latest = radio.next_job().unwrap();
    assert_eq!(latest.plan.station, 5);
    coord.pause();
    radio.receive_chunk(&latest, chunk());
    assert!(!coord.snapshot().is_playing);
    coord.play();
    radio.receive_chunk(&old, chunk());
    assert_eq!(coord.snapshot().track_id, latest.plan.id);
    assert!(!latest.cancelled());
    assert!(radio.library.get_track_by_id(&old.plan.id).is_none());
}

#[test]
fn cached_next_wins_over_a_late_opening_and_clears_pending_requests() {
    let (_dir, coord) = setup(false);
    let radio = &coord.radio;
    let old = radio.next_job().unwrap();
    let cached = radio
        .library
        .store_lossless_qaa_track(
            "ready",
            STATIONS[old.plan.station].id,
            "instrumental",
            72.0,
            "F major",
            91.0,
            42,
            &vec![0.0; 91 * INTERNAL_SAMPLE_RATE as usize * 2],
            INTERNAL_SAMPLE_RATE,
            false,
            false,
            &Default::default(),
        )
        .unwrap();
    coord.next_track();
    assert!(old.cancelled());
    radio.receive_chunk(&old, chunk());
    assert_eq!(coord.snapshot().track_id, cached.id);
    assert_eq!(coord.snapshot().playback_mode, 1);
    coord.next_track();
    assert!(radio.state.lock().unwrap().scheduler.has_live_request());
    assert!(coord.play_track_by_id(&cached.id));
    radio.finish_job(&old, Err(AceError::Cancelled));
    assert!(!radio.state.lock().unwrap().scheduler.has_live_request());
    assert_eq!(coord.snapshot().track_id, cached.id);
}

#[test]
fn failed_opening_retries_live_and_stale_errors_cannot_restore_an_old_station() {
    let (_dir, coord) = setup(false);
    let radio = &coord.radio;
    let first = radio.next_job().unwrap();
    radio.finish_job(&first, Err(AceError::Inference("no opening".into())));
    let retry = radio.next_job().unwrap();
    assert_eq!(retry.plan.station, first.plan.station);
    assert!(radio.state.lock().unwrap().scheduler.has_live_request());
    coord.switch_station(3);
    radio.finish_job(&retry, Err(AceError::Inference("late error".into())));
    assert_eq!(radio.next_job().unwrap().plan.station, 3);
}

#[test]
fn ready_and_buffering_prewarm_jobs_are_promoted_without_restarting() {
    for buffered in [false, true] {
        let (_dir, coord) = setup(false);
        let radio = &coord.radio;
        radio.state.lock().unwrap().scheduler.requested = None;
        let warm = radio.next_job().unwrap();
        if buffered {
            radio.receive_chunk(&warm, chunk());
        }
        assert!(coord.snapshot().track_id.is_empty());
        coord.next_track();
        if !buffered {
            assert!(coord.snapshot().track_id.is_empty());
            radio.receive_chunk(&warm, chunk());
        }
        assert!(!warm.cancelled());
        assert_eq!(coord.snapshot().track_id, warm.plan.id);
        assert_eq!(coord.snapshot().playback_mode, 3);
        coord.next_track();
        assert!(warm.cancelled());
        radio.finish_job(&warm, Err(AceError::Cancelled));
        let replacement = radio.next_job().unwrap();
        assert_ne!(replacement.plan.id, warm.plan.id);
    }
}

#[test]
fn liked_skip_defers_only_the_recipe_and_background_work_can_be_preempted_again() {
    let (_dir, coord) = setup(false);
    let radio = &coord.radio;
    let old = radio.next_job().unwrap();
    radio.receive_chunk(&old, chunk());
    assert!(coord.toggle_like_current());
    coord.next_track();
    assert!(old.cancelled());
    radio.finish_job(&old, Err(AceError::Cancelled));
    let next = radio.next_job().unwrap();
    assert_ne!(old.plan.id, next.plan.id);
    radio.receive_chunk(&next, chunk());
    assert!(!coord.snapshot().is_liked);
    assert_eq!(coord.snapshot().track_id, next.plan.id);
    // Simulate the end of foreground work and let the deferred plan run.
    radio.finish_job(&next, Err(AceError::Cancelled));
    let saved = radio.next_job().unwrap();
    assert!(Arc::ptr_eq(&old.plan, &saved.plan));
    assert!(!saved.cancelled());
    radio.receive_chunk(&saved, chunk());
    assert_eq!(coord.snapshot().track_id, next.plan.id);
    coord.switch_station(4);
    assert!(saved.cancelled());
    radio.finish_job(&saved, Err(AceError::Cancelled));
    let selected = radio.next_job().unwrap();
    assert_eq!(selected.plan.station, 4);
    assert_eq!(radio.state.lock().unwrap().scheduler.deferred.len(), 1);
}

#[test]
#[ignore = "Requires the local MLX model and CoreAudio"]
fn live_mlx_playback_buffer() {
    let (_dir, coord) = setup(true);
    for i in 0..3 {
        let start = Instant::now();
        if i > 0 {
            coord.next_track();
        }
        wait_until("attached", || coord.snapshot().position_sec > 0.0);
        let first = start.elapsed();
        let buffer = coord
            .radio
            .state
            .lock()
            .unwrap()
            .scheduler
            .running
            .as_ref()
            .unwrap()
            .job
            .buffer
            .clone();
        let starting_buffer = buffer.available_frames() as f32 / INTERNAL_SAMPLE_RATE as f32;
        assert!(starting_buffer >= 5.12);
        let mut last = 0.0;
        let mut max_stuck = Duration::ZERO;
        let mut change = Instant::now();
        wait_until("opening", || {
            let pos = coord.snapshot().position_sec;
            if pos > last {
                last = pos;
                max_stuck = max_stuck.max(change.elapsed());
                change = Instant::now();
            }
            pos >= 9.
        });
        assert_eq!(buffer.refills.load(Ordering::Relaxed), 0);
        eprintln!(
            "[buffer] start={:.3}s buffered={starting_buffer:.2}s max interval between position advances {:.3}s",
            first.as_secs_f32(),
            max_stuck.as_secs_f32()
        );
    }
}

#[test]
fn suno_foreground_only_rejects_stale_and_duplicate_results() {
    let (_dir, coord) = setup(false);
    let radio = &coord.radio;
    assert!(!coord.suno_enabled());
    let local = radio.next_job().unwrap();
    assert!(coord.suno_request().is_none());
    coord.set_suno(true);
    assert!(local.cancelled());
    radio.finish_job(&local, Err(AceError::Cancelled));
    let first = radio.next_job().unwrap();
    let request: serde_json::Value = serde_json::from_str(&coord.suno_request().unwrap()).unwrap();
    assert_eq!(request["id"], first.plan.id);
    assert!(request["description"]
        .as_str()
        .unwrap()
        .contains("strictly no vocals"));
    assert!((120..=180).contains(&request["duration"].as_u64().unwrap()));
    coord.switch_station(4);
    assert!(radio.wait_for_suno(&first).is_none());
    radio.finish_job(&first, Err(AceError::Cancelled));
    let selected = radio.next_job().unwrap();
    assert!(!coord.finish_suno(&first.plan.id, None));
    assert!(coord.suno_enabled());
    assert!(coord.finish_suno(&selected.plan.id, Some(vec![0.0; 96_000 * 6])));
    assert!(!coord.finish_suno(&selected.plan.id, None));
    let pcm = radio.wait_for_suno(&selected).unwrap();
    assert!(coord.suno_request().is_none());
    assert!(!coord.finish_suno(&selected.plan.id, None));
    coord.pause();
    radio.play_suno(&selected, pcm);
    let snap = coord.snapshot();
    assert_eq!(snap.station_index, 4);
    assert_eq!(snap.duration_sec, 6.0);
    assert!(!snap.is_playing);
    assert!(coord.seek(snap.seek_token, 2.5));
    assert_eq!(coord.snapshot().position_sec, 2.5);
    assert!(!coord.snapshot().is_playing);
    assert!(!coord.toggle_like_current());
    assert!(coord.liked_tracks_view().is_empty());
    assert!(!snap.is_generating);
    coord.set_suno(false);
    let warm = radio.next_job().unwrap();
    assert!(coord.suno_request().is_none());
    assert!(radio.wait_for_suno(&warm).is_none());
}

#[test]
fn suno_failure_continues_same_job_locally_without_retrying_payment() {
    let (_dir, coord) = setup(false);
    let radio = &coord.radio;
    coord.set_suno(true);
    let job = radio.next_job().unwrap();
    assert!(coord.finish_suno(&job.plan.id, None));
    assert!(radio.wait_for_suno(&job).is_none());
    assert!(!coord.suno_enabled());
    assert!(!job.cancelled());
    radio.receive_chunk(&job, chunk());
    assert_eq!(coord.snapshot().track_id, job.plan.id);
    assert!(coord.toggle_like_current());
    coord.next_track();
    radio.finish_job(&job, Err(AceError::Cancelled));
    let next = radio.next_job().unwrap();
    assert!(radio.wait_for_suno(&next).is_none());
    assert!(coord.suno_request().is_none());
}

#[test]
#[ignore = "Requires local MLX weights and CoreAudio. No Suno connection or charges."]
fn suno_fallback_live_mlx() {
    let (_dir, mut coord) = setup(false);
    coord.set_suno(true);
    let models = std::env::var_os("ENDLESSLO_MODELS_DIR").map(PathBuf::from);
    coord
        .worker_threads
        .extend(coord.radio.spawn_generation_workers(models));
    wait_until("suno request", || coord.suno_request().is_some());
    let request: serde_json::Value = serde_json::from_str(&coord.suno_request().unwrap()).unwrap();
    let id = request["id"].as_str().unwrap();
    assert!(coord.finish_suno(id, None));
    wait_until("local deck after credit refusal", || {
        coord.snapshot().position_sec >= 1.0
    });
    let playing = coord.snapshot();
    assert_eq!(playing.track_id, id);
    assert_eq!(playing.playback_mode, 3);
    assert!(!coord.suno_enabled());
    assert!(coord.suno_request().is_none());
}

#[test]
fn active_endings_release_in_time_and_quiet_tails_are_preserved() {
    let second = SAMPLE_RATE as usize * 2;
    for bpm in [60., 80.] {
        for level in [0.04, 0.4] {
            let mut tail = vec![level; second * 6];
            let original = tail.len();
            assert!(finish_ending(&mut tail, bpm));
            let n = (120. / bpm * second as f32) as usize;
            assert_eq!(tail.len(), original);
            assert_eq!(tail[original - n], level);
            assert!((tail[original - n / 2] - level * 0.5).abs() < 0.0001);
            assert_eq!(tail.last(), Some(&0.));
            let copy = tail.clone();
            assert!(!finish_ending(&mut tail, bpm));
            assert_eq!(tail, copy);
        }
    }
    let mut quiet = vec![0.2; second * 6];
    quiet[second * 5..].fill(0.005);
    assert!(!finish_ending(&mut quiet, 72.));
    quiet.fill(0.);
    assert!(!finish_ending(&mut quiet, 72.));
    assert!(!finish_ending(&mut [], 72.));
}

#[test]
#[ignore = "Requires local MLX weights. Optionally writes paired WAVs to ENDLESSLO_AUDIT_DIR."]
fn mlx_ending_comparison() {
    let (_dir, coord) = setup(false);
    let mut plan = Plan::new(0, &Budget::default(), true, None);
    plan.recipe.prompt = "Relaxing delicate fingerpicked acoustic guitar and upright piano, light brushes, intimate chamber reverb, a soft opening, a short variation and a resolved final chord that rings out in a quiet studio, purely instrumental, strictly no vocals, no singing, no voice".into();
    plan.recipe.duration_seconds = 40.;
    plan.recipe.bpm = 72.;
    plan.recipe.keyscale = "F major".into();
    plan.recipe.seed = 142935;
    let job = coord
        .radio
        .state
        .lock()
        .unwrap()
        .scheduler
        .start(Arc::new(plan), Purpose::Prewarm);
    let engine = AceMusicEngine::new(None, EngineConfig::default()).unwrap();
    let request = job.plan.request();
    let mut chunks = vec![];
    let mut baseline = engine
        .generate_windowed(
            &request,
            0.,
            &mut |chunk| {
                chunks.push((chunk.pcm_interleaved_f32.len() / 2, chunk.is_final));
            },
            &|| false,
        )
        .unwrap();
    let mut finished = coord.radio.generate_local(&engine, &job).unwrap();
    eprintln!(
        "baseline {:.2}s windows {:?}, finished {:.2}s",
        baseline.duration_seconds, chunks, finished.duration_seconds
    );
    assert_eq!(
        chunks.iter().map(|(n, _)| n).sum::<usize>(),
        baseline.sample_frames
    );
    assert!(chunks.last().unwrap().1);
    assert_eq!(chunks.iter().filter(|(_, last)| *last).count(), 1);
    assert_eq!(finished.metadata.duration_seconds, request.duration_seconds);
    assert!(baseline.duration_seconds <= 40.0);
    assert!(finished.duration_seconds <= 40.0 + 480.0 / 72.0);
    assert_eq!(job.buffer.available_frames(), finished.sample_frames);
    assert_eq!(finished.pcm_interleaved_f32.last(), Some(&0.0));
    assert_eq!(job.buffer.refills.load(Ordering::Relaxed), 0);
    for (name, out) in [("hard-cap", &mut baseline), ("tail-room", &mut finished)] {
        assert!(out.pcm_interleaved_f32.iter().all(|s| s.is_finite()));
        crate::audio::level::master(&mut out.pcm_interleaved_f32);
        if let Some(dir) = std::env::var_os("ENDLESSLO_AUDIT_DIR") {
            acemusic_mlx::write_wav_24bit_atomic(
                &PathBuf::from(dir).join(format!("{name}.wav")),
                &out.pcm_interleaved_f32,
                SAMPLE_RATE,
            )
            .unwrap();
        }
    }
}
