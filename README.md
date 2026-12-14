<h1 align="center">
  <img src="docs/images/endlesslo.png" width="112" height="112" alt=""><br>
  EndlessLo
</h1>
<p align="center"><strong>选个电台，让 Mac 接着写 Lo-Fi。</strong></p>
<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#十二个电台">电台</a> ·
  <a href="#播放与收藏">快捷键</a> ·
  <a href="#开发与测试">开发</a> ·
  <a href="README.en.md">English</a>
</p>

<p align="center">
  <img src="docs/images/late-study.png" width="31%" alt="深夜自习，展开播放控件并收藏当前曲目">
  <img src="docs/images/neon-drift.png" width="31%" alt="英文界面的霓虹漫游电台">
  <img src="docs/images/stardust.png" width="31%" alt="日文界面的星尘冥想，指针移开后隐藏控件">
</p>

EndlessLo 是一台住在 **macOS 菜单栏**里的纯音乐电台。写代码时听深夜自习的电钢琴，睡前换成晚安柔琴。你在听这一首，Apple Silicon 上的本地模型已经在准备下一首。模型就绪后，断网也能听。

- **随时切台**　12 个电台各有自己的乐器、节奏与配色。没有缓存时，先听一段环境声，等音乐自然淡入。
- **安静陪伴**　从菜单栏打开，或拖到桌面置顶。鼠标移开后控件隐去，Metal 绘制的光影随音乐缓慢变化。
- **留住喜欢的旋律**　点 ♥ 保存整首本地乐曲。过几天，它也许会在同一个电台再次响起。

## 快速开始

