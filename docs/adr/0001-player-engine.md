# ADR 0001：在线视频播放引擎选型

- 状态：**提议（Proposed）**，等待版本负责人确认
- 日期：2026-12-08
- 影响范围：`lib/page/preview/*`、`android/app`、`pubspec.yaml`、桌面端构建
- 关联文档：`docs/player-controller-draft.md`（抽象草案）
- 前置工作：P0 已把「先起播原画再切档」改为单控制器决策（`InitialQualityPlan.resolve`），本 ADR 不改动该逻辑

---

## 1. 背景与问题

当前 Android 端播放链路是 `video_player 2.14.1` → `video_player_android 2.13.0` → `androidx.media3`（ExoPlayer）。P0 之后起播、续播、自动下一集、错误兜底都已收敛，但能力边界被 `video_player` 的公开 API 卡住：

| 需求 | 现状 | 卡点 |
|---|---|---|
| 内嵌 / 外挂字幕（.srt/.ass/.vtt） | **完全不支持** | `video_player_platform_interface 6.9.0` 全文无 subtitle 相关方法（已 grep 确认），`video_player_android` 也未实现 |
| 多音轨切换 | 刚有 API，未接入 | `getAudioTracks` / `selectAudioTrack` / `isAudioTrackSupportAvailable` 在 6.9.0 已有，Android 侧用 `TrackSelectionOverride` 实现；本项目尚未调用 |
| 画中画（PiP） | 不支持 | `video_player` 用 Flutter `Texture` 渲染，纹理无法进入系统 PiP 窗口 |
| 后台播放 / 媒体通知 | 不支持（音频走 `just_audio + audio_service`，视频没有） | 需 MediaSession |
| Windows / Linux 桌面播放 | **完全不可用** | `.flutter-plugins-dependencies` 实测：`windows`、`linux` 平台插件列表里没有任何视频插件 |
| HLS / ABR / fMP4 | 可用 | Media3 `media3-exoplayer 1.9.2` + `media3-exoplayer-hls`，HLS 自适应码率由 ExoPlayer 负责 |

也就是说：**HLS 本身不是问题，问题集中在字幕、音轨、PiP、后台、桌面五件事。**

### 1.1 实测基线（2026-12-08，本机 `build/app/outputs/flutter-apk/app-release.apk`）

| 指标 | 数值 | 取法 |
|---|---|---|
| APK 总大小 | 59 MB | `du -h` |
| `lib/arm64-v8a` | 18.87 MB | `unzip -l` 按目录累加 |
| `lib/armeabi-v7a` | 16.72 MB | 同上 |
| `lib/x86_64` | 20.32 MB | 同上（**纯浪费**：真机不用，见 1.2） |
| `classes.dex` | 3.18 MB | `unzip -l` |
| `.so` 存储方式 | `Stored`（未压缩） | `unzip -v` 第二列 |

关键推论：APK 内的 `.so` 是**未压缩直存**，所以「新增 native 库的解压体积」≈「APK 体积增量」，压缩率不能拿来打折。

### 1.2 一个先于选型的发现：APK 里有 20.3 MB 用不上的 x86_64

`android/app/build.gradle` 的 `abiFilters 'armeabi-v7a', 'arm64-v8a'` 只作用于 **NDK 产物**；Flutter 引擎的 `libflutter.so` / `libapp.so` 由 flutter 工具按 target-platform 打包，本次产物仍带 `x86_64`（且没有 32 位 `x86`，说明是 Flutter 默认的 x64 target 漏进来了）。

结论：**在讨论「加 12–20 MB 播放库」之前，先能白拿 20 MB 回来**。这一步与引擎选型无关，任何方案都该做（见 §6 第 0 步）。

---

## 2. 四个候选方案

> 已排除 `better_player`（停止维护、依赖已过期）。以下四个方案均按「最小改动可达」描述。

### 方案 1：继续 `video_player` + 自定义（维持现状）

