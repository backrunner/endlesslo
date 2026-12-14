//! Persistent SQLite track library, `QuaAudio` lossless `.qaa` storage, cache budget
//! enforcement (`>= 256 MiB` minimum), cross-day spaced rediscovery (`跨日随机重现`),
//! and long-term library renewal (`推陈出新`).

use quaaudio::{encode_lossless_qaa, QaaStreamDecoder, SamplePrecision};
use rand::Rng;
use rusqlite::{params, Connection};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};
use thiserror::Error;

/// Keep legacy clips (up to 74s) and short early endings out of automatic
/// rotation. A saved clip remains available for explicit playback by ID.
pub const MIN_ROTATION_SEC: f32 = 90.0;

pub const MIN_CACHE_BUDGET_MIB: u64 = 256;
pub const MAX_CACHE_BUDGET_MIB: u64 = 16 * 1024;
pub const DEFAULT_CACHE_BUDGET_MIB: u64 = 1024;

pub const MIN_CACHE_BUDGET_BYTES: u64 = MIN_CACHE_BUDGET_MIB * 1024 * 1024;
pub const MAX_CACHE_BUDGET_BYTES: u64 = MAX_CACHE_BUDGET_MIB * 1024 * 1024;
pub const DEFAULT_CACHE_BUDGET_BYTES: u64 = DEFAULT_CACHE_BUDGET_MIB * 1024 * 1024;

#[derive(Debug, Error)]
pub enum LibraryError {
    #[error("SQLite error: {0}")]
    Sql(#[from] rusqlite::Error),
    #[error("QuaAudio codec error: {0}")]
    Codec(String),
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
}

pub type LibraryResult<T> = Result<T, LibraryError>;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrackRecord {
    pub id: String,
    pub station_id: String,
    pub prompt: String,
    pub bpm: f32,
    pub keyscale: String,
    pub duration_sec: f32,
    pub seed: u64,
    pub qaa_path: PathBuf,
    pub qaa_size_bytes: u64,
    pub raw_pcm_bytes: u64,
    pub is_liked: bool,
    pub play_count: u32,
    pub skip_count: u32,
    pub created_at: i64,
    pub last_played_at: Option<i64>,
    pub last_played_day: Option<i64>,
}

#[derive(Debug, Clone)]
pub struct PickedTrack {
    pub record: TrackRecord,
    pub is_cross_day_rediscovery: bool,
}

#[derive(Debug, Clone, Copy, Default, Serialize)]
pub struct LibraryStats {
    pub cache_used_bytes: u64,
    pub cache_raw_equivalent_bytes: u64,
    pub cache_budget_bytes: u64,
    pub total_tracks: u32,
    pub liked_tracks: u32,
    pub station_unplayed_tracks: u32,
}

pub struct RadioLibrary {
    root_dir: PathBuf,
    tracks_dir: PathBuf,
    conn: Mutex<Connection>,
}

fn unix_now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs() as i64
}

/// Local calendar day index (UTC+8 friendly / local offset approximated or system day bucket).
pub fn day_bucket_for_timestamp(unix_secs: i64) -> i64 {
    // Shift by +8h local offset bucket so midnight turnover aligns naturally with night-study sessions
    (unix_secs + 8 * 3600).div_euclid(86_400)
}