准备一台 Apple Silicon Mac，安装 [Xcode 26 或更新版本](https://developer.apple.com/xcode/)、[Rust stable](https://rustup.rs/) 和 [Homebrew](https://brew.sh/)。本地模型另需约 **10.9 GB** 磁盘空间。

```sh
git clone --recurse-submodules https://github.com/backrunner/endlesslo.git
cd endlesslo
brew install mlx
./scripts/build_app.sh
open dist/EndlessLo.app
```

1. 点击菜单栏的唱片图标，按 <kbd>⌘</kbd> <kbd>,</kbd> 打开设置。
2. 应用会自动查找已有的 ACE Music 模型。如果尚未安装，请先阅读[模型许可](https://huggingface.co/mlx-community/ACE-Music-V1-Flash-4bit/blob/324721834ebcd1cf5a127fbdef6477750abed694/LICENSE)，再点「本地模型」旁的「下载」。下载可以暂停和继续。
3. 下载并校验完成后，本地生成会自动开始。按 <kbd>⌘</kbd> <kbd>K</kbd> 选台，或者直接按数字键。

<p align="center">
  <img src="docs/images/settings-zh.png" width="40%" alt="在设置中下载本地模型、查看许可或连接 Suno">
  <img src="docs/images/stations-zh.png" width="40%" alt="十二个电台及快捷键，当前选中暖炉木屋">
</p>

<details>
<summary>已有工作副本、自定义 MLX SDK 与系统版本</summary>

- 已经克隆过仓库时，在根目录执行 `git submodule update --init --recursive`。GitHub 的源码 ZIP 不包含子模块内容。
- 已有 MLX C++ SDK 时，可跳过 [Homebrew 安装](https://formulae.brew.sh/formula/mlx)。设置 `ACEMUSIC_MLX_DIR` 指向包含 `include/mlx/mlx.h`、`lib/libmlx.dylib` 和 `lib/mlx.metallib` 的目录，构建和测试使用同一环境。
- Swift 部署目标是 macOS 14。预编译的 MLX 库可能要求更新的系统，脚本会显示该构建实际要求的最低版本，并对应用做本地临时签名。
- 从独立窗口启动可用 `open dist/EndlessLo.app --args --window`。

</details>

## 十二个电台

点击频道号或电台名称可以选台。把指针移到电台名称上可以预览风格和速度。下表的按键对应主键盘顶排。

| 按键 | 电台 | 你会听到 | BPM |
| :--: | :-- | :-- | --: |
| `1` | **深夜自习** | 温暖的电钢琴、松弛的鼓点和柔和的室内回响 | 68–76 |
| `2` | **雨夜爵士** | 窗雨下的爵士和弦、刷鼓和低音提琴 | 64–73 |
| `3` | **霓虹漫游** | 合成器长音里穿插着轻快的琶音 | 74–83 |
| `4` | **竹林茶室** | 拨弦、竹笛和留白较多的木质打击乐 | 60–69 |
| `5` | **海风午后** | 远处的浪声与尼龙弦吉他的 Bossa 节奏 | 72–81 |
| `6` | **星尘冥想** | 沉静的毡音钢琴和缓慢流动的合成器铺底 | 56–65 |
| `7` | **暖炉木屋** | 钢弦民谣指弹、温润大提琴与轻柔炉火氛围 | 64–72 |
| `8` | **书房弦音** | 抒情毛毡旧钢琴与柔和的室内弱音弦乐 | 58–67 |
| `9` | **梦泡微光** | 清澈混响电吉他、柔雾铺底与松弛卧室慢鼓 | 64–74 |
| `0` | **像素小镇** | 圆润的 16-bit 怀旧琴音、钟琴与轻快鼓点 | 68–77 |
| `-` | **秘境竖琴** | 凯尔特竖琴、温润鲁特琴与柔和低音木笛 | 60–70 |
| `=` | **晚安柔琴** | 温暖的床头电钢、弱音吉他与极缓助眠节拍 | 55–63 |

## 播放与收藏

右键点击菜单栏图标可以切歌、切台或收藏。按住播放器空白处即可拖动浮窗，本次运行期间会记住位置。想让它常驻桌面，可从「···」菜单切换到独立窗口并置顶。

| 播放器获得焦点时 | 快捷键 |
| --- | --- |
| 播放或暂停 | <kbd>空格</kbd> |
| 上一个 / 下一个电台 | <kbd>←</kbd> / <kbd>→</kbd> |
| 下一首 | <kbd>⌘</kbd> <kbd>→</kbd> |
| 调高 / 调低音量 | <kbd>↑</kbd> / <kbd>↓</kbd> |
| 收藏或取消收藏本地曲目 | <kbd>⌘</kbd> <kbd>L</kbd> |
| 选择电台 / 打开设置 | <kbd>⌘</kbd> <kbd>K</kbd> / <kbd>⌘</kbd> <kbd>,</kbd> |

**定位播放**　点击进度线，或拖动后松手。缓存、已生成完的本地乐曲和 Suno 成曲都能定位，暂停时拖动会保持暂停。生成中的音频只显示进度。

**切歌与收藏**　连续切歌或切台时，播放器优先处理最后一次选择。如果收藏了一首还在生成的乐曲，可以直接切歌。请保持应用运行，直到它在后台补齐并出现在「··· → 曲库」中。

**曲库与缓存**　乐曲没有标题，按电台、生成时间和时长查找即可。短于 90 秒的收藏只能手动重播。缓存默认 1 GiB，最低 256 MiB。清理和调低上限都会保留收藏与当前曲目，因此实际占用可能超过设定值。

## 音乐在哪里生成

**默认在本机生成。** 应用按需从 Hugging Face 下载 ACE Music v1 Flash 的 4-bit 权重及配套文件，逐个校验 SHA-256。重启后可复用已下载的分段。模型和曲库分开存放，清理曲库不会删除模型。

每首曲子的目标时长约为 2–3 分钟。模型可以提前结束，也可以多用两小节收尾。首个完整窗口通常提供 20.48 秒可播放音频。生成变慢时播放器会增加缓冲，缓冲耗尽时淡入环境声，音乐准备好后从原处继续。

<details>
<summary>可选的 Suno MCP 会联网并消耗生成点数</summary>

在「设置 → [Suno MCP](https://suno.com/mcp)」点「连接…」，通过系统浏览器授权。连接本身不会生成歌曲。回到设置，可选「生成一次」或「连续生成…」。授权令牌只保存在内存中，退出后恢复本地模式。

- 连续模式在开始、自动续播、切歌和切台时请求新曲。每次都会发送电台风格、节奏、调性、纯音乐要求和目标时长。**提交后即使切歌也可能扣点**。后台预生成不会调用 Suno。
- 应用在创建前检查点数。余额不足、授权失败或服务不可用时自动切回本地。没有本地模型时，可在设置中下载，等待期间会播放环境声。也可以随时点「切回本地」。
- 一次请求可能产生多个版本，播放器选取一个完成的版本临时解码播放。歌曲保存在 Suno 曲库，应用不会请求额外的付费下载。♥ 收藏和离线回放只适用于本地曲目。详见 [Suno 点数和保存规则](https://help.suno.com/en/articles/14486145)。

</details>

## 开发与测试

| 模块 | 职责 |
| --- | --- |
| [SwiftUI、AppKit 与 Metal](apps/macos/Sources/EndlessLoUI) | 菜单栏、桌面窗口、流动背景与中英日韩四种界面语言 |
| [Rust 核心](crates/endlesslo-core/src) | 电台编排、48 kHz 立体声混音、交叉淡化、SQLite 曲库与 [QuaAudio](https://github.com/QuaDevTeam/QuaAudio) 无损缓存 |
| [acemusic-mlx](https://github.com/backrunner/acemusic-mlx) | 固定版本的 Git 子模块，负责在 Apple Silicon 上流式推理 |

先执行构建脚本，Swift 测试会链接 `target/release` 中的 Rust 动态库。

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
cargo test --workspace --release --locked
swift test
```

<details>
<summary>真实模型测试、生成参数与数据目录</summary>

以下测试需要本地权重和可用的音频输出设备。测试以静音方式串行运行，覆盖起播缓冲、连续切歌、收尾、Suno 失败后回退本地、整首归档与自动换曲。Suno 请求使用模拟结果，不消耗点数。

```sh
cargo test --workspace --release --locked -- --ignored --test-threads=1 --nocapture
```

- 本地生成从 15 步、CFG 1.0 开始。每首完成后根据实测耗时和播放进度调整后续生成参数。前台新请求最多 24 步，后台预生成最多 32 步，算力充足时可用 CFG 1.25。单曲内参数固定。
- 曲库默认保存在 `~/Library/Application Support/EndlessLo/`。从终端运行可执行文件时，可用 `ENDLESSLO_DATA_DIR` 指定曲库，用 `ENDLESSLO_MODELS_DIR` 指定模型搜索目录。

</details>

## 许可

EndlessLo 源码以 [Apache License 2.0](LICENSE) 开源。第三方组件署名见 [NOTICE](NOTICE)。仓库和应用均不含模型权重，另行下载的权重适用 [ACE Music v1 Flash Community License Agreement](https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE)。
