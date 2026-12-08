# PlayerController 抽象草案（P1 / 设计稿，非实现）

- 状态：草案（Draft），与 `docs/adr/0001-player-engine.md` 配套
- 目标：先把播放器**类型**收敛到一个抽象后面，再谈换引擎。抽象落地后，`docs/adr` 里的方案 2/3/4 都只是「新增一个适配器 + 开一个 flag」，页面代码零改动。
- 本文只定义契约与边界，**不含实现**，也不改任何生产代码。

---

## 1. 为什么需要这层抽象（现状的病）

当前 `VideoPlayerController` 这个具体类型散落在 4 个文件、11 处：

| 文件 | 行 | 用法 | 换引擎时的麻烦 |
|---|---|---|---|
| `lib/page/preview/PreviewPage.dart` | 59 | `VideoPlayerController? _videoController` 字段 | 整个页面的状态类型 |
| 同上 | 244 | `VideoPlayerController.networkUrl(...)` 内联构造 | **引擎构造点藏在页面里**，换引擎要改页面 |
| 同上 | 293 | `_bitrateOfSource(VideoPlayerController controller)` | 签名耦合 |
| 同上 | 1038–1039 | `aspectRatio: c.value.aspectRatio` + `VideoPlayer(c)` | **渲染 widget 耦合** |
| 同上 | 1124 | `_buildVideoControls(VideoPlayerController c)` | 控件层耦合 |
| 同上 | 1138 | `ValueListenableBuilder<VideoPlayerValue>` | **值类型耦合**（22 处 `.value.`） |
| 同上 | 1400 / 1402 | `c.setVolume(0 / 1.0)` | 方法耦合 |
| `VideoFullscreenPage.dart` | 31 | `final VideoPlayerController controller` | 跨页传参类型 |
| 同上 | 44 | `void Function(VideoPlayerController, String)? onQualityChanged` | 回调签名 |
| 同上 | 62 / 68 | `VideoPlayerController? _swapped` + `_c` getter | 切档接管逻辑 |
| 同上 | 287 / 475 / 507 | `VideoPlayer(_c)`、`_buildCenterButtons(VideoPlayerValue)` | 渲染 + 值类型（8 处 `.value.`） |
| `BufferingIndicator.dart` | 18 / 57 / 69 | `final VideoPlayerController controller`、`_bufferedAhead(VideoPlayerValue)` | 缓冲指示器整块绑定 |
| `VideoQualityHelper.dart` | 346 / 357 | `static Future<VideoPlayerController> buildController(...)` | **工厂返回具体类型** |

已经解耦干净、**不需要动**的：

- `InitialQualityPlan.dart` —— 纯函数，只产出 `url/label/height/isSource`，与播放器无关。
- `StreamSeekBar.dart` —— 吃 `double ms`，与播放器无关。
- `VideoQualityCache.dart` / `PlaybackHistory.dart` / `VideoFormats.dart` / `VideoPrefs.dart` —— 与播放器无关。

关键判断：**页面里有 22 + 8 处 `.value.`**。如果抽象层不保留「值对象 + 监听」的形态，这 30 处全要重写，风险和收益都不划算。所以抽象**必须模仿 `video_player` 的形状**，而不是另起一套（比如 Stream-based 或 cubit）。

---

## 2. 接口草案

### 2.1 值对象