impl RadioLibrary {
    pub fn open(root_dir: &Path) -> LibraryResult<Self> {
        let tracks_dir = root_dir.join("tracks");
        std::fs::create_dir_all(&tracks_dir)?;
        let db_path = root_dir.join("library.sqlite3");
        let conn = Connection::open(db_path)?;

        conn.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA synchronous = NORMAL;
             CREATE TABLE IF NOT EXISTS settings (
                 key   TEXT PRIMARY KEY,
                 value TEXT NOT NULL
             );
             CREATE TABLE IF NOT EXISTS tracks (
                 id               TEXT PRIMARY KEY,
                 station_id       TEXT NOT NULL,
                 title            TEXT NOT NULL,
                 prompt           TEXT NOT NULL,
                 bpm              REAL NOT NULL,
                 keyscale         TEXT NOT NULL,
                 duration_sec     REAL NOT NULL,
                 seed             INTEGER NOT NULL,
                 qaa_rel_path     TEXT NOT NULL,
                 qaa_size_bytes   INTEGER NOT NULL,
                 raw_pcm_bytes    INTEGER NOT NULL,
                 is_liked         INTEGER NOT NULL DEFAULT 0,
                 play_count       INTEGER NOT NULL DEFAULT 0,
                 skip_count       INTEGER NOT NULL DEFAULT 0,
                 created_at       INTEGER NOT NULL,
                 last_played_at   INTEGER,
                 last_played_day  INTEGER
             );
             CREATE INDEX IF NOT EXISTS idx_tracks_station ON tracks(station_id, play_count, is_liked);",
        )?;

