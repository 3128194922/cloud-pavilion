import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import 'package:cloudpavilion/page/preview/VideoQualityHelper.dart';
import 'package:cloudpavilion/page/preview/StreamSeekBar.dart';
import 'package:cloudpavilion/page/preview/BufferingIndicator.dart';
import 'package:cloudpavilion/page/preview/VideoCaptionOverlay.dart';
import 'package:cloudpavilion/page/preview/VideoSubtitleLoader.dart';
import 'package:cloudpavilion/page/preview/VideoTrackHelper.dart';
import 'package:cloudpavilion/page/preview/VideoTrackMenus.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/TokenManager.dart';

/// 视频全屏播放页。
///
/// 能力：
/// - 进入即沉浸式（隐藏状态栏 / 导航栏），支持横竖屏自由旋转；
/// - 右上角旋转按钮在「横屏 ↔ 竖屏」之间切换；
/// - 进度条可锁定：锁定后所有控件隐藏，仅留一个锁图标，
///   点击画面不再唤出控件，避免误触拖动进度；
/// - 控件 3 秒无操作自动隐藏，暂停时常驻显示；
/// - 支持 ±10 秒快进快退。
class VideoFullscreenPage extends StatefulWidget {
  const VideoFullscreenPage({
    super.key,
    required this.controller,
    required this.title,
    this.uri,
    this.initialQualityLabel = '原画',
    this.bitrateBps = 0,
    this.qualities = const {},
    this.subtitleTracks = const [],
    this.audioTracks = const [],
    this.initialSubtitleTrack,
    this.initialCaptionFile,
    this.initialAudioTrack,
    this.currentQualityUrl,
    this.currentPlaybackUrl,
    this.onTracksLoaded,
    this.onSubtitleChanged,
    this.onAudioChanged,
    this.onQualityChanged,
  });

  final VideoPlayerController controller;
  final String title;

  /// 视频文件 URI（云端路径），用于查询 / 切换画质
  final String? uri;

  /// 进入全屏时正在使用的画质标签
  final String initialQualityLabel;

  /// 当前播放流的平均码率（字节/秒），用于缓冲速度换算
  final double bitrateBps;

  final Map<String, dynamic> qualities;
  final List<VideoSubtitleTrack> subtitleTracks;
  final List<PlaybackAudioTrack> audioTracks;
  final VideoSubtitleTrack? initialSubtitleTrack;
  final WebVTTCaptionFile? initialCaptionFile;
  final PlaybackAudioTrack? initialAudioTrack;
  final String? currentQualityUrl;
  final String? currentPlaybackUrl;

  final void Function(Map<String, dynamic> qualities)? onTracksLoaded;
  final void Function(
    VideoSubtitleTrack? track,
    WebVTTCaptionFile? file,
  )? onSubtitleChanged;
  final void Function(
    VideoPlayerController controller,
    PlaybackAudioTrack track,
    String playbackUrl,
  )? onAudioChanged;

  /// 在全屏页切换画质后回调，把新控制器交回预览页
  final void Function(
    VideoPlayerController controller,
    String label,
    String qualityUrl,
  )? onQualityChanged;

  @override
  State<VideoFullscreenPage> createState() => _VideoFullscreenPageState();
}

class _VideoFullscreenPageState extends State<VideoFullscreenPage> {
  bool _controlsVisible = true;
  bool _locked = false;
  Timer? _hideTimer;
  double? _dragValue;

  /// 双击快进 / 快退后的短暂提示（如「15 秒 »」）
  String? _seekHint;
  Timer? _hintTimer;

  /// 画质切换后由本页接管的新控制器
  VideoPlayerController? _swapped;
  late String _qualityLabel = widget.initialQualityLabel;
  late double _bitrateBps = widget.bitrateBps;
  late Map<String, dynamic> _qualities = widget.qualities;
  late List<VideoSubtitleTrack> _subtitleTracks = widget.subtitleTracks;
  late List<PlaybackAudioTrack> _audioTracks = widget.audioTracks;
  late VideoSubtitleTrack? _selectedSubtitleTrack = widget.initialSubtitleTrack;
  late WebVTTCaptionFile? _selectedCaptionFile = widget.initialCaptionFile;
  late PlaybackAudioTrack? _selectedAudioTrack = widget.initialAudioTrack;
  late String? _qualityStreamUrl = widget.currentQualityUrl;
  late String? _playbackStreamUrl = widget.currentPlaybackUrl;