```dart
/// 缓冲区间。与 video_player 的 DurationRange 语义对齐：
/// start/end 都是「绝对播放位置」，不是相对当前位置。
class PlayerBufferedRange {
  const PlayerBufferedRange(this.start, this.end);
  final Duration start;
  final Duration end;
}

class PlayerAudioTrack {
  const PlayerAudioTrack({required this.id, required this.label, this.language});
  final String id;
  final String label;      // 展示用，如「国语」「日语」
  final String? language;  // BCP-47，未知为 null
}

class PlayerSubtitleTrack {
  const PlayerSubtitleTrack({
    required this.id,
    required this.label,
    this.language,
    this.isExternal = false,
  });
  final String id;
  final String label;
  final String? language;
  /// true = 由 setSubtitleSource 挂上的外挂文件，false = 容器内嵌轨
  final bool isExternal;
}

class PlayerError {
  const PlayerError({required this.code, required this.message, this.detail});
  final int code;          // 归一化后的业务码，见 2.4
  final String message;    // 可直接展示给用户的中文
  final String? detail;    // 原始引擎文案，进日志/可复制弹窗
}

enum PlayerCapability {
  audioTracks,     // 可枚举/切换音轨
  embeddedSubtitle,// 容器内嵌字幕
  externalSubtitle,// 外挂 .srt/.vtt/.ass
  subtitleStyling, // ASS 定位/样式（libass 级）
  pip,             // 画中画
  background,      // 后台播放 + 媒体通知
  playbackSpeed,
  snapshot,        // 截图
}

/// 播放器状态快照。字段刻意与 VideoPlayerValue 一一对应，
/// 迁移时 `.value.isPlaying` 这类代码可以原样保留。
class PlayerValue {
  const PlayerValue({
    this.isInitialized = false,
    this.isPlaying = false,
    this.isBuffering = false,
    this.isCompleted = false,
    this.hasError = false,
    this.errorDescription,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffered = const <PlayerBufferedRange>[],
    this.size = Size.zero,
    this.volume = 1.0,
    this.playbackSpeed = 1.0,
    this.audioTracks = const <PlayerAudioTrack>[],
    this.activeAudioTrackId,
    this.subtitleTracks = const <PlayerSubtitleTrack>[],
    this.activeSubtitleTrackId,
  });

  final bool isInitialized;
  final bool isPlaying;
  final bool isBuffering;
  final bool isCompleted;
  final bool hasError;
  final String? errorDescription;
  final Duration position;
  final Duration duration;
  final List<PlayerBufferedRange> buffered;
  final Size size;
  final double volume;
  final double playbackSpeed;
  final List<PlayerAudioTrack> audioTracks;
  final String? activeAudioTrackId;
  final List<PlayerSubtitleTrack> subtitleTracks;
  final String? activeSubtitleTrackId;

  /// 与 VideoPlayerValue.aspectRatio 语义一致：未初始化或高为 0 时返回 1.0
  double get aspectRatio => size.height <= 0 ? 1.0 : size.width / size.height;

  PlayerValue copyWith({/* …逐字段… */}) => throw UnimplementedError();
}
```

### 2.2 播放源

```dart
class PlayerSource {
  const PlayerSource({
    required this.url,
    this.httpHeaders = const <String, String>{},
    this.externalSubtitles = const <SubtitleSource>[],
    this.startAt = Duration.zero,
    this.autoplay = true,
    this.mimeType,
  });

  /// 已解析好的播放地址（HLS playlist 或原画直链）
  final String url;

  /// HLS 档位要带 Authorization，原画签名直链不带 —— 沿用现有判断
  final Map<String, String> httpHeaders;

  /// 外挂字幕（可选）：srt/vtt/ass，可为网络 URL 或本地路径
  final List<SubtitleSource> externalSubtitles;

  /// 续播点
  final Duration startAt;
  final bool autoplay;

  /// 'application/x-mpegURL' 等，引擎需要时用于强制 demuxer
  final String? mimeType;
}

class SubtitleSource {
  const SubtitleSource({required this.uri, this.label, this.language});
  final String uri;        // http(s) 或 file://
  final String? label;     // 面板显示名
  final String? language;
}
```

### 2.3 控制器

```dart
/// 播放器统一契约。
///
/// 继承 ValueNotifier<PlayerValue> 是刻意的：
/// 页面里现存的 ValueListenableBuilder 与 `.value.xxx` 可以原样保留，
/// 迁移 diff 从「30 处重写」降到「改类型名」。
abstract class PlayerController extends ValueNotifier<PlayerValue> {
  PlayerController(super.value);

  // ---- 能力声明（UI 据此决定是否显示入口，而不是 try/catch）----
  Set<PlayerCapability> get capabilities;

  // ---- 生命周期 ----
  /// 创建后必须调用一次。失败时抛 [PlayerException]，由页面转成 VideoErrorView。
  Future<void> initialize(PlayerSource source);

  /// 幂等；重复调用无副作用
  @override
  Future<void> dispose();

  // ---- 传输控制 ----
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);

  // ---- 音量 / 倍速 ----
  Future<void> setVolume(double volume);           // 0.0 – 1.0
  Future<void> setPlaybackSpeed(double speed);     // 0.25 – 4.0

  // ---- 音轨 ----
  /// capabilities 不含 audioTracks 时抛 UnsupportedError
  Future<void> selectAudioTrack(String trackId);

  // ---- 字幕 ----
  /// 切换内嵌/外挂轨；传 null 关闭字幕
  Future<void> selectSubtitleTrack(String? trackId);

  /// 追加外挂字幕（运行中也可调用，如用户从文件列表挑一个 .srt）
  Future<void> addSubtitleSource(SubtitleSource source);

  // ---- 错误 ----
  /// 与 value.hasError 并存：value 用于建 UI，stream 用于打点/上报
  Stream<PlayerError> get errors;

  // ---- 渲染 ----
  /// 返回可放进 Stack 的画面 widget。
  /// video_player 适配器返回 VideoPlayer(controller)；
  /// Media3 适配器返回 PlatformView 宿主。
  /// 页面不得自己 new 任何播放器 widget。
  Widget buildVideoView({BoxFit fit = BoxFit.contain});

  // ---- 平台能力（可选，默认抛 UnsupportedError）----
  Future<bool> enterPip();       // capabilities 含 pip 才调用
  Future<void> setScreenOnWhilePlaying(bool value);
  Future<Uint8List?> snapshot(); // capabilities 含 snapshot 才调用
}
```