        let lib = Self {
            root_dir: root_dir.to_path_buf(),
            tracks_dir,
            conn: Mutex::new(conn),
        };
        lib.reconcile_missing_files()?;
        Ok(lib)
    }

    pub fn root_dir(&self) -> &Path {
        &self.root_dir
    }

    // A library can be copied from another machine. A database row must never
    // be able to direct playback or cleanup outside the tracks directory.
    fn track_path(&self, id: &str, rel: &str) -> Option<PathBuf> {
        (!id.is_empty() && !id.contains('/') && rel == format!("{id}.qaa"))
            .then(|| self.tracks_dir.join(rel))
    }

    fn reconcile_missing_files(&self) -> LibraryResult<()> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare("SELECT id, qaa_rel_path FROM tracks")?;
        let rows: Vec<(String, String)> = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .filter_map(Result::ok)
            .collect();
        drop(stmt);

        for (id, rel) in rows {
            if self
                .track_path(&id, &rel)
                .is_some_and(|p| matches!(p.try_exists(), Ok(false)))
            {
                conn.execute("DELETE FROM tracks WHERE id = ?1", params![id])?;
            }
        }
        Ok(())
    }

    pub fn cache_budget_bytes(&self) -> u64 {
        let conn = self.conn.lock().unwrap();
        let raw: Option<String> = conn
            .query_row(
                "SELECT value FROM settings WHERE key = 'cache_budget_bytes'",
                [],
                |r| r.get(0),
            )
            .ok();
        raw.and_then(|s| s.parse::<u64>().ok())
            .unwrap_or(DEFAULT_CACHE_BUDGET_BYTES)
            .clamp(MIN_CACHE_BUDGET_BYTES, MAX_CACHE_BUDGET_BYTES)
    }

    pub fn set_cache_budget_mib(&self, requested_mib: u64, protected_ids: &HashSet<String>) -> u64 {
        let clamped_mib = requested_mib.clamp(MIN_CACHE_BUDGET_MIB, MAX_CACHE_BUDGET_MIB);
        let bytes = clamped_mib * 1024 * 1024;
        {
            let conn = self.conn.lock().unwrap();
            let _ = conn.execute(
                "INSERT INTO settings(key, value) VALUES('cache_budget_bytes', ?1)
                 ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                params![bytes.to_string()],
            );
        }
        let _ = self.enforce_cache_budget(protected_ids);
        bytes
    }

    pub fn saved_volume(&self) -> Option<f32> {
        let conn = self.conn.lock().unwrap();
        conn.query_row("SELECT value FROM settings WHERE key = 'volume'", [], |r| {
            r.get::<_, String>(0)
        })
        .ok()
        .and_then(|s| s.parse::<f32>().ok())
        .map(|v| v.clamp(0.0, 1.0))
    }

    pub fn save_volume(&self, volume: f32) {
        let conn = self.conn.lock().unwrap();
        let _ = conn.execute(
            "INSERT INTO settings(key, value) VALUES('volume', ?1)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![format!("{:.4}", volume.clamp(0.0, 1.0))],
        );
    }

    pub fn saved_station_index(&self) -> Option<usize> {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT value FROM settings WHERE key = 'station_index'",
            [],
            |r| r.get::<_, String>(0),
        )
        .ok()
        .and_then(|s| s.parse::<usize>().ok())
    }

    pub fn save_station_index(&self, idx: usize) {
        let conn = self.conn.lock().unwrap();
        let _ = conn.execute(
            "INSERT INTO settings(key, value) VALUES('station_index', ?1)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![idx.to_string()],
        );
    }

    /// Encode mastered 48 kHz stereo interleaved `f32` PCM into lossless `QuaAudio` `.qaa`
    /// and insert it into the SQLite library, enforcing the configured cache budget.
    #[allow(clippy::too_many_arguments)]
    pub fn store_lossless_qaa_track(
        &self,
        track_id: &str,
        station_id: &str,
        prompt: &str,
        bpm: f32,
        keyscale: &str,
        duration_sec: f32,
        seed: u64,
        pcm_interleaved_f32: &[f32],
        sample_rate: u32,
        already_played: bool,
        is_liked: bool,
        protected_ids: &HashSet<String>,
    ) -> LibraryResult<TrackRecord> {
        let rel_name = format!("{track_id}.qaa");
        let full_path = self
            .track_path(track_id, &rel_name)
            .ok_or_else(|| std::io::Error::from(std::io::ErrorKind::InvalidInput))?;
        let mut pcm_i32 = Vec::with_capacity(pcm_interleaved_f32.len());
        for &s in pcm_interleaved_f32 {
            let q = (s.clamp(-1.0, 1.0) * 32767.0).round() as i32;
            pcm_i32.push(q.clamp(-32768, 32767));
        }

        let qaa_bytes = encode_lossless_qaa(&pcm_i32, 2, sample_rate, SamplePrecision::Int16, true)
            .map_err(|e| LibraryError::Codec(format!("{e:?}")))?;

        let tmp_path = self.tracks_dir.join(format!("{track_id}.tmp"));
        use std::io::Write;
        let mut file = std::fs::File::create_new(&tmp_path)?;
        if let Err(err) = file
            .write_all(&qaa_bytes)
            .and_then(|_| std::fs::rename(&tmp_path, &full_path))
        {
            let _ = std::fs::remove_file(&tmp_path);
            return Err(err.into());
        }

        let qaa_size = qaa_bytes.len() as u64;
        let raw_pcm_bytes = (pcm_interleaved_f32.len() * 2) as u64; // 16-bit stereo WAV equivalent
        let now = unix_now_secs();
        let today = day_bucket_for_timestamp(now);
        let (play_cnt, last_at, last_day) = if already_played {
            (1u32, Some(now), Some(today))
        } else {
            (0u32, None, None)
        };

        {
            let conn = self.conn.lock().unwrap();
            conn.execute(
                "INSERT OR REPLACE INTO tracks (
                    id, station_id, title, prompt, bpm, keyscale, duration_sec, seed,
                    qaa_rel_path, qaa_size_bytes, raw_pcm_bytes, is_liked,
                    play_count, skip_count, created_at, last_played_at, last_played_day
                ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, 0, ?14, ?15, ?16)",
                params![
                    track_id,
                    station_id,
                    "", // Legacy NOT NULL column. Existing names are never read.
                    prompt,
                    bpm as f64,
                    keyscale,
                    duration_sec as f64,
                    seed as i64,
                    rel_name,
                    qaa_size as i64,
                    raw_pcm_bytes as i64,
                    if is_liked { 1 } else { 0 },
                    play_cnt,
                    now,
                    last_at,
                    last_day,
                ],
            )?;
        }

        let mut keep = protected_ids.clone();
        keep.insert(track_id.to_string());
        self.enforce_cache_budget(&keep)?;

        Ok(TrackRecord {
            id: track_id.to_string(),
            station_id: station_id.to_string(),
            prompt: prompt.to_string(),
            bpm,
            keyscale: keyscale.to_string(),
            duration_sec,
            seed,
            qaa_path: full_path,
            qaa_size_bytes: qaa_size,
            raw_pcm_bytes,
            is_liked,
            play_count: play_cnt,
            skip_count: 0,
            created_at: now,
            last_played_at: last_at,
            last_played_day: last_day,
        })
    }

    pub(crate) fn track_bytes(&self, record: &TrackRecord) -> LibraryResult<Arc<[u8]>> {
        if record.qaa_path.is_symlink() {
            return Err(std::io::Error::from(std::io::ErrorKind::InvalidInput).into());
        }
        Ok(Arc::from(std::fs::read(&record.qaa_path)?))
    }

    pub fn open_stream_decoder(&self, record: &TrackRecord) -> LibraryResult<QaaStreamDecoder> {
        QaaStreamDecoder::new(self.track_bytes(record)?)
            .map_err(|e| LibraryError::Codec(format!("{e:?}")))
    }

    pub fn get_track_by_id(&self, track_id: &str) -> Option<TrackRecord> {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT id, station_id, prompt, bpm, keyscale, duration_sec, seed,
                    qaa_rel_path, qaa_size_bytes, raw_pcm_bytes, is_liked,
                    play_count, skip_count, created_at, last_played_at, last_played_day
             FROM tracks
             WHERE id = ?1",
            params![track_id],
            |r| self.map_row(r),
        )
        .ok()
    }

    pub fn toggle_like(&self, track_id: &str) -> LibraryResult<bool> {
        let conn = self.conn.lock().unwrap();
        Ok(conn.query_row(
            "UPDATE tracks SET is_liked = NOT is_liked WHERE id = ?1 RETURNING is_liked",
            params![track_id],
            |r| r.get(0),
        )?)
    }

    pub fn is_track_liked(&self, track_id: &str) -> bool {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT is_liked FROM tracks WHERE id = ?1",
            params![track_id],
            |r| r.get::<_, i64>(0),
        )
        .map(|v| v != 0)
        .unwrap_or(false)
    }

    pub fn mark_played(&self, track_id: &str) {
        self.mark_played_at(track_id, unix_now_secs());
    }

    pub fn mark_played_at(&self, track_id: &str, now_secs: i64) {
        let day = day_bucket_for_timestamp(now_secs);
        let conn = self.conn.lock().unwrap();
        let _ = conn.execute(
            "UPDATE tracks
             SET play_count = play_count + 1,
                 last_played_at = ?1,
                 last_played_day = ?2
             WHERE id = ?3",
            params![now_secs, day, track_id],
        );
    }

    pub fn mark_skipped_early(&self, track_id: &str) {
        let conn = self.conn.lock().unwrap();
        let _ = conn.execute(
            "UPDATE tracks SET skip_count = skip_count + 1 WHERE id = ?1",
            params![track_id],
        );
    }

    pub fn count_unplayed_for_station(&self, station_id: &str) -> usize {
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT COUNT(*) FROM tracks WHERE station_id = ?1 AND play_count = 0 AND duration_sec >= ?2",
            params![station_id, MIN_ROTATION_SEC],
            |r| r.get::<_, i64>(0),
        )
        .unwrap_or(0) as usize
    }

    /// Avoid continuously generating and evicting unplayed tracks when the
    /// full warm pool no longer fits. Played, unliked tracks are replaceable.
    pub(crate) fn can_prewarm(&self, current: Option<&str>) -> bool {
        // Allow for a full three-minute 16-bit stereo track and its outro.
        const RESERVE: u64 = 190 * 48_000 * 2 * 2;
        let budget = self.cache_budget_bytes();
        let conn = self.conn.lock().unwrap();
        conn.query_row(
            "SELECT COALESCE(SUM(qaa_size_bytes), 0) FROM tracks
             WHERE is_liked != 0 OR play_count = 0 OR id = ?1",
            params![current],
            |r| r.get::<_, i64>(0),
        )
        .is_ok_and(|used| (used as u64).saturating_add(RESERVE) <= budget)
    }

    /// Smart next-track selector balancing:
    /// 1. Cross-day spaced rediscovery (`跨日随机重现`) for liked songs (~26% probability when eligible)
    ///    and rare serendipity rediscovery for high-completion unliked songs,
    /// 2. Fresh unplayed pre-warmed `.qaa` tracks (`play_count == 0`),
    /// 3. Fallback warm replay only when `allow_warm_fallback == true` (e.g. instant `<30ms` cold boot!).
    pub fn pick_next_track_for_station(
        &self,
        station_id: &str,
        exclude_id: Option<&str>,
        allow_warm_fallback: bool,
    ) -> Option<PickedTrack> {
        self.pick_next_track_at(station_id, exclude_id, allow_warm_fallback, unix_now_secs())
    }

    pub fn pick_next_track_at(
        &self,
        station_id: &str,
        exclude_id: Option<&str>,
        allow_warm_fallback: bool,
        now_secs: i64,
    ) -> Option<PickedTrack> {
        let today = day_bucket_for_timestamp(now_secs);
        let all = self.list_station_tracks(station_id);
        if all.is_empty() {
            return None;
        }

        let mut unplayed: Vec<TrackRecord> = Vec::new();
        let mut cross_day_liked: Vec<(TrackRecord, f64)> = Vec::new();
        let mut cross_day_ephemeral: Vec<(TrackRecord, f64)> = Vec::new();
        let mut warm_fallback: Vec<TrackRecord> = Vec::new();

        for tr in all {
            if exclude_id.is_some_and(|ex| ex == tr.id) {
                continue;
            }
            if tr.play_count == 0 {
                unplayed.push(tr);
                continue;
            }

            let prev_day = tr.last_played_day.unwrap_or(today);
            let days_since = (today - prev_day).max(0);
            let hours_since = (now_secs - tr.last_played_at.unwrap_or(0)) as f64 / 3600.0;

            if days_since >= 1 && hours_since >= 6.0 {
                if tr.is_liked {
                    // Spaced-familiarity curve: peaks pleasantly across 1..14 days, gently damped by play_count
                    let spacing_boost = 1.0 + ((days_since as f64).ln()).clamp(0.0, 2.8);
                    let fatigue_damp = 1.0 / (1.0 + 0.14 * (tr.play_count as f64));
                    let skip_damp = 1.0 / (1.0 + 0.5 * (tr.skip_count as f64));
                    let weight = (3.2 * spacing_boost * fatigue_damp * skip_damp).max(0.05);
                    cross_day_liked.push((tr.clone(), weight));
                } else if tr.skip_count == 0 && tr.play_count <= 2 {
                    let weight = 0.35 / (1.0 + 0.5 * (tr.play_count as f64));
                    cross_day_ephemeral.push((tr.clone(), weight));
                }
            }

            if tr.is_liked || (tr.skip_count == 0 && tr.play_count <= 2) {
                warm_fallback.push(tr);
            }
        }

        let mut rng = rand::thread_rng();

        // 1. Cross-day liked rediscovery (~26% chance when fresh unplayed tracks also exist, or 100% if no unplayed)
        if !cross_day_liked.is_empty() && (unplayed.is_empty() || rng.gen_bool(0.26)) {
            if let Some(chosen) = weighted_pick(&cross_day_liked, &mut rng) {
                return Some(PickedTrack {
                    record: chosen,
                    is_cross_day_rediscovery: true,
                });
            }
        }

        // 2. Fresh unplayed pre-warmed track (primary radio renewal stream)
        if !unplayed.is_empty() {
            return Some(PickedTrack {
                record: unplayed.remove(0),
                is_cross_day_rediscovery: false,
            });
        }

        // 3. Rare cross-day serendipity rediscovery of unskipped ephemeral gem
        if !cross_day_ephemeral.is_empty() && rng.gen_bool(0.35) {
            if let Some(chosen) = weighted_pick(&cross_day_ephemeral, &mut rng) {
                return Some(PickedTrack {
                    record: chosen,
                    is_cross_day_rediscovery: true,
                });
            }
        }

        // 4. Optional instant cold-boot / instant station-switch warm fallback
        if allow_warm_fallback && !warm_fallback.is_empty() {
            let idx = rng.gen_range(0..warm_fallback.len());
            return Some(PickedTrack {
                record: warm_fallback.swap_remove(idx),
                is_cross_day_rediscovery: false,
            });
        }

        None
    }

    /// Long-term library renewal & eviction (`推陈出新`):
    /// Evict stale/skipped tracks first. Favorites and active playback may
    /// exceed the budget and are never removed to make space.
    pub fn enforce_cache_budget(&self, protected_ids: &HashSet<String>) -> LibraryResult<usize> {
        let budget = self.cache_budget_bytes();
        let conn = self.conn.lock().unwrap();

        let mut total_bytes: u64 = conn
            .query_row(
                "SELECT COALESCE(SUM(qaa_size_bytes), 0) FROM tracks",
                [],
                |r| r.get::<_, i64>(0),
            )
            .unwrap_or(0)
            .max(0) as u64;

        let mut stmt = conn.prepare(
            "SELECT id, qaa_rel_path, qaa_size_bytes, play_count, skip_count
             FROM tracks WHERE is_liked = 0
             ORDER BY
                 CASE WHEN play_count = 0 THEN 1 ELSE 0 END ASC,
                 skip_count DESC,
                 play_count DESC,
                 COALESCE(last_played_at, created_at) ASC",
        )?;

        struct Cand {
            id: String,
            rel_path: String,
            size: u64,
            play_count: u32,
            skip_count: u32,
        }

        let candidates: Vec<Cand> = stmt
            .query_map([], |r| {
                Ok(Cand {
                    id: r.get(0)?,
                    rel_path: r.get(1)?,
                    size: r.get::<_, i64>(2)?.max(0) as u64,
                    play_count: r.get::<_, u32>(3)?,
                    skip_count: r.get::<_, u32>(4)?,
                })
            })?
            .filter_map(Result::ok)
            .collect();
        drop(stmt);

        let mut evicted = 0usize;
        for c in candidates {
            if protected_ids.contains(&c.id) {
                continue;
            }
            let aged_out = c.play_count >= 3 || (c.skip_count >= 1 && c.play_count >= 1);
            if (aged_out || total_bytes > budget)
                && self.remove_ephemeral(&conn, &c.id, &c.rel_path)?
            {
                total_bytes = total_bytes.saturating_sub(c.size);
                evicted += 1;
            }
        }
        Ok(evicted)
    }

    fn remove_ephemeral(&self, conn: &Connection, id: &str, rel: &str) -> LibraryResult<bool> {
        let Some(path) = self.track_path(id, rel) else {
            return Ok(false);
        };
        let tx = conn.unchecked_transaction()?;
        let removed = tx.execute(
            "DELETE FROM tracks WHERE id = ?1 AND qaa_rel_path = ?2 AND is_liked = 0",
            params![id, rel],
        )? > 0;
        if removed {
            if let Err(err) = std::fs::remove_file(path) {
                if err.kind() != std::io::ErrorKind::NotFound {
                    return Err(err.into());
                }
            }
        }
        tx.commit()?;
        Ok(removed)
    }

    /// Clear all non-liked ephemeral tracks while keeping all liked (`♥`) songs intact.
    pub fn clear_ephemeral_tracks(&self, protected_ids: &HashSet<String>) -> LibraryResult<usize> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = conn.prepare("SELECT id, qaa_rel_path FROM tracks WHERE is_liked = 0")?;
        let rows: Vec<(String, String)> = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .filter_map(Result::ok)
            .collect();
        drop(stmt);

        let mut removed = 0usize;
        for (id, rel) in rows {
            if protected_ids.contains(&id) {
                continue;
            }
            removed += usize::from(self.remove_ephemeral(&conn, &id, &rel)?);
        }
        Ok(removed)
    }

    pub fn stats_for_station(&self, station_id: &str) -> LibraryStats {
        let budget = self.cache_budget_bytes();
        let conn = self.conn.lock().unwrap();
        let (used, raw_eq, total, liked): (i64, i64, i64, i64) = conn
            .query_row(
                "SELECT
                     COALESCE(SUM(qaa_size_bytes), 0),
                     COALESCE(SUM(raw_pcm_bytes), 0),
                     COUNT(*),
                     COALESCE(SUM(CASE WHEN is_liked != 0 THEN 1 ELSE 0 END), 0)
                 FROM tracks",
                [],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .unwrap_or((0, 0, 0, 0));

        drop(conn);
        let ready = self.count_unplayed_for_station(station_id);

        LibraryStats {
            cache_used_bytes: used.max(0) as u64,
            cache_raw_equivalent_bytes: raw_eq.max(0) as u64,
            cache_budget_bytes: budget,
            total_tracks: total.max(0) as u32,
            liked_tracks: liked.max(0) as u32,
            station_unplayed_tracks: ready as u32,
        }
    }

    pub fn list_liked_tracks(&self) -> Vec<TrackRecord> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = match conn.prepare(
            "SELECT id, station_id, prompt, bpm, keyscale, duration_sec, seed,
                    qaa_rel_path, qaa_size_bytes, raw_pcm_bytes, is_liked,
                    play_count, skip_count, created_at, last_played_at, last_played_day
             FROM tracks
             WHERE is_liked != 0
             ORDER BY created_at DESC",
        ) {
            Ok(s) => s,
            Err(_) => return Vec::new(),
        };
        stmt.query_map([], |r| self.map_row(r))
            .ok()
            .into_iter()
            .flatten()
            .filter_map(Result::ok)
            .collect()
    }

    fn list_station_tracks(&self, station_id: &str) -> Vec<TrackRecord> {
        let conn = self.conn.lock().unwrap();
        let mut stmt = match conn.prepare(
            "SELECT id, station_id, prompt, bpm, keyscale, duration_sec, seed,
                    qaa_rel_path, qaa_size_bytes, raw_pcm_bytes, is_liked,
                    play_count, skip_count, created_at, last_played_at, last_played_day
             FROM tracks
             WHERE station_id = ?1 AND duration_sec >= ?2
             ORDER BY created_at ASC",
        ) {
            Ok(s) => s,
            Err(_) => return Vec::new(),
        };
        stmt.query_map(params![station_id, MIN_ROTATION_SEC], |r| self.map_row(r))
            .ok()
            .into_iter()
            .flatten()
            .filter_map(Result::ok)
            .collect()
    }

    fn map_row(&self, r: &rusqlite::Row<'_>) -> rusqlite::Result<TrackRecord> {
        let rel: String = r.get(7)?;
        let id: String = r.get(0)?;
        let qaa_path = self
            .track_path(&id, &rel)
            .ok_or(rusqlite::Error::InvalidQuery)?;
        Ok(TrackRecord {
            id,
            station_id: r.get(1)?,
            prompt: r.get(2)?,
            bpm: r.get::<_, f64>(3)? as f32,
            keyscale: r.get(4)?,
            duration_sec: r.get::<_, f64>(5)? as f32,
            seed: r.get::<_, i64>(6)? as u64,
            qaa_path,
            qaa_size_bytes: r.get::<_, i64>(8)?.max(0) as u64,
            raw_pcm_bytes: r.get::<_, i64>(9)?.max(0) as u64,
            is_liked: r.get::<_, i64>(10)? != 0,
            play_count: r.get::<_, u32>(11)?,
            skip_count: r.get::<_, u32>(12)?,
            created_at: r.get(13)?,
            last_played_at: r.get(14)?,
            last_played_day: r.get(15)?,
        })
    }
}

fn weighted_pick(items: &[(TrackRecord, f64)], rng: &mut impl Rng) -> Option<TrackRecord> {
    let sum: f64 = items.iter().map(|(_, w)| *w).sum();
    if sum <= 0.0 {
        return items.first().map(|(t, _)| t.clone());
    }
    let mut draw = rng.gen::<f64>() * sum;
    for (tr, w) in items {
        draw -= *w;
        if draw <= 0.0 {
            return Some(tr.clone());
        }
    }
    items.last().map(|(t, _)| t.clone())
}