  // 惰性分片：playlist 自带完整时长，播放器 duration 即真实总长

  VideoPlayerController get _c => _swapped ?? widget.controller;

  @override
  void initState() {
    super.initState();
    // 全屏：四向旋转 + 沉浸
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _c.addListener(_onPlayerChanged);
    _scheduleHide();
    if (_qualities.isEmpty) unawaited(_loadTracksIfNeeded());
    // 预览页通常已经传入缓存清单；仅在全屏先于后台清单完成时补拉，
    // VideoQualityCache 会合并同一文件的并发请求。
  }

  Future<void> _loadTracksIfNeeded() async {
    final uri = widget.uri;
    if (uri == null || uri.isEmpty) return;
    final result = await VideoQualityHelper.load(uri);
    if (!mounted || result.data.isEmpty) return;
    final catalog = VideoTrackCatalog.fromQualities(result.data);
    setState(() {
      _qualities = result.data;
      _subtitleTracks = catalog.subtitles;
      _audioTracks = catalog.audio;
      _selectedAudioTrack ??= catalog.defaultAudio();
    });
    widget.onTracksLoaded?.call(result.data);
    if (_selectedSubtitleTrack != null) return;

    final site = await SpUtils.getString('CurrentBaseUrl');
    final trackId = await VideoTrackPrefs.subtitleTrackId(site: site, uri: uri);
    final track = catalog.subtitleById(trackId);
    if (track == null) return;
    try {
      final file = await VideoSubtitleLoader.load(track.url);
      if (!mounted || _selectedSubtitleTrack != null) return;
      final controller = _c;
      await controller.setClosedCaptionFile(
        Future<ClosedCaptionFile>.value(file),
      );
      if (!mounted || !identical(_c, controller)) return;
      setState(() {
        _selectedSubtitleTrack = track;
        _selectedCaptionFile = file;
      });
      widget.onSubtitleChanged?.call(track, file);
    } catch (_) {}
  }