### 2.4 错误归一化（必须统一，否则换引擎等于换 bug）

`PlayerError.code` 只定义业务语义，页面按 code 决定文案与动作；原始引擎文案进 `detail`：

| code | 语义 | 页面行为 |
|---|---|---|
| 1000 | 网络不可达 / DNS | 「网络异常」+ 重试 |
| 1001 | HTTP 4xx（含 401 过期） | 先刷 token 重试一次，仍失败 → 「地址已失效」+ 重试 |
| 1002 | HTTP 5xx / 转码未就绪 | 「服务端暂时不可用」+ 重试 |
| 2000 | 容器/编码不支持 | 「格式不受支持」+ 引导「下载后播放」 |
| 2001 | 解码器初始化失败 | 同上，附 `detail` |
| 3000 | 播放中断（音频输出被抢占等） | 静默重试一次，再失败才提示 |
| 9999 | 未知 | 展示 `detail`（可复制） |

约束：**文案由页面决定，适配器只给 code + detail**。现在 `_describePlaybackError` 直接截断 `e.toString()` 的做法（`PreviewPage.dart:321`）保留在页面层，作为 9999 的兜底。

---

## 3. 适配器职责边界

```
页面 (PreviewPage / VideoFullscreenPage)
      │  只认 PlayerController / PlayerValue / PlayerError
      ▼
PlayerControllerFactory  ──读 flag──▶  具体适配器
      ├── VideoPlayerEngineAdapter   (现状，video_player)
      ├── Media3EngineAdapter        (ADR 方案 4)
      └── FvpEngineAdapter           (ADR 方案 3，桌面/兜底)
```

### 3.1 `VideoPlayerEngineAdapter`（第一步就要有）

**做**：
- 构造 `VideoPlayerController.networkUrl(uri, httpHeaders:)`，沿用现有「原画直链不带头 / HLS 档位带 Bearer」的判断；
- `initialize()` → `seekTo(startAt)` → `autoplay ? play() : pause()`，顺序与今天 `_setupVideo` 一致；
- `addListener` 把 `VideoPlayerValue` **逐字段映射**成 `PlayerValue`；
- 把 `value.errorDescription` 包成 `PlayerError(code: 9999, detail: …)`（先不细化，避免行为变化）；
- `buildVideoView()` 返回 `VideoPlayer(controller)`，并保留 `aspectRatio` 由调用方指定（见 4.2 的手势层约束）。

**不做**：字幕渲染、音轨 UI、PiP、会话/通知、画质决策、续播决策、自动下一集。

### 3.2 `Media3EngineAdapter`（步骤 3 才写）

**做**：
- 通过 Pigeon/EventChannel 调 Kotlin：`create(url, headers)`、`play/pause/seek/setVolume/setSpeed/selectAudio/selectSubtitle`、`prepare`；
- 把 `Player.Listener` 的 `onPlaybackStateChanged` / `onPlayerError(PlaybackException.errorCode)` / `onTracksChanged` 映射到 `PlayerValue` 与 `PlayerError.code`；
- `buildVideoView()` 返回 PlatformView（内部 `SurfaceView` + `SubtitleView` 可选）；
- `enterPip()` 实现走 Activity。

**不做**：任何业务判断。**特别是不许在原生层做画质选择**，画质仍然由 `InitialQualityPlan` + 服务端 `qualities` 决定。

### 3.3 边界铁律