- 引擎：ExoPlayer（Media3 1.9.2），通过 `video_player` 的 Texture 渲染。
- 增量：0。
- 能拿到：HLS/ABR/fMP4、倍速（`setPlaybackSpeed`）、音量、多音轨（接口已就绪，需自己接）、当前所有 P0 行为。
- 拿不到：字幕（无 API）、PiP（Texture 进不了系统窗口）、桌面端（无实现）。

### 方案 2：`media_kit`（libmpv）

- 结构：Dart 侧 `media_kit`（MIT）FFI 调 libmpv；`media_kit_libs_android_video` 在 **gradle 构建期**从 GitHub Releases 下载 `libmpv.so`（arm64/armv7/x86/x86_64 四个 jar，实测 `content-length`：arm64 5,729,978 B、armv7 5,499,353 B）。
- 能力：全格式（ffmpeg）、ASS/SRT/VTT 字幕（libass，完整样式）、`setAudioTrack` / `setSubtitleTrack(SubtitleTrack.uri(...))`、倍速、硬解（`mediacodec`）。
- 增量：native 库为新增；解压后 `.so` 体积**待测**（测法见 §8）。
- 桌面：支持 Windows/Linux/macOS。

### 方案 3：`fvp`（libmdk，`video_player` 的可插拔后端）

- 结构：`fvp` 是 **`video_player` 的平台实现**，`fvp.registerWith(options: {'platforms': [...]})` 之后，原 `VideoPlayerController` 代码不变即可换引擎；另有独立 `Player` API（`activeAudioTracks` / `activeSubtitleTracks` / `setMedia(url, MediaType.subtitle)` / `playbackRate`）用于字幕与音轨。
- 能力：Android 硬解默认开启；支持内嵌与外挂字幕；读 README：跨 Windows/Linux/macOS/iOS/Android；作者自述「**每个 CPU 架构约增加 10 MB**」；宣称 CPU/GPU/内存占用低于 libmpv 方案。
- 许可证：插件 BSD-3；核心 libmdk 是**闭源二进制 + 授权 key**，README 明确「Flutter 用户免费、key 已内置、可用于商业软件」。
- 构建风险：`fvp` 的 `cmake/deps.cmake` 在构建时从 **SourceForge nightly** 拉 `mdk-sdk-android.7z`。本机实测：请求 302 到 `downloads.sourceforge.net` 后 **0 字节超时**（与 GitHub Releases 大文件同样被拦），意味着这条构建链在本机当前网络下**跑不通**，需要预置本地包或镜像。

### 方案 4：直接接 Android Media3（自写 PlatformView + 原生通道）

- 结构：在 `android/app` 里写 Kotlin：`ExoPlayer` + `PlayerView`/`SurfaceView` + Pigeon/EventChannel，Dart 侧实现 `PlayerController`。
- 能力：官方全套 —— HLS ABR、fMP4、`SubtitleConfiguration` 外挂 srt/vtt/ass、`TrackSelectionParameters` 音轨、`PlaybackParameters` 倍速、`androidx.media3:media3-session` 后台、PiP（自己控 SurfaceView，可交给系统）。
- 包体：**native 增量 0**（`media3-exoplayer`/`-hls`/`-dash`/`-rtsp`/`-smoothstreaming` 已随 `video_player_android` 进入依赖树，见其 `android/build.gradle.kts`）；新增的是自己写的 Kotlin 类 + 可能需要 `media3-ui`（当前 APK 无 `androidx/media3/ui` 类）。
- 许可证：Apache-2.0。
- 代价：工程量最大（估 800–1200 行 Kotlin + 通道 + 状态映射），且**只解决 Android**，桌面端仍需另一个引擎。

---

## 3. 对比矩阵

图例：✅ 支持 / ⚠️ 支持但有条件 / ❌ 不支持 / 待测 = 未实测，附测法

