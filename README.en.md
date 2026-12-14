<h1 align="center">
  <img src="docs/images/endlesslo.png" width="112" height="112" alt=""><br>
  EndlessLo
</h1>
<p align="center"><strong>Pick a station. Your Mac writes the next lo-fi track while you listen.</strong></p>
<p align="center">
  <a href="#quick-start">Start</a> ·
  <a href="#twelve-stations">Stations</a> ·
  <a href="#playback-and-favorites">Keys</a> ·
  <a href="#development-and-tests">Code</a> ·
  <a href="README.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/images/late-study.png" width="31%" alt="Late Study in Chinese with playback controls and a saved track">
  <img src="docs/images/neon-drift.png" width="31%" alt="Neon Drift in English">
  <img src="docs/images/stardust.png" width="31%" alt="Stardust in Japanese with the controls hidden">
</p>

EndlessLo is an instrumental radio for the **macOS menu bar**. Try Late Study’s electric piano while you code, then wind down with Sleepy Glow. As you listen, a local model on Apple Silicon prepares the next track. Once the model is installed, you can listen offline.

- **Tune in anytime.** Each of the 12 stations has its own instruments, tempo and colors. If the cache is empty, the station’s ambience plays until the music fades in.
- **Keep it in sight.** Open the player from the menu bar or pin it to your desktop. Move the pointer away and the controls disappear, leaving a field of light rendered in Metal.
- **Keep a favorite.** Click ♥ to save the full local track. You might hear it on the same station again a few days later.

## Quick start

