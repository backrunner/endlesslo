//! C-ABI surface consumed by the macOS Swift + AppKit + SwiftUI + Metal application.
//! Matches `include/endlesslo_core.h` byte-for-byte (`#[repr(C)]`).

use crate::radio::RadioCoordinator;
use std::ffi::{c_char, CStr, CString};
use std::path::PathBuf;

pub struct EndlessLoEngine {
    pub(crate) coordinator: RadioCoordinator,
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct EndlessLoSnapshot {
    pub station_index: i32,
    pub playback_mode: i32,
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
    pub station_id: [c_char; 32],
    pub station_name: [c_char; 32],
    pub station_subtitle: [c_char; 64],
    pub track_id: [c_char; 64],
    // Reserved for ABI compatibility. Tracks have no names.
    pub track_title: [c_char; 96],
    pub track_keyscale: [c_char; 32],
    pub status_text: [c_char; 160],
}

impl Default for EndlessLoSnapshot {
    fn default() -> Self {
        Self {
            station_index: 0,
            playback_mode: 0,
            is_playing: false,
            is_liked: false,
            is_rediscovery: false,
            is_generating: false,
            is_crossfading: false,
            volume: 0.82,
            position_sec: 0.0,
            duration_sec: 0.0,
            current_bpm: 72.0,
            output_lufs: -16.0,
            bass_energy: 0.0,
            mid_energy: 0.0,
            high_energy: 0.0,
            overall_energy: 0.0,
            spectrum_bands: [0.0; 16],
            color_primary: [0.0; 3],
            color_secondary: [0.0; 3],
            color_accent: [0.0; 3],
            cache_used_bytes: 0,
            cache_raw_equivalent_bytes: 0,
            cache_budget_bytes: 0,
            min_cache_budget_bytes: 0,
            track_seed: 0,
            cached_tracks_count: 0,
            liked_tracks_count: 0,
            station_ready_tracks: 0,
            station_id: [0; 32],
            station_name: [0; 32],
            station_subtitle: [0; 64],
            track_id: [0; 64],
            track_title: [0; 96],
            track_keyscale: [0; 32],
            status_text: [0; 160],
        }
    }
}

/// UTF-8 safe copy into a fixed NUL-terminated C buffer (never splits a multi-byte UTF-8 scalar).
fn copy_utf8_cstr<const N: usize>(src: &str, dst: &mut [c_char; N]) {
    dst.fill(0);
    if N <= 1 || src.is_empty() {
        return;
    }
    let max_bytes = N - 1;
    let mut end = src.len().min(max_bytes);
    while end > 0 && !src.is_char_boundary(end) {
        end -= 1;
    }
    let bytes = &src.as_bytes()[..end];
    for (i, &b) in bytes.iter().enumerate() {
        if b == 0 {
            break;
        }
        dst[i] = b as c_char;
    }
}

unsafe fn opt_cstr_to_path(ptr: *const c_char) -> Option<PathBuf> {
    if ptr.is_null() {
        return None;
    }
    let s = unsafe { CStr::from_ptr(ptr) }.to_string_lossy();
    let trimmed = s.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(PathBuf::from(trimmed))
    }
}

/// # Safety
/// `data_dir` and `models_dir` may be null or valid NUL-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_engine_create(
    data_dir: *const c_char,
    models_dir: *const c_char,
) -> *mut EndlessLoEngine {
    let data_path = unsafe { opt_cstr_to_path(data_dir) };
    let models_path = unsafe { opt_cstr_to_path(models_dir) };

    match RadioCoordinator::new(data_path.as_deref(), models_path.as_deref()) {
        Ok(coordinator) => Box::into_raw(Box::new(EndlessLoEngine { coordinator })),
        Err(err) => {
            eprintln!("[endlesslo-core] Failed to create engine: {err}");
            std::ptr::null_mut()
        }
    }
}

/// # Safety
/// `models_dir` may be null or a valid NUL-terminated UTF-8 path.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_missing_model_destination(
    models_dir: *const c_char,
) -> *mut c_char {
    let path = unsafe { opt_cstr_to_path(models_dir) };
    if path.as_deref() == Some(std::path::Path::new("__disable_mlx__"))
        || acemusic_mlx::resolve_flash_dir(path.as_deref(), 4).is_ok()
    {
        return std::ptr::null_mut();
    }
    let root = path.unwrap_or_else(acemusic_mlx::default_models_root);
    CString::new(root.join("flash").to_string_lossy().as_bytes())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `engine` must be null or a live engine.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_models_installed(engine: *mut EndlessLoEngine) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.models_installed();
    }
}