| 维度 | 1 现状 video_player | 2 media_kit | 3 fvp | 4 直连 Media3 |
|---|---|---|---|---|
| 许可证 | ✅ BSD-3 + Apache-2.0 | ⚠️ 包装 MIT，**libmpv/ffmpeg = LGPLv3**（构建脚本 `--disable-gpl --enable-version3`） | ⚠️ 插件 BSD-3，**核心 libmdk 闭源 + key** | ✅ Apache-2.0 |
| APK 增量（arm64+armv7） | 0 | native 待测（jar 5.73/5.50 MB 压缩态，解压后估 12–14 MB/ABI，**以实测为准**） | 作者自述 ~10 MB/ABI → 约 +20 MB（待测） | ≈0 native；dex 增量待测（估 <1 MB） |
| ABI / minSdk 24 | ✅ 24 | ✅ libmpv 按 `apilvl=21` 编译，24 无碍 | ✅ 插件 `minSdk 21` | ✅ 24 |
| HLS / ABR / fMP4 | ✅ Media3 HLS，自动 ABR | ⚠️ ffmpeg hls demuxer；ABR 切换粒度待测 | ⚠️ ffmpeg hls demuxer；ABR 待测 | ✅ 官方 HLS ABR + fMP4 |
| 内嵌/外挂字幕 | ❌ 无 API | ✅ libass（ASS 样式完整） | ✅ 内嵌+外挂（`MediaType.subtitle`）；ASS 渲染细节待测 | ⚠️ 支持 srt/vtt/ass，但**无 libass**，ASS 定位/特效会丢 |
| 多音轨 | ⚠️ API 已存在，未接入 | ✅ | ⚠️ 仅 fvp `Player` API，`video_player` 接口层未实现 | ✅ |
| 倍速 | ✅ | ✅ | ✅ | ✅ |
| PiP | ❌ Texture 无法进 PiP 窗口 | ❌ 同为 Texture 路径 | ⚠️ 支持 `options.viewType: platformView` 与 `tunnel` 直出 SurfaceView（`lib/fvp.dart:32`），理论可行，待测 | ✅ 自控 SurfaceView，最直接 |
| 后台播放 / 媒体通知 | ❌ | ⚠️ 需自接 `audio_service` | ⚠️ 需自接 | ✅ `media3-session` |
| 硬解 / 功耗 | ✅ MediaCodec | ✅ mediacodec（多一层 GL 拷贝，功耗待测） | ✅ 默认硬解，作者称功耗低于 libmpv（待测） | ✅ MediaCodec |
| 维护活跃度（2026-12-08 实测） | ✅ Google 维护（flutter/packages） | ⚠️ **2026-09-01 至今仅 1 次提交**（2026 全年 27 次）；GitHub Releases 最新标签停在 2023-10 | ✅ 2026-09-01 至今 17 次提交；369 stars / 87 open issues | ✅ 2026-12-08 仍在推送 |
| Windows / Linux | ❌ 无插件实现（实测） | ✅ | ✅ | ❌ 仅 Android |
| Web | ✅ video_player_web | ⚠️ 走 HTML `<video>`，格式受限 | ⚠️ 非目标 | ❌ |

---

## 4. 逐维度依据

### 4.1 许可证

- **方案 1/4**：`video_player` BSD-3、Media3 Apache-2.0，闭源商业分发无障碍。
- **方案 2**：`media_kit` 本身 MIT，但实际随包分发的是 `libmpv.so`。其构建脚本 `buildscripts/flavors/default.sh` 明确 `--disable-gpl --disable-nonfree --enable-version3`，即 **LGPLv3**。APK 里是**动态链接的独立 `.so`**，不是静态链接，因此可以合规：需要随包提供 LGPL 文本与「如何获取该库源码/替换该库」的说明。**风险点**：Android 上用户实际上很难替换 APK 内的 `.so`，这一点在部分公司的合规口径里属于灰区，闭源分发给外部客户前应让法务确认。若有人为了省体积改成静态链接，则**直接不可接受**。
- **方案 3**：插件 BSD-3，核心 libmdk 是闭源二进制，README 的授权原文是「Free for Flutter users. A key is already included. Can be commercial softwares.」。**没有 LGPL 静态链接问题**，但代价是核心不可审计、不可自行打补丁，且授权策略由作者单方面决定 —— 这是**供应商锁定风险**，不是许可证风险，别混为一谈。
- **结论**：许可证上方案 1/4 最干净；方案 2 需要一次法务确认；方案 3 是商业授权模式而非开源许可。

### 4.2 体积

