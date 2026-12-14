//! EndlessLo Core Engine (`Swift + Rust` macOS Lo-Fi Radio)
//! - 12 four-character Lo-Fi stations covering gentle, atmospheric study/work soundscapes
//! - Strictly instrumental, relaxing work/study prompt composer
//! - `QuaAudio` IntMDCT lossless `.qaa` audio cache (`~3×` higher song density per MiB)
//! - Minimum cache budget enforcement (`>= 256 MiB`), cross-day rediscovery (`跨日随机重现`), and renewal (`推陈出新`)
//! - 48 kHz dual-deck equal-power crossfade CoreAudio mixer + `-16 LUFS` loudness normalization
//! - Direct native `acemusic-mlx` (`C++20 + Metal 4`) GPU inference and full-length streaming

pub mod ambient;
pub mod audio;
pub mod ffi;
pub mod library;
pub mod radio;
pub mod stations;

#[cfg(test)]
mod tests {
    use crate::ambient::AmbientSynthesizer;
    use crate::ffi::{
        endlesslo_engine_create, endlesslo_engine_destroy, endlesslo_free_string,
        endlesslo_get_stations_json, endlesslo_poll_snapshot, endlesslo_set_cache_budget_mib,
        endlesslo_switch_station, EndlessLoSnapshot,
    };
    use crate::library::{RadioLibrary, MIN_CACHE_BUDGET_BYTES, MIN_CACHE_BUDGET_MIB};
    use crate::stations::{compose_random_recipe, AmbientProfile, STATIONS};
    use std::collections::HashSet;
    use std::f32::consts::TAU;
    use std::ffi::{CStr, CString};