/// # Safety
/// `engine` must be null or a live engine.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_set_suno(engine: *mut EndlessLoEngine, enabled: bool) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.set_suno(enabled);
    }
}

/// # Safety
/// `engine` must be null or a live engine.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_suno_enabled(engine: *const EndlessLoEngine) -> bool {
    unsafe { engine.as_ref() }.is_some_and(|e| e.coordinator.suno_enabled())
}

/// # Safety
/// `engine` must be null or a live engine. Free with `endlesslo_free_string`.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_suno_request_json(
    engine: *const EndlessLoEngine,
) -> *mut c_char {
    unsafe { engine.as_ref() }
        .and_then(|e| e.coordinator.suno_request())
        .and_then(|json| CString::new(json).ok())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `engine` must be null or a live engine. `id` is a NUL-terminated string and
/// `samples` is null for fallback or points to `sample_count` readable floats.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_finish_suno(
    engine: *mut EndlessLoEngine,
    id: *const c_char,
    samples: *const f32,
    sample_count: usize,
) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return false;
    };
    if id.is_null() {
        return false;
    }
    let id = unsafe { CStr::from_ptr(id) }.to_string_lossy();
    let pcm = if !samples.is_null()
        && (96_000..=600 * 96_000).contains(&sample_count)
        && sample_count.is_multiple_of(2)
    {
        Some(unsafe { std::slice::from_raw_parts(samples, sample_count) }.to_vec())
    } else {
        None
    };
    eng.coordinator.finish_suno(&id, pcm)
}

/// # Safety
/// `engine` must be null or a pointer returned by `endlesslo_engine_create`.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_engine_destroy(engine: *mut EndlessLoEngine) {
    if !engine.is_null() {
        drop(unsafe { Box::from_raw(engine) });
    }
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_play(engine: *mut EndlessLoEngine) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.play();
    }
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_pause(engine: *mut EndlessLoEngine) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.pause();
    }
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_toggle_play_pause(engine: *mut EndlessLoEngine) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.toggle_play_pause();
    }
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_next_track(engine: *mut EndlessLoEngine) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.next_track();
    }
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_switch_station(
    engine: *mut EndlessLoEngine,
    station_index: usize,
) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.switch_station(station_index);
    }
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_toggle_like_current(engine: *mut EndlessLoEngine) -> bool {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return false;
    };
    eng.coordinator.toggle_like_current()
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer; `track_id` must be null or NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_play_track_by_id(
    engine: *mut EndlessLoEngine,
    track_id: *const c_char,
) -> bool {
    let (Some(eng), false) = (unsafe { engine.as_ref() }, track_id.is_null()) else {
        return false;
    };
    let id = unsafe { CStr::from_ptr(track_id) }.to_string_lossy();
    eng.coordinator.play_track_by_id(id.as_ref())
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer; `track_id` must be null or NUL-terminated.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_toggle_like_by_id(
    engine: *mut EndlessLoEngine,
    track_id: *const c_char,
) -> bool {
    let (Some(eng), false) = (unsafe { engine.as_ref() }, track_id.is_null()) else {
        return false;
    };
    let id = unsafe { CStr::from_ptr(track_id) }.to_string_lossy();
    eng.coordinator.toggle_like_by_id(id.as_ref())
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_set_volume(engine: *mut EndlessLoEngine, volume: f32) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.set_volume(volume);
    }
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_set_cache_budget_mib(
    engine: *mut EndlessLoEngine,
    budget_mib: u64,
) -> u64 {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return 0;
    };
    eng.coordinator.set_cache_budget_mib(budget_mib)
}

/// # Safety
/// `engine` must be null or a valid `EndlessLoEngine` pointer.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_prune_ephemeral_cache(engine: *mut EndlessLoEngine) {
    if let Some(eng) = unsafe { engine.as_ref() } {
        eng.coordinator.prune_ephemeral_cache();
    }
}