Use an Apple Silicon Mac with [Xcode 26 or later](https://developer.apple.com/xcode/), [stable Rust](https://rustup.rs/) and [Homebrew](https://brew.sh/). Allow about **10.9 GB** of extra disk space for the local model.

```sh
git clone --recurse-submodules https://github.com/backrunner/endlesslo.git
cd endlesslo
brew install mlx
./scripts/build_app.sh
open dist/EndlessLo.app
```

1. Click the record icon in the menu bar. Press <kbd>⌘</kbd> <kbd>,</kbd> to open Settings.
2. EndlessLo looks for an existing ACE Music model. If it’s missing, read the [model license](https://huggingface.co/mlx-community/ACE-Music-V1-Flash-4bit/blob/324721834ebcd1cf5a127fbdef6477750abed694/LICENSE) and click **Download** next to **Local model**. You can pause and resume the download.
3. Local generation starts automatically after verification. Press <kbd>⌘</kbd> <kbd>K</kbd> to browse stations or use a number key to tune in.

<p align="center">
  <img src="docs/images/settings-en.png" width="40%" alt="Settings during a model download with an optional Suno connection">
  <img src="docs/images/stations-en.png" width="40%" alt="The station picker with all twelve keyboard shortcuts">
</p>

<details>
<summary>Existing checkouts, custom MLX SDKs and macOS compatibility</summary>

- For an existing checkout, run `git submodule update --init --recursive` from the project root. GitHub source ZIPs omit submodule contents.
- If you have an MLX C++ SDK, skip the [Homebrew installation](https://formulae.brew.sh/formula/mlx). Set `ACEMUSIC_MLX_DIR` to the directory containing `include/mlx/mlx.h`, `lib/libmlx.dylib` and `lib/mlx.metallib`. Keep the same environment for builds and tests.
- Swift targets macOS 14. Prebuilt MLX libraries can require a newer OS. The build script reports the minimum version for your bundle and signs it locally with an ad hoc signature.
- To start in a standalone window, use `open dist/EndlessLo.app --args --window`.

</details>

## Twelve stations

Click the channel counter or station name to browse. Hover over a station in the picker to preview its style and tempo. The shortcuts follow the top row of your keyboard.

| Key | Station | Sound | BPM |
| :--: | :-- | :-- | --: |
| `1` | **Late Study** | Warm electric piano, laid-back beats and gentle room reflections | 68–76 |
| `2` | **Rainy Jazz** | Brushed drums, upright bass and jazz chords against the rain | 64–73 |
| `3` | **Neon Drift** | Bright arpeggios over slow analog synth pads | 74–83 |
| `4` | **Bamboo Tea** | Plucked strings, bamboo flute and sparse wooden percussion | 60–69 |
| `5` | **Sea Breeze** | Nylon-string bossa guitar with distant surf | 72–81 |
| `6` | **Stardust** | Soft felt piano and slowly evolving pads | 56–65 |
| `7` | **Cabin Folk** | Fingerpicked acoustic folk guitar, warm cello and fireside calm | 64–72 |
| `8` | **Chamber Keys** | Intimate neoclassical felt piano and soft chamber strings | 58–67 |
| `9` | **Dream Haze** | Clean chorus-reverb electric guitar and hazy bedroom beats | 64–74 |
| `0` | **Cozy Pixel** | Rounded 16-bit console keys, music-box bells and mellow groove | 68–77 |
| `-` | **Meadow Harp** | Celtic folk harp, gentle lute and airy woodland whistle | 60–70 |
| `=` | **Sleepy Glow** | Mellow bedside Rhodes and whisper-slow nocturnal pulse | 55–63 |

## Playback and favorites

Right-click the menu bar icon to skip, change stations or save a track. Drag any empty area to move the panel. It remembers its position until you quit. Use the **···** menu to switch to a standalone window and pin it to the desktop.

| With the player focused | Shortcut |
| --- | --- |
| Play or pause | <kbd>Space</kbd> |
| Previous / next station | <kbd>←</kbd> / <kbd>→</kbd> |
| Next track | <kbd>⌘</kbd> <kbd>→</kbd> |
| Volume up / down | <kbd>↑</kbd> / <kbd>↓</kbd> |
| Save or remove a local favorite | <kbd>⌘</kbd> <kbd>L</kbd> |
| Browse stations / open Settings | <kbd>⌘</kbd> <kbd>K</kbd> / <kbd>⌘</kbd> <kbd>,</kbd> |

**Seeking.** Click the progress line or drag and release. This works on cached tracks, completed local tracks and finished Suno songs. A paused track stays paused. While music is still being generated, the line shows progress only.

**Skipping.** When you skip or switch stations several times, the last selection wins. You can save a local track while it’s still being generated and skip immediately. Keep the app open until it finishes in the background and appears in **··· → Library**.

**Library and cache.** Tracks are untitled. Find them by station, creation time and duration. Saved clips under 90 seconds are available for manual replay only. The cache defaults to 1 GiB with a 256 MiB minimum. Cleanup and lower limits preserve favorites and the current track, so disk usage can exceed your setting.

## Where the music comes from

**Local generation is the default.** EndlessLo downloads the 4-bit ACE Music v1 Flash weights and supporting files from Hugging Face on request. It verifies each file with SHA-256 and reuses completed chunks after a restart. Clearing your music cache leaves the model in place.

Tracks aim for two to three minutes. The model can end early or take up to two extra bars to resolve. The first full window usually supplies 20.48 seconds of playable audio. Slower generation increases the buffer. If the buffer runs dry, ambience fades in until playback can resume from the same position.

<details>
<summary>Optional Suno MCP generation uses the network and song credits</summary>

Choose **Settings → [Suno MCP](https://suno.com/mcp) → Connect…** and authorize in your browser. Connecting alone creates no songs. Return to Settings and choose **Generate once** or **Continuous…**. Tokens stay in memory and the app returns to local mode on quit.

- Continuous mode requests a song on start, automatic advance, skip and station change. It sends the station style, tempo, key, instrumental instructions and target duration. **Submitted requests can cost credits even if you skip.** Background generation never calls Suno.
- The app checks credits before each creation. Insufficient credits, authorization failures or service errors switch generation back to your Mac. If the model is missing, download it in Settings while station ambience plays. You can also choose **Use local** at any time.
- A request can produce multiple versions. EndlessLo plays one finished version and keeps decoded audio only temporarily. Songs stay in your Suno library. The app never requests a separate paid download. Favorites and offline replay apply to local tracks. See [Suno’s credit and library FAQ](https://help.suno.com/en/articles/14486145).

</details>

## Development and tests

| Module | Responsibilities |
| --- | --- |
| [SwiftUI, AppKit and Metal](apps/macos/Sources/EndlessLoUI) | Menu bar, desktop window, fluid background and UI in English, Simplified Chinese, Japanese and Korean |
| [Rust core](crates/endlesslo-core/src) | Station scheduling, 48 kHz stereo mixing, crossfades, SQLite library and [QuaAudio](https://github.com/QuaDevTeam/QuaAudio) lossless cache |
| [acemusic-mlx](https://github.com/backrunner/acemusic-mlx) | Pinned Git submodule for streaming inference on Apple Silicon |

Build the app first. Swift tests link against the Rust dynamic library in `target/release`.

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --release --locked
swift test
```

<details>
<summary>Local model tests, generation settings and data paths</summary>

These muted tests need local weights and an audio output device. They run sequentially and cover buffering, rapid skips, song endings, fallback from Suno, archiving and automatic transitions. The Suno response is simulated and costs no credits.

```sh
cargo test --workspace --release --locked -- --ignored --test-threads=1 --nocapture
```

- Generation starts at 15 steps and CFG 1.0. After each track the player uses measured render time and the playback deadline to select settings for the next one. New live requests use up to 24 steps. Background tracks can use up to 32 steps and, with enough time, CFG 1.25. Settings stay fixed throughout each song.
- The library defaults to `~/Library/Application Support/EndlessLo/`. When launching the executable from a terminal, set `ENDLESSLO_DATA_DIR` to choose a library or `ENDLESSLO_MODELS_DIR` to specify a model search directory.

</details>

## License

EndlessLo source code is released under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for third-party attribution. The repository and app bundle exclude model weights. Separately downloaded weights are covered by the [ACE Music v1 Flash Community License Agreement](https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE).