    fn unique_temp_dir(label: &str) -> std::path::PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("endlesslo_test_{label}_{nanos}"));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn synth_relaxing_chord_48k(seconds: f32) -> Vec<f32> {
        let frames = (seconds * 48_000.0) as usize;
        let mut pcm = Vec::with_capacity(frames * 2);
        for i in 0..frames {
            let t = (i as f32) / 48_000.0;
            // Warm Fmaj7 chord (F3, A3, C4, E4) with gentle envelope — highly compressible like real Lo-Fi keys
            let env = (1.0 - (-t * 4.0).exp()) * 0.22;
            let l = env
                * ((TAU * 174.61 * t).sin() * 0.45
                    + (TAU * 220.00 * t).sin() * 0.25
                    + (TAU * 261.63 * t).sin() * 0.18
                    + (TAU * 329.63 * t).sin() * 0.12);
            let r = env
                * ((TAU * 174.61 * t).sin() * 0.43
                    + (TAU * 220.50 * t).sin() * 0.26
                    + (TAU * 261.63 * t).cos() * 0.18
                    + (TAU * 329.63 * t).sin() * 0.13);
            pcm.push(l);
            pcm.push(r);
        }
        pcm
    }

    #[test]
    fn all_stations_have_four_char_chinese_names_and_zero_vocal_prompts() {
        assert_eq!(STATIONS.len(), 12);
        let mut seen_ids = HashSet::new();
        let mut seen_names = HashSet::new();

        for st in STATIONS {
            assert_eq!(
                st.name.chars().count(),
                4,
                "Station '{}' must be exactly 4 Chinese characters",
                st.name
            );
            assert!(
                st.name
                    .chars()
                    .all(|c| ('\u{4E00}'..='\u{9FFF}').contains(&c)),
                "Station '{}' must consist purely of Chinese characters",
                st.name
            );
            assert!(seen_ids.insert(st.id));
            assert!(seen_names.insert(st.name));

            for _ in 0..16 {
                let recipe = compose_random_recipe(st);
                assert!(recipe.prompt.contains("purely instrumental"));
                assert!(recipe.prompt.contains("strictly no vocals"));
                assert!(recipe.prompt.contains("Relaxing"));
                assert!(recipe.prompt.contains("resolved final chord"));
                for artifact in ["tape hiss", "low-pass", "vinyl", "tape roll-off", "VHS"] {
                    assert!(!recipe.prompt.contains(artifact), "{}", recipe.prompt);
                }
                assert!(recipe.bpm >= st.bpm_range.0 as f32 && recipe.bpm <= st.bpm_range.1 as f32);
            }
        }
    }

    #[test]
    fn quaaudio_lossless_cache_compression_and_stream_roundtrip() {
        let dir = unique_temp_dir("qaa_roundtrip");
        let lib = RadioLibrary::open(&dir).unwrap();
        let pcm = synth_relaxing_chord_48k(3.0);

        let rec = lib
            .store_lossless_qaa_track(
                "study_test_01",
                "study_desk",
                "Relaxing Classic Study Lo-Fi, strictly no vocals",
                72.0,
                "F major",
                3.0,
                42,
                &pcm,
                48_000,
                false,
                false,
                &HashSet::new(),
            )
            .unwrap();

        assert!(
            rec.qaa_size_bytes < rec.raw_pcm_bytes,
            "Expected QuaAudio lossless .qaa ({} B) < raw 16-bit PCM ({} B)",
            rec.qaa_size_bytes,
            rec.raw_pcm_bytes
        );

        let mut dec = lib.open_stream_decoder(&rec).unwrap();
        let mut decoded = vec![0.0f32; pcm.len()];
        let floats_read = dec.read_interleaved_f32(&mut decoded).unwrap();
        assert_eq!(floats_read, pcm.len());

        // Bit-exact Int16 round-trip tolerance (`<= 1.5 / 32768`)
        let max_err = pcm
            .iter()
            .zip(decoded.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0f32, f32::max);
        assert!(
            max_err < 1e-4,
            "QuaAudio lossless roundtrip max error too large: {max_err}"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn old_clips_are_manual_only_and_never_expose_stored_titles() {
        let dir = unique_temp_dir("untitled");
        let lib = RadioLibrary::open(&dir).unwrap();
        lib.save_volume(0.0);
        lib.store_lossless_qaa_track(
            "old_clip",
            "study_desk",
            "Relaxing Classic Study Lo-Fi",
            72.0,
            "F major",
            3.0,
            42,
            &synth_relaxing_chord_48k(3.0),
            48_000,
            false,
            true,
            &HashSet::new(),
        )
        .unwrap();
        let db = rusqlite::Connection::open(dir.join("library.sqlite3")).unwrap();
        assert_eq!(
            db.execute(
                "UPDATE tracks SET title = 'legacy name' WHERE title = ''",
                []
            )
            .unwrap(),
            1
        );
        assert_eq!(lib.count_unplayed_for_station("study_desk"), 0);
        assert_eq!(
            lib.stats_for_station("study_desk").station_unplayed_tracks,
            0
        );
        assert!(lib
            .pick_next_track_for_station("study_desk", None, true)
            .is_none());
        lib.mark_played_at("old_clip", 1_760_000_000);
        assert!(lib
            .pick_next_track_at("study_desk", None, true, 1_760_200_000)
            .is_none());

        let data = CString::new(dir.to_str().unwrap()).unwrap();
        unsafe {
            let eng = endlesslo_engine_create(data.as_ptr(), c"__disable_mlx__".as_ptr());
            assert!(!eng.is_null());
            let json = crate::ffi::endlesslo_get_liked_tracks_json(eng);
            let items: serde_json::Value =
                serde_json::from_slice(CStr::from_ptr(json).to_bytes()).unwrap();
            endlesslo_free_string(json);
            assert_eq!(items[0]["id"], "old_clip");
            assert!(items[0].get("title").is_none());
            assert!(items[0]["created_at"].is_number());
            assert!(crate::ffi::endlesslo_play_track_by_id(
                eng,
                c"old_clip".as_ptr()
            ));
            let mut snap = EndlessLoSnapshot::default();
            assert!(endlesslo_poll_snapshot(eng, &mut snap));
            assert_eq!(CStr::from_ptr(snap.track_id.as_ptr()), c"old_clip");
            assert_eq!(snap.track_title, [0; 96]);
            assert_eq!(snap.duration_sec, 3.0);
            crate::ffi::endlesslo_pause(eng);
            let mut token = 0;
            assert!(crate::ffi::endlesslo_poll_player(
                eng, &mut snap, &mut token
            ));
            assert_ne!(token, 0);
            assert!(crate::ffi::endlesslo_seek(eng, token, 1.625));
            assert!(endlesslo_poll_snapshot(eng, &mut snap));
            assert_eq!(snap.position_sec, 1.625);
            assert!(crate::ffi::endlesslo_play_track_by_id(
                eng,
                c"old_clip".as_ptr()
            ));
            assert!(!crate::ffi::endlesslo_seek(eng, token, 1.0));
            endlesslo_switch_station(eng, 1);
            assert!(crate::ffi::endlesslo_poll_player(
                eng, &mut snap, &mut token
            ));
            assert_eq!(token, 0);
            assert!(endlesslo_poll_snapshot(eng, &mut snap));
            assert_eq!((snap.position_sec, snap.duration_sec), (0.0, 0.0));
            endlesslo_engine_destroy(eng);
        }
        drop(db);
        drop(lib);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn cache_pressure_pauses_prewarm_and_never_deletes_favorites() {
        let dir = unique_temp_dir("full_cache");
        let library = RadioLibrary::open(&dir).unwrap();
        let db = rusqlite::Connection::open(dir.join("library.sqlite3")).unwrap();
        let pcm = synth_relaxing_chord_48k(1.0);
        let store = |id, liked| {
            library.store_lossless_qaa_track(
                id,
                "study_desk",
                "instrumental",
                72.,
                "F major",
                1.,
                35,
                &pcm,
                48_000,
                true,
                liked,
                &HashSet::new(),
            )
        };
        let favorite = store("favorite", true).unwrap();
        let temporary = store("temporary", false).unwrap();
        assert!(library.can_prewarm(None));
        // Simulate a collection larger than the new limit without a large fixture.
        db.execute(
            "UPDATE tracks SET qaa_size_bytes = ?1 WHERE id = 'favorite'",
            [MIN_CACHE_BUDGET_BYTES as i64 + 1],
        )
        .unwrap();
        library.set_cache_budget_mib(256, &HashSet::new());
        assert!(!temporary.qaa_path.exists());
        assert!(library.toggle_like("temporary").is_err());
        assert!(library.is_track_liked("favorite"));
        assert!(favorite.qaa_path.exists());
        assert!(!library.can_prewarm(None));
        assert!(!library.toggle_like("favorite").unwrap());
        assert!(!library.can_prewarm(Some("favorite")));
        assert!(library.can_prewarm(None));
        assert_eq!(library.clear_ephemeral_tracks(&HashSet::new()).unwrap(), 1);
        assert!(!favorite.qaa_path.exists());

        let outside = dir.join("outside.qaa");
        std::fs::write(&outside, "unrelated file").unwrap();
        assert!(store("../outside", false).is_err());
        store("bad_path", false).unwrap();
        db.execute("UPDATE tracks SET qaa_rel_path = '../outside.qaa'", [])
            .unwrap();
        assert!(library.get_track_by_id("bad_path").is_none());
        assert_eq!(library.clear_ephemeral_tracks(&HashSet::new()).unwrap(), 0);
        assert_eq!(std::fs::read_to_string(outside).unwrap(), "unrelated file");
        drop(db);
        drop(library);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn minimum_cache_budget_cross_day_rediscovery_and_renewal() {
        let dir = unique_temp_dir("lifecycle");
        let lib = RadioLibrary::open(&dir).unwrap();

        // 1. Setting budget below 256 MiB clamps strictly to 256 MiB (`MIN_CACHE_BUDGET_BYTES`)
        let clamped = lib.set_cache_budget_mib(32, &HashSet::new());
        assert_eq!(clamped, MIN_CACHE_BUDGET_BYTES);
        assert_eq!(lib.cache_budget_bytes(), MIN_CACHE_BUDGET_MIB * 1024 * 1024);

        let pcm = synth_relaxing_chord_48k(1.0);
        let day0_ts: i64 = 1_760_000_000;

        // Store a liked song played on Day 0
        lib.store_lossless_qaa_track(
            "liked_day0",
            "rainy_jazz",
            "Relaxing Rainy Jazzhop, strictly no vocals",
            68.0,
            "Ab major",
            150.0,
            101,
            &pcm.repeat(150),
            48_000,
            false,
            true,
            &HashSet::new(),
        )
        .unwrap();
        assert_eq!(lib.count_unplayed_for_station("rainy_jazz"), 1);
        assert_eq!(
            lib.stats_for_station("rainy_jazz").station_unplayed_tracks,
            1
        );
        lib.mark_played_at("liked_day0", day0_ts);

        // Same day (`day0_ts + 1200s`), with `allow_warm_fallback = false`, should NOT repeat same-day played track
        let same_day_pick = lib.pick_next_track_at("rainy_jazz", None, false, day0_ts + 1200);
        assert!(
            same_day_pick.is_none(),
            "Should not cross-day-rediscover a song played on the exact same calendar day"
        );

        // Two calendar days later (`day0_ts + 2 * 86_400`), cross-day rediscovery resurfaces the liked track!
        let cross_day_pick =
            lib.pick_next_track_at("rainy_jazz", None, false, day0_ts + 2 * 86_400);
        let picked = cross_day_pick.expect("Expected liked track to resurface across days");
        assert_eq!(picked.record.id, "liked_day0");
        assert!(picked.is_cross_day_rediscovery);

        // Store an unliked ephemeral track and age it out (`play_count >= 3`) -> renewal evicts it while keeping liked track!
        lib.store_lossless_qaa_track(
            "ephemeral_old",
            "rainy_jazz",
            "Relaxing Rainy Jazzhop, strictly no vocals",
            70.0,
            "F minor",
            1.0,
            202,
            &pcm,
            48_000,
            false,
            false,
            &HashSet::new(),
        )
        .unwrap();
        for k in 0..3 {
            lib.mark_played_at("ephemeral_old", day0_ts + k * 600);
        }
        let evicted = lib.enforce_cache_budget(&HashSet::new()).unwrap();
        assert_eq!(evicted, 1, "Aged-out ephemeral track should renew/evict");
        assert!(
            lib.get_track_by_id("ephemeral_old").is_none(),
            "Ephemeral track must be evicted"
        );
        assert!(
            lib.get_track_by_id("liked_day0").is_some(),
            "Liked track must be preserved across renewal"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn ambient_profiles_produce_clean_finite_non_clipping_audio() {
        let profiles = [
            AmbientProfile::VinylTape,
            AmbientProfile::SoftRain,
            AmbientProfile::AnalogChorusAir,
            AmbientProfile::BreezeStream,
            AmbientProfile::CoastalSurf,
            AmbientProfile::CosmicTape,
            AmbientProfile::HearthCrackle,
            AmbientProfile::LibraryAir,
            AmbientProfile::TapeMist,
            AmbientProfile::CartridgeHum,
            AmbientProfile::GladeWind,
            AmbientProfile::WarmNightRoom,
        ];
        let mut synth = AmbientSynthesizer::new(48_000);
        for profile in profiles {
            synth.set_profile(profile);
            let mut peak = 0.0f32;
            let mut energy = 0.0f32;
            for _ in 0..24_000 {
                let (l, r) = synth.next_stereo();
                assert!(l.is_finite() && r.is_finite());
                peak = peak.max(l.abs()).max(r.abs());
                energy += l * l + r * r;
            }
            assert!(peak > 1e-4 && peak < 0.25, "Unexpected ambient peak {peak}");
            assert!(energy > 1e-3);
        }
    }

    #[test]
    fn c_abi_lifecycle_snapshot_and_station_switch() {
        let dir = unique_temp_dir("c_abi");
        let c_dir = CString::new(dir.to_str().unwrap()).unwrap();
        let c_mock = CString::new("__disable_mlx__").unwrap();

        unsafe {
            let eng = endlesslo_engine_create(c_dir.as_ptr(), c_mock.as_ptr());
            assert!(!eng.is_null());

            let json_ptr = endlesslo_get_stations_json(eng);
            assert!(!json_ptr.is_null());
            let json_str = CStr::from_ptr(json_ptr).to_str().unwrap().to_string();
            endlesslo_free_string(json_ptr);
            assert!(json_str.contains("深夜自习"));
            assert!(json_str.contains("星尘冥想"));
            assert!(json_str.contains("暖炉木屋"));
            assert!(json_str.contains("晚安柔琴"));

            endlesslo_switch_station(eng, 11); // 晚安柔琴
            let enforced = endlesslo_set_cache_budget_mib(eng, 64);
            assert_eq!(enforced, MIN_CACHE_BUDGET_BYTES);

            let mut snap = EndlessLoSnapshot::default();
            assert!(endlesslo_poll_snapshot(eng, &mut snap));
            assert_eq!(snap.station_index, 11);
            let st_name = CStr::from_ptr(snap.station_name.as_ptr()).to_str().unwrap();
            assert_eq!(st_name, "晚安柔琴");
            assert_eq!(snap.cache_budget_bytes, MIN_CACHE_BUDGET_BYTES);

            endlesslo_engine_destroy(eng);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    #[ignore]
    fn live_mlx_streaming_and_quaaudio_archive() {
        use crate::radio::RadioCoordinator;
        use std::time::{Duration, Instant};

        let dir = unique_temp_dir("live_mlx_e2e");
        let lib = RadioLibrary::open(&dir).unwrap();
        lib.save_volume(0.0);
        let coord = RadioCoordinator::new(Some(&dir), None).expect("Failed to start coordinator");
        let t0 = Instant::now();
        let mut live_started = None;
        let mut liked_during_live = false;
        let mut archive: Option<(String, f32)> = None;
        let mut last_position = 0.0;
        let mut warm_ready = false;
        let mut transitioned = false;

        while t0.elapsed() < Duration::from_secs(300) {
            let snap = coord.snapshot();
            if snap.playback_mode == 3 && snap.duration_sec > 0.0 && live_started.is_none() {
                live_started = Some(Instant::now());
                println!(
                    "[live-e2e] Reached STREAMING_LIVE at {:.2}s | station={} | target={:.2}s",
                    t0.elapsed().as_secs_f32(),
                    snap.station_name,
                    snap.duration_sec
                );
                assert!((120.0..=180.0).contains(&snap.duration_sec));
                assert!(coord.toggle_like_current());
                liked_during_live = true;
            }
            if let Some((id, duration)) = &archive {
                if !warm_ready && snap.station_ready_tracks > 0 {
                    println!(
                        "[live-e2e] next track ready at {:.2}s",
                        t0.elapsed().as_secs_f32()
                    );
                    warm_ready = true;
                }
                if &snap.track_id != id {
                    println!("[live-e2e] automatic transition at {last_position:.2}s to {:.2}s cached track", snap.duration_sec);
                    assert!(warm_ready);
                    assert!(last_position >= duration - 1.5);
                    assert_eq!(snap.playback_mode, 1);
                    assert!(snap.duration_sec >= crate::library::MIN_ROTATION_SEC);
                    assert!(snap.position_sec < 1.0);
                    let next = lib.get_track_by_id(&snap.track_id).unwrap();
                    assert!((next.duration_sec - snap.duration_sec).abs() < 0.001);
                    std::thread::sleep(Duration::from_secs(5));
                    let playing = coord.snapshot();
                    assert_eq!(playing.track_id, snap.track_id);
                    assert!(playing.position_sec >= 4.0 && !playing.is_crossfading);
                    assert!(coord.play_track_by_id(id));
                    let replay = coord.snapshot();
                    assert_eq!(&replay.track_id, id);
                    assert!((replay.duration_sec - duration).abs() < 0.001);
                    transitioned = true;
                    break;
                }
                last_position = snap.position_sec;
            } else if let Some(started) = live_started
                .filter(|_| snap.cached_tracks_count >= 1 && snap.liked_tracks_count >= 1)
            {
                let ratio = (snap.cache_raw_equivalent_bytes as f64)
                    / (snap.cache_used_bytes.max(1) as f64);
                println!(
                    "[live-e2e] Archived to QuaAudio .qaa at {:.2}s | qaa={} KiB vs raw={} KiB ({:.2}x lossless density) | LUFS={:.1}",
                    t0.elapsed().as_secs_f32(),
                    snap.cache_used_bytes / 1024,
                    snap.cache_raw_equivalent_bytes / 1024,
                    ratio,
                    snap.output_lufs
                );
                assert!(snap.cache_used_bytes < snap.cache_raw_equivalent_bytes);
                let kept = coord.liked_tracks_view();
                assert_eq!(kept.len(), 1);
                assert_eq!(kept[0].id, snap.track_id);
                let duration = kept[0].duration_sec;
                let track = lib.get_track_by_id(&snap.track_id).unwrap();
                let decoder = lib.open_stream_decoder(&track).unwrap();
                let audio_sec = decoder.header().total_samples as f32 / 48_000.0;
                println!(
                    "[live-e2e] actual={duration:.2}s | decoded={audio_sec:.2}s | position={:.2}s",
                    snap.position_sec
                );
                println!(
                    "[live-e2e] wall time since live start={:.2}s",
                    started.elapsed().as_secs_f32()
                );
                assert!((audio_sec - duration).abs() < 0.001);
                assert!(duration >= crate::library::MIN_ROTATION_SEC);
                assert!(!coord.toggle_like_current());
                assert!(coord.liked_tracks_view().is_empty());
                assert!(coord.toggle_like_current());
                assert_eq!(coord.liked_tracks_view().len(), 1);
                archive = Some((snap.track_id, duration));
            }
            std::thread::sleep(Duration::from_millis(120));
        }

        assert!(live_started.is_some(), "Expected live MLX streaming mode");
        assert!(liked_during_live, "Expected liking live track to succeed");
        assert!(
            archive.is_some(),
            "Expected live track to archive into .qaa"
        );
        assert!(
            transitioned,
            "Expected an automatic crossfade to the next song"
        );
        drop(coord);
        drop(lib);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