/// # Safety
/// `engine` and `out_snapshot` must be valid non-null pointers.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_poll_snapshot(
    engine: *const EndlessLoEngine,
    out_snapshot: *mut EndlessLoSnapshot,
) -> bool {
    unsafe { endlesslo_poll_player(engine, out_snapshot, std::ptr::null_mut()) }
}

/// # Safety
/// `engine` must be a live engine and `out_snapshot` must be writable.
/// `seek_token` can be null or point to a writable u64. Zero means unavailable.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_poll_player(
    engine: *const EndlessLoEngine,
    out_snapshot: *mut EndlessLoSnapshot,
    seek_token: *mut u64,
) -> bool {
    let (Some(eng), false) = (unsafe { engine.as_ref() }, out_snapshot.is_null()) else {
        return false;
    };
    let data = eng.coordinator.snapshot();
    let mut snap = EndlessLoSnapshot {
        station_index: data.station_index as i32,
        playback_mode: data.playback_mode,
        is_playing: data.is_playing,
        is_liked: data.is_liked,
        is_rediscovery: data.is_rediscovery,
        is_generating: data.is_generating,
        is_crossfading: data.is_crossfading,
        volume: data.volume,
        position_sec: data.position_sec,
        duration_sec: data.duration_sec,
        current_bpm: data.current_bpm,
        output_lufs: data.output_lufs,
        bass_energy: data.bass_energy,
        mid_energy: data.mid_energy,
        high_energy: data.high_energy,
        overall_energy: data.overall_energy,
        spectrum_bands: data.spectrum_bands,
        color_primary: data.color_primary,
        color_secondary: data.color_secondary,
        color_accent: data.color_accent,
        cache_used_bytes: data.cache_used_bytes,
        cache_raw_equivalent_bytes: data.cache_raw_equivalent_bytes,
        cache_budget_bytes: data.cache_budget_bytes,
        min_cache_budget_bytes: data.min_cache_budget_bytes,
        track_seed: data.track_seed,
        cached_tracks_count: data.cached_tracks_count,
        liked_tracks_count: data.liked_tracks_count,
        station_ready_tracks: data.station_ready_tracks,
        ..Default::default()
    };

    copy_utf8_cstr(&data.station_id, &mut snap.station_id);
    copy_utf8_cstr(&data.station_name, &mut snap.station_name);
    copy_utf8_cstr(&data.station_subtitle, &mut snap.station_subtitle);
    copy_utf8_cstr(&data.track_id, &mut snap.track_id);
    copy_utf8_cstr(&data.track_keyscale, &mut snap.track_keyscale);
    copy_utf8_cstr(&data.status_text, &mut snap.status_text);

    unsafe {
        *out_snapshot = snap;
        if !seek_token.is_null() {
            *seek_token = data.seek_token;
        }
    }
    true
}

/// # Safety
/// `engine` must be null or a live engine. Use the token captured at drag start.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_seek(
    engine: *mut EndlessLoEngine,
    seek_token: u64,
    seconds: f64,
) -> bool {
    unsafe { engine.as_ref() }.is_some_and(|eng| eng.coordinator.seek(seek_token, seconds))
}

/// # Safety
/// Caller frees returned heap string via `endlesslo_free_string`.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_get_stations_json(
    engine: *const EndlessLoEngine,
) -> *mut c_char {
    let summaries = match unsafe { engine.as_ref() } {
        Some(eng) => eng.coordinator.stations_summary(),
        None => crate::stations::station_summaries(),
    };
    let json = serde_json::to_string(&summaries).unwrap_or_else(|_| "[]".into());
    CString::new(json)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// Caller frees returned heap string via `endlesslo_free_string`.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_get_liked_tracks_json(
    engine: *const EndlessLoEngine,
) -> *mut c_char {
    let Some(eng) = (unsafe { engine.as_ref() }) else {
        return CString::new("[]")
            .map(CString::into_raw)
            .unwrap_or(std::ptr::null_mut());
    };
    let liked = eng.coordinator.liked_tracks_view();
    let json = serde_json::to_string(&liked).unwrap_or_else(|_| "[]".into());
    CString::new(json)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `str_ptr` must be null or a pointer returned by `endlesslo_get_*_json`.
#[no_mangle]
pub unsafe extern "C" fn endlesslo_free_string(str_ptr: *mut c_char) {
    if !str_ptr.is_null() {
        drop(unsafe { CString::from_raw(str_ptr) });
    }
}
