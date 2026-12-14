//! EndlessLo Core Engine (`Swift + Rust` macOS Lo-Fi Radio)
//! - 12 four-character Lo-Fi stations covering gentle, atmospheric study/work soundscapes
//! - Strictly instrumental, relaxing work/study prompt composer
//! - `QuaAudio` IntMDCT lossless `.qaa` audio cache (`~3×` higher song density per MiB)
//! - Minimum cache budget enforcement (`>= 256 MiB`), cross-day rediscovery (`跨日随机重现`), and renewal (`推陈出新`)
//! - 48 kHz dual-deck equal-power crossfade CoreAudio mixer + `-16 LUFS` loudness normalization

pub mod ambient;
pub mod audio;
pub mod library;
pub mod stations;