- 基线见 §1.1。`.so` 未压缩直存 → 增量按解压体积算。
- 方案 2：`media_kit_libs_android_video 1.3.8` 的 gradle 脚本从 `github.com/media-kit/libmpv-android-video-build/releases/download/v1.1.7/` 拉 4 个 jar，实测 `content-length` 为 arm64 5,729,978 B、armv7 5,499,353 B。jar 内是 strip 过的 `libmpv.so`，**本机无法下载（GitHub Releases 的 CDN 被拦，`curl` 返回 000）**，故解压体积标注待测；按 .so 常见压缩比 2.0–2.4 估 12–14 MB/ABI。
- 方案 3：只有作者 README 的口径「about 10MB size increase per cpu architecture」，属**官方宣称，非本项目实测**。按 2 个 ABI 算 ≈ +20 MB，即在 59 MB 基础上 +34%。
- 方案 4：`media3-exoplayer*` 已在依赖树内（`video_player_android/android/build.gradle.kts` 里 `exoplayerVersion = "1.9.2"`，含 exoplayer、hls、dash、rtsp、smoothstreaming 五个 artifact），native 增量为 0；新增只有自己写的 Kotlin 类，以及（若用 `PlayerView`）`media3-ui`。
- **抵消手段**：先做 §1.2 的 x86_64 瘦身，可直接回收 20.3 MB，足以抵掉方案 2/3 的全部增量。换句话说，「体积」这个维度不该成为否决方案 2/3 的理由，前提是先瘦身。

### 4.3 ABI 与 minSdk

- 项目 `minSdkVersion` 来自 `flutter.minSdkVersion`，本机 Flutter 3.44.9 的 `FlutterExtension.kt:26` 定义为 **24**（实测读取，不是猜）。
- 方案 2 的 libmpv 在本机脚本里以 `apilvl=21` 编译 → 24 兼容。
- 方案 3 插件 `defaultConfig { minSdk = 21 }` → 24 兼容。
- 方案 4 只需 `media3` 的 minSdk（19+）→ 兼容。
- 结论：四个方案在 minSdk 24 上都没有障碍，**这一维度不构成差异**，但要注意方案 2/3 都会把 `x86`/`x86_64` 的库也带进来，必须在 `abiFilters` 或 `packagingOptions` 里显式裁掉，否则体积翻倍。

### 4.4 HLS / ABR / fMP4

- 方案 1/4：服务端当前是**惰性分片 MPEG-TS**（HLS playlist 一次给全量 `#EXTINF` + `#ENDLIST`，`.ts` 按需转），Media3 `HlsMediaSource` 原生支持，ABR 由 `DefaultLoadControl` + `AdaptiveTrackSelection` 负责。若服务端将来切 fMP4 分片，Media3 1.9.2 亦支持。
- 方案 2/3：都走 ffmpeg 的 `hls` demuxer。它能播，但**自适应切换的粒度与平滑度与 ExoPlayer 不同**（ffmpeg hls demuxer 通常在分段边界按带宽重选 variant，没有 ExoPlayer 那种码率平滑器）。若 P1 的目标包含「弱网下切档不卡顿」，这是需要实测的一项。
- **待测**：同一份 86 分钟片源、同一网络限速曲线下，起播时间、切档次数、卡顿次数；测法见 §8。

### 4.5 字幕

- 方案 1：**硬缺口**。`video_player_platform_interface 6.9.0` 无任何 subtitle 方法（已全文 grep），`video_player_android 2.13.0` 也没有字幕类。
- 方案 2：libmpv + libass，ASS 的定位、样式、karaoke 都能渲染 —— 字幕能力天花板最高。
- 方案 3：`Player.setMedia(url, MediaType.subtitle)` 可挂外挂字幕，`activeSubtitleTracks` 切换内嵌轨，另有 `onSubtitleText((start, end, texts) {})` 回调可把每条字幕文本交给 Flutter 自绘（`lib/src/player.dart:897`）。ASS 的完整度取决于 MDK 内置渲染器，**待测**（用带定位与特效的 .ass 比对）。
- 方案 4：`SubtitleConfiguration` 支持外挂 srt/vtt/ass，内嵌轨由 `Player.getCurrentTracks()` 暴露。但 **Media3 没有 libass**，ASS 的定位/特效会退化成普通文本 —— 对「看番」场景是明显减配。

