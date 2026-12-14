#ifndef ENDLESSLO_CORE_H
#define ENDLESSLO_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct EndlessLoEngine EndlessLoEngine;

typedef enum EndlessLoPlaybackMode {
    ENDLESSLO_MODE_PAUSED          = 0,
    ENDLESSLO_MODE_PLAYING_CACHED  = 1,
    ENDLESSLO_MODE_AMBIENT_BRIDGE  = 2,
    ENDLESSLO_MODE_STREAMING_LIVE  = 3,
} EndlessLoPlaybackMode;

typedef struct {
    int32_t station_index;
    int32_t playback_mode;        /* EndlessLoPlaybackMode */
    bool is_playing;
    bool is_liked;
    bool is_rediscovery;          /* true when playing a cross-day rediscovered track */
    bool is_generating;
    bool is_crossfading;
    float volume;                 /* 0.0 .. 1.0 */
    float position_sec;
    float duration_sec;
    float current_bpm;
    float output_lufs;
    /* Real-time smoothed audio reactive levels for Metal background shader (0.0 .. 1.0) */
    float bass_energy;
    float mid_energy;
    float high_energy;
    float overall_energy;
    float spectrum_bands[16];
    /* Interpolated station RGB chromatic triad for Metal shader */
    float color_primary[3];
    float color_secondary[3];
    float color_accent[3];
    /* Cache & library telemetry */
    uint64_t cache_used_bytes;
    uint64_t cache_raw_equivalent_bytes;
    uint64_t cache_budget_bytes;
    uint64_t min_cache_budget_bytes;
    uint64_t track_seed;
    uint32_t cached_tracks_count;
    uint32_t liked_tracks_count;
    uint32_t station_ready_tracks;
    /* Current UTF-8 NUL-terminated strings */
    char station_id[32];
    char station_name[32];        /* 4-char Chinese station name, e.g. "深夜自习" */
    char station_subtitle[64];
    char track_id[64];
    char track_title[96];         /* Reserved for ABI compatibility, always empty. */
    char track_keyscale[32];
    char status_text[160];
} EndlessLoSnapshot;

/* Create and start the EndlessLo radio engine (`data_dir` may be NULL to use
   `~/Library/Application Support/EndlessLo`, `models_dir` may be NULL for auto-discovery). */
EndlessLoEngine *endlesslo_engine_create(const char *data_dir, const char *models_dir);
void endlesslo_engine_destroy(EndlessLoEngine *engine);

/* Null when already installed. Free the returned directory with endlesslo_free_string. */
char *endlesslo_missing_model_destination(const char *models_dir);
void endlesslo_models_installed(EndlessLoEngine *engine);

/* Explicit, session-only Suno preference. Only foreground requests reach the client.
   Free the pending request with endlesslo_free_string. Null samples select local MLX.
   A late or duplicate response returns false. Samples are interleaved stereo at 48 kHz. */
void endlesslo_set_suno(EndlessLoEngine *engine, bool enabled);
bool endlesslo_suno_enabled(const EndlessLoEngine *engine);
char *endlesslo_suno_request_json(const EndlessLoEngine *engine);
bool endlesslo_finish_suno(EndlessLoEngine *engine, const char *id, const float *samples, size_t sample_count);

/* Transport & station controls */
void endlesslo_play(EndlessLoEngine *engine);
void endlesslo_pause(EndlessLoEngine *engine);
void endlesslo_toggle_play_pause(EndlessLoEngine *engine);
void endlesslo_next_track(EndlessLoEngine *engine);
void endlesslo_switch_station(EndlessLoEngine *engine, size_t station_index);
bool endlesslo_toggle_like_current(EndlessLoEngine *engine);
bool endlesslo_play_track_by_id(EndlessLoEngine *engine, const char *track_id);
bool endlesslo_toggle_like_by_id(EndlessLoEngine *engine, const char *track_id);
void endlesslo_set_volume(EndlessLoEngine *engine, float volume);

/* Cache budget controls (enforces minimum 256 MiB limit automatically) */
uint64_t endlesslo_set_cache_budget_mib(EndlessLoEngine *engine, uint64_t budget_mib);
void endlesslo_prune_ephemeral_cache(EndlessLoEngine *engine);

/* Fast 60 Hz lock-light state snapshot for SwiftUI + Metal background shader */
bool endlesslo_poll_snapshot(const EndlessLoEngine *engine, EndlessLoSnapshot *out_snapshot);

/* Capture the token with the position. Zero means there is no complete audio yet.
   Seek rejects stale tokens, including after a replay of the same track. */
bool endlesslo_poll_player(const EndlessLoEngine *engine, EndlessLoSnapshot *out_snapshot, uint64_t *seek_token);
bool endlesslo_seek(EndlessLoEngine *engine, uint64_t seek_token, double seconds);

/* JSON metadata queries (caller frees returned string with `endlesslo_free_string`) */
char *endlesslo_get_stations_json(const EndlessLoEngine *engine);
char *endlesslo_get_liked_tracks_json(const EndlessLoEngine *engine);
void endlesslo_free_string(char *str);

#ifdef __cplusplus
}
#endif

#endif /* ENDLESSLO_CORE_H */