  /// 全屏页内切换画质
  Future<void> _openQualitySheet() async {
    final uri = widget.uri;
    if (uri == null || uri.isEmpty) return;
    var data = _qualities;
    var error = '';
    if (data.isEmpty) {
      final result = await VideoQualityHelper.load(uri);
      if (!mounted) return;
      data = result.data;
      error = result.errorText;
      if (data.isNotEmpty) {
        final catalog = VideoTrackCatalog.fromQualities(data);
        setState(() {
          _qualities = data;
          _subtitleTracks = catalog.subtitles;
          _audioTracks = catalog.audio;
          _selectedAudioTrack ??= catalog.defaultAudio();
        });
        widget.onTracksLoaded?.call(data);
      }
    }
    if (!mounted) return;
    if (data.isEmpty) {
      await VideoQualityHelper.showError(context, error);
      return;
    }
    final picked = await VideoQualityHelper.pick(
      context,
      data,
      currentLabel: _qualityLabel,
    );
    if (picked == null || !mounted) return;
    if (picked['disabled'] == true) return;
    final label = picked['label']?.toString() ?? '';
    if (label == _qualityLabel) return;

    final position = _c.value.position;
    final playing = _c.value.isPlaying;
    final duration = _c.value.duration;

    try {
      final ready = await VideoQualityHelper.ensureReady(context, uri, picked);
      final url = ready?['url']?.toString() ?? '';
      if (url.isEmpty) throw Exception('没有拿到播放地址');

      final next = await VideoQualityHelper.buildController(
        url,
        position: position,
        play: playing,
        clampTo: duration,
        closedCaptionFile: _selectedCaptionFile == null
            ? null
            : Future<ClosedCaptionFile>.value(_selectedCaptionFile!),
      );
      if (!mounted) {
        await next.dispose();
        return;
      }

      final previous = _c;
      previous.removeListener(_onPlayerChanged);
      next.addListener(_onPlayerChanged);
      final h = (ready?['height'] as num?)?.toInt() ?? 0;
      setState(() {
        _swapped = next;
        _qualityLabel =
            ready?['label']?.toString() ?? picked['label']?.toString() ?? '原画';
        _qualityStreamUrl = url;
        _playbackStreamUrl = url;
        _selectedAudioTrack =
            VideoTrackCatalog.fromQualities(_qualities).defaultAudio();
        // 服务端给了 bandwidth 就优先用
        _bitrateBps = VideoQualityHelper.bytesPerSecondOf(ready, h);
      });
      // 旧控制器由预览页统一回收
      widget.onQualityChanged?.call(next, _qualityLabel, url);
      _showHint('已切到 $_qualityLabel');
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('切换画质失败：$e')),
        );
      }
    }
  }

  Future<void> _openSubtitleMenu() async {
    final controller = _c;
    if (!controller.value.isInitialized || _subtitleTracks.isEmpty) return;
    final picked = await VideoTrackMenus.pickSubtitle(
      context,
      tracks: _subtitleTracks,
      selectedTrackId: _selectedSubtitleTrack?.id,
    );
    if (picked == null || !mounted) return;

    if (picked.close) {
      await controller.setClosedCaptionFile(null);
      if (!mounted || !identical(_c, controller)) return;
      final uri = widget.uri;
      if (uri != null && uri.isNotEmpty) {
        final site = await SpUtils.getString('CurrentBaseUrl');
        await VideoTrackPrefs.clearSubtitleTrackId(site: site, uri: uri);
      }
      if (!mounted || !identical(_c, controller)) return;
      setState(() {
        _selectedSubtitleTrack = null;
        _selectedCaptionFile = null;
      });
      widget.onSubtitleChanged?.call(null, null);
      return;
    }

    final track = picked.track!;
    if (track.id == _selectedSubtitleTrack?.id) return;
    try {
      final file = await VideoSubtitleLoader.load(track.url);
      if (!mounted || !identical(_c, controller)) return;
      await controller.setClosedCaptionFile(
        Future<ClosedCaptionFile>.value(file),
      );
      if (!mounted || !identical(_c, controller)) return;
      final uri = widget.uri;
      if (uri != null && uri.isNotEmpty) {
        final site = await SpUtils.getString('CurrentBaseUrl');
        await VideoTrackPrefs.setSubtitleTrackId(
          site: site,
          uri: uri,
          trackId: track.id,
        );
      }
      if (!mounted || !identical(_c, controller)) return;
      setState(() {
        _selectedSubtitleTrack = track;
        _selectedCaptionFile = file;
      });
      widget.onSubtitleChanged?.call(track, file);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('字幕加载失败，请稍后重试')),
      );
    }
  }

  Future<void> _openAudioMenu() async {
    if (!VideoTrackHelper.shouldShowAudioMenu(_audioTracks)) return;
    final picked = await VideoTrackMenus.pickAudio(
      context,
      tracks: _audioTracks,
      selectedTrackId: _selectedAudioTrack?.id,
    );
    if (picked == null || !mounted) return;
    if (picked.id == _selectedAudioTrack?.id) return;
    await _switchAudio(picked);
  }

  Future<void> _switchAudio(PlaybackAudioTrack track) async {
    final previous = _c;
    if (!previous.value.isInitialized) return;
    final url = track.url.isNotEmpty
        ? track.url
        : (_qualityStreamUrl ?? _playbackStreamUrl ?? '');
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该音轨没有可用播放地址')),
      );
      return;
    }

    try {
      final next = await VideoQualityHelper.buildController(
        url,
        position: previous.value.position,
        play: previous.value.isPlaying,
        clampTo: previous.value.duration,
        closedCaptionFile: _selectedCaptionFile == null
            ? null
            : Future<ClosedCaptionFile>.value(_selectedCaptionFile!),
        httpHeaders: await _authHeadersForUrl(url),
      );
      if (!mounted || !identical(_c, previous)) {
        await next.dispose();
        return;
      }
      previous.removeListener(_onPlayerChanged);
      next.addListener(_onPlayerChanged);
      setState(() {
        _swapped = next;
        _playbackStreamUrl = url;
        _selectedAudioTrack = track;
      });
      widget.onAudioChanged?.call(next, track, url);
      _showHint('已切换到 ${track.name}');
      _scheduleHide();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('切换音轨失败，请稍后重试')),
      );
    }
  }

  Future<Map<String, String>> _authHeadersForUrl(String url) async {
    try {
      final base = Uri.parse(await SpUtils.getString('CurrentBaseUrl'));
      final target = Uri.parse(url);
      if (base.scheme == target.scheme &&
          base.host == target.host &&
          base.port == target.port) {
        final token = await TokenManager.getAccessToken();
        if (token.isNotEmpty) {
          return {'Authorization': 'Bearer $token'};
        }
      }
    } catch (_) {}
    return const {};
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hintTimer?.cancel();
    _c.removeListener(_onPlayerChanged);
    // 若本页自己创建且没有交回预览页，才由本页释放
    if (_swapped != null &&
        _swapped != widget.controller &&
        widget.onQualityChanged == null) {
      _swapped!.dispose();
    }
    // 退出全屏统一恢复竖屏（业务页面保持竖屏布局）
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _onPlayerChanged() {
    if (mounted) setState(() {});
  }

  /// 播放中 3 秒后自动隐藏控件；暂停或锁定时不隐藏
  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_locked || !_c.value.isPlaying) return;
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && !_locked && _c.value.isPlaying) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    if (_locked) return; // 锁定后点击画面不再唤出控件
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  void _toggleLock() {
    setState(() {
      _locked = !_locked;
      // 锁定时收起所有控件；解锁时立即显示
      _controlsVisible = !_locked;
    });
    if (_locked) {
      _hideTimer?.cancel();
    } else {
      _scheduleHide();
    }
  }

  void _togglePlay() {
    if (_c.value.isPlaying) {
      _c.pause();
    } else {
      _c.play();
    }
    _scheduleHide();
  }

  void _seekBy(int seconds, {bool withHint = true}) {
    final target = _c.value.position + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > _c.value.duration ? _c.value.duration : target);
    _c.seekTo(clamped);
    if (withHint) _showSeekHint(seconds);
    _scheduleHide();
  }

  /// 双击左右半屏后的轻量提示，700ms 自动消失
  void _showSeekHint(int seconds) {
    _showHint(seconds < 0 ? '« 15 秒' : '15 秒 »');
  }

  /// 通用轻量提示（画质切换等）
  void _showHint(String text) {
    _hintTimer?.cancel();
    setState(() => _seekHint = text);
    _hintTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _seekHint = null);
    });
  }

  /// 横竖屏切换：当前横屏则锁竖屏，反之锁横屏
  void _toggleOrientation() {
    final landscape =
        MediaQuery.of(context).orientation == Orientation.landscape;
    SystemChrome.setPreferredOrientations(landscape
        ? const [DeviceOrientation.portraitUp]
        : const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight
          ]);
    _scheduleHide();
  }

  Future<void> _exit() async {
    _hideTimer?.cancel();
    // 先恢复竖屏再出栈，避免返回时预览页短暂横屏
    await SystemChrome.setPreferredOrientations(
        const [DeviceOrientation.portraitUp]);
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    if (mounted) Navigator.of(context).pop();
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '${two(h)}:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  @override
  Widget build(BuildContext context) {
    final value = _c.value;
    final maxMs = value.duration.inMilliseconds > 0
        ? value.duration.inMilliseconds.toDouble()
        : 1.0;
    final availMs = value.duration.inMilliseconds;
    final curMs = (_dragValue ?? value.position.inMilliseconds.toDouble())
        .clamp(0.0, maxMs);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          children: [
            // 视频画面
            Positioned.fill(
              child: Center(
                child: AspectRatio(
                  aspectRatio: value.isInitialized && value.aspectRatio > 0
                      ? value.aspectRatio
                      : 16 / 9,
                  child: VideoPlayer(_c),
                ),
              ),
            ),

            VideoCaptionOverlay(
              controller: _c,
              bottom: _controlsVisible ? 76 : 24,
              horizontalPadding: 32,
            ),

            // 缓冲 / 卡顿时在画面中心显示下载速度
            Positioned.fill(
              child: BufferingIndicator(
                controller: _c,
                bytesPerSecond: _bitrateBps,
              ),
            ),

            // 手势层：单击切换控件显隐；左半屏双击快退 15s，右半屏双击快进 15s
            Positioned.fill(
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleControls,
                      onDoubleTap: () => _seekBy(-15),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleControls,
                      onDoubleTap: () => _seekBy(15),
                    ),
                  ),
                ],
              ),
            ),

            // 双击快进 / 快退提示
            if (_seekHint != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 10),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: Text(
                        _seekHint!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // 锁定时仅保留解锁按钮
            if (_locked)
              Positioned(
                left: 16,
                bottom: 24,
                child: _roundButton(
                  icon: Icons.lock_outline,
                  onTap: _toggleLock,
                  tooltip: '解锁控制',
                ),
              )
            else if (_controlsVisible) ...[
              _buildTopBar(),
              _buildCenterButtons(value),
              _buildProgressBar(curMs, maxMs, availMs.toDouble(), value),
            ],

            // 播放出错：明确提示（否则用户只能对着黑屏转圈）
            if (value.hasError)
              Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 18, vertical: 12),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '播放出错：${value.errorDescription ?? '未知错误'}\n请退出全屏后重试或下载观看',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white, fontSize: 13, height: 1.5),
                      ),
                    ),
                  ),
                ),
              ),

            // 加载中提示（出错时不再转圈）
            if (!value.hasError && (!value.isInitialized || value.isBuffering))
              const Positioned.fill(
                child: IgnorePointer(
                  child: Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        padding: EdgeInsets.only(
          top: MediaQuery.of(context).padding.top + 4,
          left: 4,
          right: 4,
          bottom: 8,
        ),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black54, Colors.transparent],
          ),
        ),
        child: Row(
          children: [
            _roundButton(icon: Icons.close, onTap: _exit, tooltip: '退出全屏'),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (widget.uri != null && widget.uri!.isNotEmpty)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _openQualitySheet,
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    _qualityLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            if (_subtitleTracks.isNotEmpty)
              _roundButton(
                icon: _selectedSubtitleTrack == null
                    ? Icons.subtitles_off_outlined
                    : Icons.subtitles,
                onTap: _openSubtitleMenu,
                tooltip: '字幕',
              ),
            if (VideoTrackHelper.shouldShowAudioMenu(_audioTracks))
              _roundButton(
                icon: Icons.audiotrack,
                onTap: _openAudioMenu,
                tooltip: '音轨',
              ),
            _roundButton(
              icon: Icons.screen_rotation,
              onTap: _toggleOrientation,
              tooltip: '旋转屏幕',
            ),
            _roundButton(
              icon: Icons.lock_open,
              onTap: _toggleLock,
              tooltip: '锁定进度条',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCenterButtons(VideoPlayerValue value) {
    // 不用 IgnorePointer：中间按钮需要可点；Center 空白区域本身不拦截点击，
    // 仍能穿透给底层画面做「点击切换控件」
    return Positioned.fill(
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _bigButton(
              icon: Icons.replay_10,
              onTap: () => _seekBy(-10),
              size: 30,
            ),
            const SizedBox(width: 36),
            _bigButton(
              icon: value.isPlaying ? Icons.pause : Icons.play_arrow,
              onTap: _togglePlay,
              size: 46,
            ),
            const SizedBox(width: 36),
            _bigButton(
              icon: Icons.forward_10,
              onTap: () => _seekBy(10),
              size: 30,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgressBar(
      double curMs, double totalMs, double availMs, VideoPlayerValue value) {
    // 惰性分片 playlist 自带完整时长，进度条与缓存区间都取自播放器
    final maxMs = value.duration.inMilliseconds > 0
        ? value.duration.inMilliseconds.toDouble()
        : 1.0;
    final avail = value.duration.inMilliseconds.toDouble();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.only(
          left: 12,
          right: 12,
          top: 16,
          bottom: MediaQuery.of(context).padding.bottom + 8,
        ),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Colors.black87, Colors.transparent],
          ),
        ),
        child: Row(
          children: [
            Text(
              _fmt(value.position),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
            Expanded(
              child: StreamSeekBar(
                positionMs: curMs,
                totalMs: maxMs,
                availableMs: avail,
                onChanged: (v) {
                  // 拖动期间暂停自动隐藏，避免拖到一半控件消失
                  _hideTimer?.cancel();
                  setState(() => _dragValue = v);
                },
                onChangeEnd: (v) {
                  // 惰性分片服务端没有「已转区间」限制，任意位置都能即时转
                  _c.seekTo(Duration(milliseconds: v.round()));
                  setState(() => _dragValue = null);
                  _scheduleHide();
                },
              ),
            ),
            Text(
              _fmt(value.duration),
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _roundButton({
    required IconData icon,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    final button = Material(
      color: Colors.black.withValues(alpha: 0.35),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, color: Colors.white, size: 20),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip, child: button);
  }

  Widget _bigButton({
    required IconData icon,
    required VoidCallback onTap,
    required double size,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: size + 24,
        height: size + 24,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.35),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: size),
      ),
    );
  }
}