### 4.6 多音轨 / 倍速 / PiP / 后台

- 多音轨：方案 1 其实**已经具备**（`video_player 2.14.1` 暴露 `getAudioTracks` / `selectAudioTrack`，Android 侧用 `TrackSelectionOverride` 实现，测试里有 `testGetAudioTracks_withMultipleAudioTracks`）。缺的只是本项目没接 UI。这一点很关键：**多音轨不需要换引擎。**
- 倍速：四个方案都支持；方案 1 走 `setPlaybackSpeed` → `PlaybackParameters`，默认保持音调。
- PiP：真正分水岭。方案 1/2 用 Flutter `Texture`，系统 PiP 窗口拿不到画面（PiP 需要 `SurfaceView`/`Surface` 交给 `PictureInPictureParams`），因此**在当前架构下 PiP 实质不可做**。方案 4 自己持有 `PlayerView`（内部 `SurfaceView`），提 PiP 是常规工作。方案 3 有 platformView 渲染模式，理论可行但需要实测 hybrid composition 下与 Flutter 手势层的叠加（本项目单击显隐、双击 ±15s 全靠 Flutter 手势层）。
- 后台播放：方案 4 的 `media3-session` 是唯一「官方形态」；其余都要自己搭 `audio_service`（项目已有该依赖，成本可控）。

### 4.7 硬解与功耗

- 方案 1/4 都是 `MediaCodec`，功耗差异主要来自渲染路径（Texture vs SurfaceView），一般 SurfaceView 更省（少一次 GPU 拷贝）。
- 方案 2 是 mpv `hwdec=mediacodec` + mpv 自己的 GL 渲染，多一层纹理拷贝，1080p 长播的功耗**待测**。
- 方案 3 作者宣称「Lower cpu, gpu and memory load than libmpv based players」，属**自述**，需实测。

### 4.8 维护活跃度（全部为 2026-12-08 GitHub API 实测）

| 仓库 | 最近推送 | 2026-09-01 起提交数 | open issues | stars |
|---|---|---|---|---|
| `flutter/packages`（video_player） | 随 Google 节奏 | — | — | — |
| `media-kit/media-kit` | 2026-11-23 | **1** | 382 | 1860 |
| `wang-bin/fvp` | 2026-11-15 | **17** | 87 | 369 |
| `androidx/media` | 2026-12-08 | 持续 | 963 | 3112 |

补充：`media_kit` 的 GitHub Releases 最新标签是 `media_kit_video-v1.2.3`（2023-10-19），pub 上 1.2.6 仍是当前版本 → **发布节奏近乎停滞**，虽然 star 多（1860）、pub 月下载 47 万，但「热闹」不等于「在维护」。`fvp` 提交更密，但 open issues 87 个、单人主导、核心闭源。

---

## 5. 决策

**推荐：方案 4（直接接 Android Media3），但按「先抽象、后换引擎」分阶段落地。**

一句话理由：**它是在既有能力（HLS/ABR、硬解、音轨）之上唯一能把字幕、PiP、后台一次性补齐、且不增加包体、不引入许可证与供应商风险的方案；代价是一次性的原生工程量。**

选择它的四条硬依据：

1. **体积 0 增量**：`media3-exoplayer` 全五件套已在 APK 依赖树里，新增的只有自己的 Kotlin 代码。对 59 MB 的包来说，这是唯一「加能力不加体积」的选项。
2. **许可证最干净**：Apache-2.0，闭源分发无障碍；不需要法务介入（方案 2 需要），不依赖单一作者的授权 key（方案 3 需要）。
3. **能力最全且是官方形态**：字幕（外挂+内嵌）、多音轨、倍速、PiP、后台媒体会话，全部有官方 API；不存在「接口层没实现，得绕过」的情况（方案 3 的 `getAudioTracks` 就没实现）。
4. **维护风险最低**：Google 维护、2026-12-08 仍在推送；对比方案 2 的「一个季度一次提交」和方案 3 的「单人 + 闭源核心」。