1. **谁创建谁不释放**：这条现有约定（`VideoFullscreenPage` 通过 `onQualityChanged` 把新控制器交回预览页，只有回调为空时才自己 dispose）必须原样搬到抽象层。抽象层要在文档注释里写死，否则换引擎时最容易踩。
2. **切档 = 新建控制器 + 恢复位置 + 恢复播放态**：`PlayerControllerFactory.recreate(old, source)` 是唯一入口，内部做 `old.value.position / isPlaying` 的读取与 clamp，页面不再自己拼（现在这段逻辑在 `PreviewPage._setupVideo` 与 `VideoQualityHelper.buildController` 两处重复）。
3. **`buffered` 语义固定为绝对位置**，「已缓冲 N 秒」= `end - position`，任一适配器都不得改成相对值（这是历史 bug：曾显示「已缓冲 5048 秒」）。
4. **`isCompleted` 只在真正播完时为 true**，不得把「缓冲中」或「seek 到末尾」当成完成，否则自动下一集会误触发。

---

## 4. Feature flag 设计

### 4.1 存储

沿用 `SpUtils`（`shared_preferences`），新增 key：

```dart
class PlayerEnginePrefs {
  static const String key = 'video_engine';

  /// 可选值，按优先级从低到高
  static const String legacy  = 'legacy';   // video_player（默认）
  static const String media3  = 'media3';   // 直接接 Media3
  static const String fvp     = 'fvp';      // libmdk

  /// 默认值必须是 legacy：老用户升级后行为与升级前逐字节一致
  static Future<String> current() async {
    final v = await SpUtils.getString(key, legacy);
    return const {legacy, media3, fvp}.contains(v) ? v : legacy;
  }

  static Future<void> set(String engine) => SpUtils.setString(key, engine);
}
```

### 4.2 生效点（只有一个）

```dart
class PlayerControllerFactory {
  static String? _cached;              // 进程内缓存，避免每次建控制器都读 SP
  static Future<String> _engine() async => _cached ??= await PlayerEnginePrefs.current();

  static Future<PlayerController> create(PlayerSource source) async {
    final engine = await _engine();
    switch (engine) {
      case PlayerEnginePrefs.media3:
        if (Platform.isAndroid) return Media3EngineAdapter.create(source);
        break;                        // 非 Android 直接落到 legacy，不做平台判断散播
      case PlayerEnginePrefs.fvp:
        return FvpEngineAdapter.create(source);
    }
    return VideoPlayerEngineAdapter.create(source);
  }
}
```

约束：
- **页面不读 flag**。`PreviewPage` / `VideoFullscreenPage` 里不允许出现 `PlayerEnginePrefs`，否则灰度就变成了 if-else 地狱。
- flag 变更后**下一次建控制器才生效**，不热切当前播放（热切会丢位置，且两套 Surface 无法无缝交接）。设置页改完提示「重新打开视频后生效」。
- 灰度可以先按 URI hash 或账号，但**本期不做**，只做开关。

### 4.3 回退路径（必须可证明「完全一致」）

flag = `legacy` 时：

1. 走的还是 `VideoPlayerController`，`buildVideoView()` 返回的 `VideoPlayer` widget 与今天完全相同；
2. `initialize` 的调用顺序与 `_setupVideo` 现状一致（先 `initialize` 再 `seekTo` 再 `play`）；
3. `PlayerValue` 逐字段来自 `VideoPlayerValue`，`buffered` 保持绝对位置；
4. 错误文案仍是 `errorDescription` 原文（code 9999 直通）；
5. `[video] open request=1 label=… source=…` 这行证据日志位置不变、次数不变（一次打开只有一次）。

验收方式：同一台机器、同一片源，分别用改前 APK 与「抽象层 + flag=legacy」APK 跑同一份回归脚本，比对
`open request` 次数、起播耗时分位、`qualities` 请求次数、续播提示、自动下一集倒计时、缓冲「余量」数值曲线。

---

## 5. 迁移前必须先收敛的点（按优先级）