**明确的取舍（必须写进验收）**：

- 方案 4 **不解决 Windows/Linux 桌面播放**。桌面端视频现在就是不可用（实测无插件），所以不构成回归；若 P1 的验收标准包含「Windows 能播」，则推荐改为 **方案 3（fvp）优先**，因为它同时覆盖 Android 与桌面，且是 `video_player` 的 drop-in 后端，改动面最小。
- Media3 **没有 libass**，ASS 的定位/特效会退化。若「番剧 ASS 特效字幕」是硬需求，则字幕这一项只有方案 2（libmpv）能满足 —— 届时建议「方案 4 主体 + 字幕走 Dart 侧自绘（或用 fvp 的 subtitle 回调）」，而不是为字幕整体换引擎。

**回退方案：方案 1（现状 `video_player`）。** 因为抽象层先行，回退等于「关掉 feature flag」，不涉及代码回滚。

---

## 6. 迁移步骤（每步可独立回退）

| 步 | 内容 | 可回退性 | 验收 |
|---|---|---|---|
| **0. 瘦身 + 基线** | 去掉 APK 里的 `x86_64`（`flutter build apk --target-platform android-arm,android-arm64`，或 `packagingOptions` 排除）；记录基线：APK 体积、冷起播时间、切档耗时、`[video] open request=` 日志次数 | 改 `build.gradle` / 构建命令，还原即回退 | APK 从 59 MB 降到 ~39 MB；`[video] open request=1` 仍只出现一次 |
| **1. 抽象层** | 新增 `PlayerController` + `PlayerValue` + `VideoPlayerEngineAdapter`（纯 Dart 包装现有 `VideoPlayerController`），页面改为依赖抽象（详见 `docs/player-controller-draft.md`） | 纯 Dart，`git revert` 一个提交 | 全部真机回归与步 0 基线一致；无行为变化 |
| **2. 字幕（不换引擎）** | 在 Dart 层解析旁挂 `.srt`/HLS 字幕轨并用 Flutter 文本渲染，挂在 `PlayerController` 之上 | UI 开关关闭即回退 | 字幕可开关、可调字号、不错位 |
| **3. Media3 适配器** | `android/app` 内新增 Kotlin `Media3PlayerView`（`ExoPlayer` + `SurfaceView`）+ Pigeon 通道 + `Media3EngineAdapter`，**feature flag 默认关闭** | flag 关 → 走步 1 的 `VideoPlayerEngineAdapter`，行为与今天逐字节一致 | flag 开：起播/续播/切档/自动下一集/缓冲指示/错误兜底全部复现；PiP 与后台通知可用 |
| **4.（可选）桌面** | 若桌面播放进入范围，用 `fvp.registerWith(platforms: ['windows','linux'])` 作为**第三个适配器**，复用同一抽象 | 不注册即回退 | Windows 能播 HLS + 字幕 |

顺序不能颠倒：**步 1 之前不要碰原生**。现在 `VideoPlayerController` 类型散落在 4 个文件 11 处（清单见草案文档），先收敛再换引擎，否则每换一次引擎都要改一遍 UI。

### 6.1 对包体与构建时间的影响

- 包体：步 0 −20.3 MB；步 3 +（自写 Kotlin，估 <1 MB，含 `media3-ui` 约 +0.3 MB）。净效果 **59 MB → 约 39–40 MB，能力反而更多**。
- 构建时间：步 3 只多编译一个 Kotlin 模块，增量约数十秒；**不引入任何构建期联网下载**（对比方案 2/3 需从 GitHub Releases / SourceForge 拉几十 MB 二进制，本机实测这两处**当前都下载失败**，会直接卡住 CI 与本机构建）。

---

## 7. 风险登记