| # | 位置 | 现状 | 收敛动作 |
|---|---|---|---|
| 1 | `PreviewPage.dart:244` | 页面内联 `VideoPlayerController.networkUrl(...)` | 移到工厂，页面只拿 `PlayerSource` |
| 2 | `VideoQualityHelper.dart:346` | `buildController` 返回具体类型 | 改成 `Future<PlayerController>`，或直接并入工厂的 `recreate` |
| 3 | `PreviewPage.dart:293` | `_bitrateOfSource(VideoPlayerController)` | 参数改 `PlayerController`（只用到 `value.duration`） |
| 4 | `PreviewPage.dart:1038` | `aspectRatio: c.value.aspectRatio` | 由 `buildVideoView()` 内部处理，或由页面传 `fit` |
| 5 | `PreviewPage.dart:1124`、`VideoFullscreenPage.dart:475/507` | 控件方法签名带具体类型/值类型 | 签名换成 `PlayerController` / `PlayerValue` |
| 6 | `PreviewPage.dart:1138`、`VideoFullscreenPage.dart` 8 处 | `ValueListenableBuilder<VideoPlayerValue>` | 换 `PlayerValue`（机械替换） |
| 7 | `BufferingIndicator.dart:18/57/69` | 整块绑定 `VideoPlayerController` | 改为 `PlayerController` + `_bufferedAhead(PlayerValue)` |
| 8 | `VideoFullscreenPage.dart:44` | `onQualityChanged(VideoPlayerController, String)` | 改 `PlayerController`，并在文档注释里写死「谁创建谁不释放」 |
| 9 | `PreviewPage.dart:1400/1402` | `setVolume` 直调 | 不变（抽象已含同名方法） |
| 10 | 全局 | `import 'package:video_player/video_player.dart'` 出现在 4 个 UI 文件 | 只有 `VideoPlayerEngineAdapter` 允许 import `video_player`；其余文件禁止（可用一条 grep 断言进 CI） |

建议加一条脚本化约束（对应 `script-enforced-conventions` 的做法）：

```bash
# 除适配器外，UI 层不得直接依赖 video_player
! grep -rl "package:video_player/video_player.dart" lib/page/preview \
    --exclude=VideoPlayerEngineAdapter.dart
```

---

## 6. 不建议抽象的部分（避免过度设计）

- **不抽象控件**：播放条、手势层、自动下一集倒计时都留在页面里。它们只依赖 `PlayerValue`，天然可分引擎复用。
- **不抽象画质**：`VideoQualityHelper` / `InitialQualityPlan` / `VideoQualityCache` 与引擎无关，保持原样。
- **不抽象缓冲速度估算**：`BufferingIndicator` 的「码率 × 缓冲增长」算法是 `video_player` 不暴露字节数的妥协；Media3 适配器将来若能拿到 `LoadedBytes`，应在**适配器内部**把它折算进 `PlayerValue`，而不是改 UI。
- **不做多实例**：一个页面一个控制器，跨页靠 `onQualityChanged` 交接。多实例会立刻踩到「两个 Surface 抢音频焦点」。

---

## 7. 落地顺序与验收

| 步 | 产出 | 验收 |
|---|---|---|
| A | `PlayerValue` / `PlayerSource` / `PlayerController` / `PlayerError` / `PlayerControllerFactory` / `VideoPlayerEngineAdapter` | `flutter test` 通过；纯 Dart 层可单测 `PlayerValue.copyWith`、错误映射、`recreate` 的 clamp 行为 |
| B | 10 个收敛点改造（第 5 节表格） | 真机回归与基线一致；CI 的 grep 断言通过 |
| C | 字幕：`addSubtitleSource` 在 `VideoPlayerEngineAdapter` 里先用 Dart 解析 + Flutter 文本渲染（`capabilities` 只报 `externalSubtitle`，不报 `subtitleStyling`） | 外挂 .srt 能显示、能关、字号可控 |
| D | `Media3EngineAdapter` + flag | flag 开：起播/续播/切档/自动下一集/错误兜底/缓冲余量 全部复现；PiP 与后台通知可用 |

每步一个独立提交，A/B 两步必须能在**不改 `pubspec.yaml`** 的前提下完成（只用现有 `video_player`）。

---

## 8. 待确认（需要版本负责人拍板）

1. **P1 的验收里是否包含「Windows/Linux 能播视频」**？包含 → 选 fvp 优先（ADR 方案 3），抽象层不变，只是第 D 步换成 `FvpEngineAdapter`。
2. **ASS 特效字幕是否是硬需求**？是 → 需要 libmpv/fvp 级渲染，Media3 做不到（无 libass）。
3. **是否接受自维护 800–1200 行 Kotlin**？不接受 → 退回 fvp（代价：+20 MB 包体、核心闭源、构建依赖 SourceForge nightly，本机当前拉不下来）。