| 风险 | 等级 | 说明与缓解 |
|---|---|---|
| **许可证** | 低（方案 4） | Apache-2.0。若最终选方案 2，必须先过法务：LGPLv3 + 动态 `.so` + 「用户可替换」的可操作性说明；严禁静态链接 |
| **体积** | 低（方案 4） | native 0 增量。方案 2/3 的 +12–20 MB 在未瘦身前是 +20–34%，先做步 0 |
| **稳定性 / 回归** | **中高** | 自写原生层要自己映射：`onPlayerError` → 现有 `_describePlaybackError` 文案、`buffered` 区间 → `BufferingIndicator` 的「余量」算法（`bufferedEnd - position`，这是历史 bug 点）、`isCompleted` → 自动下一集。任一处语义漂移都会重现旧 bug。缓解：步 1 的抽象层先固定这些语义，步 3 只做映射 |
| **PlatformView 与手势层** | 中 | 现有交互是 Flutter 手势（单击显隐、双击 ±15s、`IgnorePointer` 的缓冲指示器）。切换成 PlatformView 后，触摸事件命中测试需要实测；`Stack` 叠加顺序要重排 |
| **PiP 生命周期** | 中 | 全屏页 `SystemChrome.setEnabledSystemUIMode(immersive)` 与 PiP 互相干扰，进出 PiP 要恢复方向/沉浸状态 |
| **后续维护成本** | 中 | 自维护 800–1200 行原生 + 每次 media3 大版本升级要跟（1.9 → 1.10 有过 API 调整）。对比方案 2 的「上游接近停更，出问题只能自己 fork」和方案 3 的「核心闭源，出问题只能等作者」，方案 4 的成本是**可控且可分摊**的 |
| **方案 3 特有** | 高（若选它） | 构建期依赖 SourceForge nightly（本机不可达）；核心闭源；授权 key 由作者单方维护 |
| **方案 2 特有** | 高（若选它） | 上游提交停滞；LGPLv3 合规灰区；`+12–14 MB/ABI` |

---

## 8. 待测项与测法

| 待测 | 测法 |
|---|---|
| media_kit 解压后 `.so` 体积 | `flutter pub add media_kit media_kit_libs_android_video` 后 `flutter build apk`，`unzip -l app-release.apk \| grep libmpv`；或直接 `unzip -l default-arm64-v8a.jar` |
| fvp 实际增量 | 同上，看 `libmdk.so` / `libffmpeg.so` 条目 |
| 方案 4 dex 增量 | Android Studio APK Analyzer 对比 `classes*.dex` 前后大小；或 `unzip -l` 累加 |
| ABR 平滑度 | 用 `tc`/限速代理把带宽在 8 Mbps ↔ 1 Mbps 之间阶跃，记录切档次数、卡顿次数、平均码率；同一片源同一脚本跑三遍 |
| 起播时间 | `[video] open request=1` 打点到首帧（`firstFrameRendered`）时间差，10 次取中位数 |
| 功耗 | 1080p 连续播放 30 分钟，`adb shell dumpsys batterystats` 前后差值；同机型同亮度 |
| ASS 渲染完整度 | 准备含定位（`\pos`）、描边、karaoke 的 .ass，四方案各截 3 帧比对 |
| PiP 可行性（方案 3） | 在 platformView 模式下调用 `enterPictureInPictureMode`，看是否黑屏 |
| 桌面构建 | `flutter build windows --release`，确认 fvp 的 C++ 插件能过 MSVC 编译 |

---

## 9. 附：本 ADR 用到的实测命令

```bash
# APK 各 ABI 体积
unzip -l build/app/outputs/flutter-apk/app-release.apk \
  | awk '$4 ~ /^lib\// {split($4,a,"/"); s[a[2]]+=$1} END {for (k in s) printf "%s %.2f MB\n", k, s[k]/1048576}'

# .so 是否压缩存储（Stored = 未压缩）
unzip -v build/app/outputs/flutter-apk/app-release.apk | grep -E "lib(flutter|app)\.so"

# 平台插件清单（确认 windows/linux 无视频插件）
node -e "const d=require('./.flutter-plugins-dependencies');console.log('windows:',d.plugins.windows.map(x=>x.name).join(','))"

# 上游活跃度
curl -s "https://api.github.com/repos/wang-bin/fvp/commits?since=2026-09-01T00:00:00Z&per_page=100" | node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>console.log(JSON.parse(s).length))"
```
