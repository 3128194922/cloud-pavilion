import 'dart:ui' show ImageFilter;
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/api/ShareApi.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/config/AppWidgets.dart';
import 'package:cloudpavilion/model/FileItemModel.dart';
import 'package:cloudpavilion/page/tools/ShareSheet.dart';
import 'package:cloudpavilion/util/DownloadManager.dart';
import 'package:cloudpavilion/util/ErrorText.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/TokenManager.dart';
import 'package:cloudpavilion/util/unlockDelete.dart';
import 'package:cloudpavilion/util/VideoPrefs.dart';
import 'package:cloudpavilion/util/VideoFormats.dart';
import 'package:cloudpavilion/util/PlaybackHistory.dart';
import 'package:cloudpavilion/util/VideoQualityCache.dart';
import 'package:cloudpavilion/page/preview/InitialQualityPlan.dart';
import 'package:cloudpavilion/page/preview/VideoFullscreenPage.dart';
import 'package:cloudpavilion/page/preview/VideoQualityHelper.dart';
import 'package:cloudpavilion/page/preview/VideoErrorView.dart';
import 'package:cloudpavilion/page/preview/BufferingIndicator.dart';
import 'package:cloudpavilion/page/preview/StreamSeekBar.dart';
import 'package:cloudpavilion/page/preview/VideoCaptionOverlay.dart';
import 'package:cloudpavilion/page/preview/VideoSubtitleLoader.dart';
import 'package:cloudpavilion/page/preview/VideoTrackHelper.dart';
import 'package:cloudpavilion/page/preview/VideoTrackMenus.dart';
import 'package:video_player/video_player.dart';

/// 文件在线预览页（图片 / 视频 / 文本；音频由 AudioPlayerPage 处理）
/// 支持：同目录左右滑动切换、图片沉浸式单击收起/恢复控制栏、底部快捷操作栏
class PreviewPage extends StatefulWidget {
  final String fileUri;
  final String fileName;

  /// 同目录可预览文件列表（为空则单文件预览，无滑动切换）
  final List<FileItemModel>? siblings;

  /// 当前文件在 siblings 中的位置
  final int initialIndex;

  const PreviewPage({
    super.key,
    required this.fileUri,
    required this.fileName,
    this.siblings,
    this.initialIndex = 0,
  });

  @override
  State<PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<PreviewPage> {
  late List<FileItemModel> _items;
  late int _index;
  late PageController _pageController;
  VideoPlayerController? _videoController;
  final TextEditingController _editController = TextEditingController();
  final Map<String, Future<String>> _urls = {};

  // ---------------- 视频播放状态 ----------------

  /// 播放器代际号：切文件 / 重试时自增，异步回调发现代际不符就丢弃
  int _videoSession = 0;

  /// 当前控制器对应的文件 URI（切页后 [_current] 已变，进度保存必须用它）
  String? _controllerUri;

  /// 播放失败原因（初始化失败或运行中 hasError），非空时显示错误页
  String? _videoError;

  /// 原画解不了时（10bit/HEVC10 等）自动降级到转码档，只尝试一次
  bool _tierFallbackTried = false;
  String? _pendingFallbackLabel;

  /// 画质清单获取失败原因（不影响播放，只影响面板提示）
  String _qualityError = '';

  /// 本次打开时拉到的画质清单（面板直接复用，不再二次请求）
  Map<String, dynamic> _qualities = const {};

  /// qualities 中的字幕 / 音轨列表，以及当前选择
  VideoTrackCatalog _trackCatalog = const VideoTrackCatalog();
  VideoSubtitleTrack? _selectedSubtitleTrack;
  WebVTTCaptionFile? _selectedCaptionFile;
  PlaybackAudioTrack? _selectedAudioTrack;

  /// 最近一次选中的画质流与当前实际播放流（音轨可能替换后者）
  String? _qualityStreamUrl;
  String? _playbackStreamUrl;

  /// 默认画质切档前的提示文案（续播）
  String? _resumeHint;

  /// 进度落盘定时器
  Timer? _historyTimer;
  bool _wasPlaying = false;
  bool _completedHandled = false;

  /// 自动下一集倒计时（秒）
  static const int _autoNextSeconds = 5;
  int? _autoNextIndex;
  String? _autoNextName;
  int _autoNextLeft = 0;
  Timer? _autoNextTimer;

  /// 已预取「默认画质地址」的下一集，切过去时不再重复决策/请求
  final Map<String, InitialQualityPlan> _preloaded = {};

  bool _editing = false;
  bool _editLoading = false;
  bool _immersive = false;

  /// Markdown 编辑器布局：0=左/上编辑 + 右/下实时预览，1=纯编辑，2=纯预览
  static const int _mdSplit = 0;
  static const int _mdEditOnly = 1;
  static const int _mdPreviewOnly = 2;
  int _mdMode = _mdSplit;
  Timer? _mdRenderDebounce;

  /// 视频控制条拖拽中的临时进度（毫秒），松手后 seek 并清空
  double? _dragValue;

  /// 视频音量静音切换前记住的原音量
  double _lastVolume = 1.0;

  /// 是否有修改（重命名 / 删除），返回列表时通知刷新
  bool _changed = false;

  /// 文本阅读设置（字号 / 行距）
  double _fontSize = 16;
  double _lineHeight = 1.7;

  static const _imageExts = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'];

  static const _textExts = [
    'txt',
    'md',
    'json',
    'js',
    'css',
    'html',
    'xml',
    'yaml',
    'yml',
    'log',
    'csv',
    'conf',
    'ini',
    'sh',
    'java',
    'py',
    'go',
    'c',
    'cpp',
    'h',
    'dart',
    'php',
    'rb',
  ];

  FileItemModel get _current => _items[_index];
  String get _ext => _current.name.split('.').last.toLowerCase();
  bool get _isMarkdown => _ext == 'md' || _ext == 'markdown';
  bool get _isImage => _imageExts.contains(_ext);
  bool get _isVideo => VideoFormats.isVideo(_current.name);
  bool get _hasSiblings => _items.length > 1;

  /// 获取文件预览地址（带缓存）
  Future<String> _urlOf(String path) => _urls.putIfAbsent(
      path, () => FileApi.getDownloadUrl(path, download: false));

  @override
  void initState() {
    super.initState();
    if (widget.siblings != null && widget.siblings!.isNotEmpty) {
      _items = List.of(widget.siblings!);
      _index = widget.initialIndex.clamp(0, _items.length - 1);
    } else {
      _items = [
        FileItemModel(
            type: 0,
            id: '',
            name: widget.fileName,
            size: 0,
            path: widget.fileUri)
      ];
      _index = 0;
    }
    _pageController = PageController(initialPage: _index);
    _editController.addListener(_onMdChanged);
    _setupVideo();
  }

  @override
  void dispose() {
    _mdRenderDebounce?.cancel();
    _editController.removeListener(_onMdChanged);
    _historyTimer?.cancel();
    _autoNextTimer?.cancel();
    _saveHistory(); // 退出页面保存进度（异步落盘，不阻塞销毁）
    _disposeVideo();
    _editController.dispose();
    _pageController.dispose();
    super.dispose();
  }

  /// Markdown 实时预览：输入后 120ms 合并刷新，避免每个字符重建整页
  void _onMdChanged() {
    if (!_editing || !_isMarkdown) return;
    _mdRenderDebounce?.cancel();
    _mdRenderDebounce = Timer(const Duration(milliseconds: 120), () {
      if (mounted && _editing && _isMarkdown) setState(() {});
    });
  }

  /// 为当前文件初始化视频播放器（切换文件时重建）。
  ///
  /// **只创建一次控制器**：先决定目标档位（默认画质 → 不可用回落原画），
  /// 拿到地址后才 initialize。旧实现「先按原画 play() 再异步切档」，
  /// 会让默认 720p 的用户白拉一路原画流。
  Future<void> _setupVideo() async {
    final session = ++_videoSession;
    _saveHistory(); // 切走前先记住上一段的进度（此时 _controllerUri 仍是旧文件）
    _historyTimer?.cancel();
    _cancelAutoNext(notify: false);
    _disposeVideo();
    _dragValue = null;
    _qualityLabel = '原画';
    _resumeHint = null;
    _qualities = const {};
    _trackCatalog = const VideoTrackCatalog();
    _selectedSubtitleTrack = null;
    _selectedCaptionFile = null;
    _selectedAudioTrack = null;
    _qualityStreamUrl = null;
    _playbackStreamUrl = null;
    _qualityError = '';
    _videoError = null;
    _bitrateBps = 0;
    // 兜底重放时不要清零，否则降级再失败会无限重试
    if (_pendingFallbackLabel == null) _tierFallbackTried = false;
    if (!_isVideo) {
      if (mounted) setState(() {});
      return;
    }

    final item = _current;
    final uri = item.path;
    if (mounted) setState(() {}); // 进入 loading（控制器为 null）

    final preferred = _pendingFallbackLabel ?? await VideoPrefs.getDefaultQuality();
    _pendingFallbackLabel = null;
    if (!mounted || session != _videoSession) return;

    // 自动下一集时已预取过的决策直接复用，避免重复拉清单 / 直链
    final preloaded = _preloaded.remove(uri);
    InitialQualityPlan plan;
    try {
      plan = preloaded ??
          await InitialQualityPlan.resolve(
            preferredLabel: preferred,
            loadQualities: () async {
              final result = await VideoQualityHelper.load(uri);
              _qualityError = result.hasError ? result.errorText : '';
              return result.data;
            },
            loadSourceUrl: () => _urlOf(uri),
          );
    } catch (e) {
      // 直链都拿不到：明确报错，不静默（旧实现 .catchError((_) {}) 会白屏）
      if (!mounted || session != _videoSession) return;
      setState(() => _videoError = _describePlaybackError(e));
      return;
    }
    if (!mounted || session != _videoSession) return;
    _qualities = plan.qualities;
    if (_qualities.isEmpty) {
      final site = await SpUtils.getString('CurrentBaseUrl');
      _qualities = VideoQualityCache.peek(site, uri) ?? const {};
    }
    _trackCatalog = VideoTrackCatalog.fromQualities(_qualities);
    _selectedAudioTrack = _trackCatalog.defaultAudio();
    if (_qualities.isNotEmpty) {
      await _restoreSavedSubtitle(session, uri);
      if (!mounted || session != _videoSession) return;
    }

    if (!plan.hasUrl) {
      setState(() {
        _videoError = _qualityError.isNotEmpty ? _qualityError : '没有拿到播放地址';
      });
      return;
    }
    // 单一播放请求证据：一次打开只走到这里一次，且档位即目标档位
    debugPrint('[video] open request=1 label=${plan.label} '
        'height=${plan.height} source=${plan.isSource} '
        'url=${_sanitizeUrl(plan.url)}');

    final controller = VideoPlayerController.networkUrl(
      Uri.parse(plan.url),
      // 原画是签名直链，不需要鉴权头；HLS 档位沿用原有 token 头
      httpHeaders:
          plan.isSource ? const <String, String>{} : await _authHeaders(),
      closedCaptionFile: _selectedCaptionFile == null
          ? null
          : Future<ClosedCaptionFile>.value(_selectedCaptionFile!),
    );

    try {
      await controller.initialize();
    } catch (e) {
      await controller.dispose();
      if (!mounted || session != _videoSession) return;
      // 10bit / 特殊编码的片子，原画硬解会失败：自动换到最高转码档再试一次
      if (await _tryTierFallback(uri)) return;
      setState(() => _videoError = _describePlaybackError(e));
      return;
    }
    if (!mounted || session != _videoSession) {
      await controller.dispose();
      return;
    }

    _videoController = controller;
    _controllerUri = uri;
    _qualityLabel = plan.label;
    _qualityStreamUrl = plan.url;
    _playbackStreamUrl = plan.url;
    _completedHandled = false;
    _wasPlaying = false;
    _bitrateBps = plan.isSource
        ? _bitrateOfSource(controller)
        : VideoQualityHelper.bytesPerSecondOf(plan.item, plan.height);
    controller.addListener(_onVideoValue);

    // 续播：位置在 [10s, duration-10s] 内才自动接上
    final resume = PlaybackHistory.resumeOf(await PlaybackHistory.get(
      site: await SpUtils.getString('CurrentBaseUrl'),
      uri: uri,
    ));
    if (!mounted || session != _videoSession) return;
    // 若期间又被切页 / 重试替换掉，绝不能再操作已废弃的控制器
    if (!identical(_videoController, controller)) return;
    if (resume != null) {
      await controller.seekTo(resume);
      if (!mounted || !identical(_videoController, controller)) return;
    }
    await controller.play();
    if (!mounted || !identical(_videoController, controller)) return;
    setState(() {});
    _startHistoryTimer();
    if (resume != null) _showResumeHint(resume);
    if (_qualities.isEmpty) {
      unawaited(_loadTracksInBackground(session, uri, controller));
    }
  }

  /// 原画码率估算：文件大小 / 时长（没有时长或大小时为 0）
  double _bitrateOfSource(VideoPlayerController controller) {
    final dur = controller.value.duration.inMilliseconds;
    if (dur <= 0 || _current.size <= 0) return 0;
    return _current.size / (dur / 1000.0);
  }

  /// HLS 档位需要的鉴权头（原画签名直链不带）
  Future<Map<String, String>> _authHeaders() async {
    try {
      final token = await TokenManager.getAccessToken();
      if (token.isEmpty) return const {};
      return {'Authorization': 'Bearer $token'};
    } catch (_) {
      return const {};
    }
  }

  /// If qualities was already cached when opening the video, restore the
  /// persisted subtitle before controller initialization.
  Future<void> _restoreSavedSubtitle(int session, String uri) async {
    final site = await SpUtils.getString('CurrentBaseUrl');
    final trackId = await VideoTrackPrefs.subtitleTrackId(site: site, uri: uri);
    final track = _trackCatalog.subtitleById(trackId);
    if (track == null) return;
    try {
      final file = await VideoSubtitleLoader.load(track.url);
      if (!mounted || session != _videoSession) return;
      _selectedSubtitleTrack = track;
      _selectedCaptionFile = file;
    } catch (_) {
      // Subtitle restoration must not prevent video playback.
    }
  }

  /// Default quality is "原画", whose decision intentionally skips the
  /// qualities request. Load the track catalog once in the background so the
  /// subtitle/audio controls can appear without delaying first frame.
  Future<void> _loadTracksInBackground(
    int session,
    String uri,
    VideoPlayerController controller,
  ) async {
    final result = await VideoQualityHelper.load(uri);
    if (!mounted || session != _videoSession || result.data.isEmpty) return;
    if (!identical(_videoController, controller)) return;

    final catalog = VideoTrackCatalog.fromQualities(result.data);
    setState(() {
      _qualities = result.data;
      _qualityError = '';
      _trackCatalog = catalog;
      _selectedAudioTrack ??= catalog.defaultAudio();
    });

    final site = await SpUtils.getString('CurrentBaseUrl');
    final trackId = await VideoTrackPrefs.subtitleTrackId(site: site, uri: uri);
    final track = catalog.subtitleById(trackId);
    if (track == null || _selectedSubtitleTrack != null) return;
    try {
      final file = await VideoSubtitleLoader.load(track.url);
      if (!mounted ||
          session != _videoSession ||
          !identical(_videoController, controller) ||
          _selectedSubtitleTrack != null) {
        return;
      }
      await controller.setClosedCaptionFile(
        Future<ClosedCaptionFile>.value(file),
      );
      if (!mounted || !identical(_videoController, controller)) return;
      setState(() {
        _selectedSubtitleTrack = track;
        _selectedCaptionFile = file;
      });
    } catch (_) {
      // A bad/expired subtitle URL must not affect playback.
    }
  }

  /// 日志里的 URL 只保留 host，去掉带签名的 query（避免泄漏 token）
  static String _sanitizeUrl(String url) {
    try {
      final u = Uri.parse(url);
      final last = u.pathSegments.isEmpty ? '' : u.pathSegments.last;
      return '${u.scheme}://${u.host}${last.isEmpty ? '' : '/…/$last'}';
    } catch (_) {
      return '<url>';
    }
  }

  String _describePlaybackError(Object e) {
    final text = e.toString().replaceFirst('Exception: ', '');
    if (text.length > 160) return '${text.substring(0, 160)}…';
    return text.isEmpty ? '播放器初始化失败' : text;
  }

  /// 播放完成 / 暂停 / 退出时的进度保存
  Future<void> _saveHistory() async {
    final c = _videoController;
    final uri = _controllerUri;
    if (c == null || uri == null || !c.value.isInitialized) return;
    final pos = c.value.position;
    if (pos <= Duration.zero) return;
    await PlaybackHistory.save(
      site: await SpUtils.getString('CurrentBaseUrl'),
      uri: uri,
      position: pos,
      duration: c.value.duration,
    );
  }

  /// 每 8 秒落一次进度（异常退出最多丢 8 秒）
  void _startHistoryTimer() {
    _historyTimer?.cancel();
    _historyTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (_videoController?.value.isPlaying == true) _saveHistory();
    });
  }

  Future<void> _clearHistory() async {
    final uri = _controllerUri ?? _current.path;
    await PlaybackHistory.remove(
      site: await SpUtils.getString('CurrentBaseUrl'),
      uri: uri,
    );
  }

  void _showResumeHint(Duration at) {
    _resumeHint = '已从 ${PlaybackHistory.formatPosition(at)} 继续播放';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(_resumeHint!),
      duration: const Duration(seconds: 4),
      action: SnackBarAction(label: '从头播放', onPressed: _playFromStart),
    ));
  }

  /// 「从头播放」：回到 0 并清掉这条记录
  Future<void> _playFromStart() async {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    await c.seekTo(Duration.zero);
    await _clearHistory();
    if (!mounted) return;
    if (!c.value.isPlaying) c.play();
    setState(() => _resumeHint = null);
  }

  /// 控制器状态监听：错误 / 暂停 / 播放完成
  void _onVideoValue() {
    final c = _videoController;
    if (c == null || !mounted) return;
    final v = c.value;
    if (v.hasError) {
      final text = v.errorDescription?.trim() ?? '';
      final msg = text.isEmpty ? '视频解码失败，可能是格式不受支持' : text;
      if (_videoError != msg) setState(() => _videoError = msg);
      // 运行中解码失败（例如切到 10bit 片源）：同样给一次自动降级机会
      _tryTierFallback(_current.path);
      return;
    }
    if (v.isPlaying) {
      _wasPlaying = true;
    } else if (_wasPlaying) {
      _wasPlaying = false;
      _saveHistory(); // 暂停即保存
    }
    if (v.isCompleted && !_completedHandled) {
      _completedHandled = true;
      _onVideoCompleted();
    }
  }

  Future<void> _onVideoCompleted() async {
    await _clearHistory(); // 播放完成清除记录
    if (!mounted) return;
    await _maybeAutoNext();
  }

  /// 播完后自动找下一个视频 sibling，倒计时自动播放
  Future<void> _maybeAutoNext() async {
    if (_autoNextTimer != null || _autoNextIndex != null) return;
    var next = -1;
    for (var i = _index + 1; i < _items.length; i++) {
      final it = _items[i];
      if (it.type == 1) continue;
      // 只接视频 sibling：图片 / 文本的翻页逻辑完全不受影响
      if (VideoFormats.isVideo(it.name)) {
        next = i;
        break;
      }
    }
    if (next < 0) return;

    final item = _items[next];
    // 预取下一集的默认画质地址：清单走 45s 缓存，切过去时基本零等待
    try {
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: await VideoPrefs.getDefaultQuality(),
        loadQualities: () async =>
            (await VideoQualityHelper.load(item.path)).data,
        loadSourceUrl: () => _urlOf(item.path),
      );
      if (plan.hasUrl) _preloaded[item.path] = plan;
    } catch (_) {}
    if (!mounted) return;

    setState(() {
      _autoNextIndex = next;
      _autoNextName = item.name;
      _autoNextLeft = _autoNextSeconds;
    });
    _autoNextTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() => _autoNextLeft--);
      if (_autoNextLeft <= 0) {
        t.cancel();
        _autoNextTimer = null;
        _playNextNow();
      }
    });
  }

  /// 取消自动下一集（点击 / 滑动 / 手动切页都会走这里）
  void _cancelAutoNext({bool notify = true}) {
    _autoNextTimer?.cancel();
    _autoNextTimer = null;
    if (_autoNextIndex == null) return;
    if (notify && mounted) {
      setState(() {
        _autoNextIndex = null;
        _autoNextLeft = 0;
      });
    } else {
      _autoNextIndex = null;
      _autoNextLeft = 0;
    }
  }

  void _playNextNow() {
    final idx = _autoNextIndex;
    _cancelAutoNext();
    if (idx == null || !mounted) return;
    if (_pageController.hasClients) {
      _pageController.animateToPage(idx,
          duration: const Duration(milliseconds: 320), curve: Curves.easeOut);
    } else {
      setState(() => _index = idx);
      _setupVideo();
    }
  }

  void _disposeVideo() {
    final c = _videoController;
    if (c == null) return;
    c.removeListener(_onVideoValue);
    c.dispose();
    _videoController = null;
    _controllerUri = null;
    _wasPlaying = false;
    _completedHandled = false;
  }

  /// 初始化失败后的重试：清掉画质缓存与直链缓存再重建
  Future<void> _retryVideo() async {
    final uri = _current.path;
    VideoQualityCache.invalidateUri(uri);
    _urls.remove(uri);
    await _setupVideo();
  }

  /// 沉浸模式：仅收起 / 恢复应用内顶栏 + 操作栏（系统状态栏保持可见）
  void _setImmersive(bool value) {
    setState(() => _immersive = value);
  }

  /// 退出文本编辑
  void _exitEdit() {
    setState(() {
      _editing = false;
      _mdMode = _mdSplit;
    });
  }

  /// 进入文本编辑模式（隐藏顶部栏，底部保留取消 / 保存）
  Future<void> _startEdit() async {
    setState(() {
      _editing = true;
      _editLoading = true;
      _mdMode = _mdSplit;
    });
    try {
      // 编辑前强制取新直链，避免沿用旧实体 URL 读到旧内容
      _urls.remove(_current.path);
      final url = await _urlOf(_current.path);
      final r = await Dio().get(url,
          options: Options(
              responseType: ResponseType.plain,
              headers: {'Cache-Control': 'no-cache'}));
      _editController.text = r.data?.toString() ?? '';
    } catch (_) {
      _editController.text = '';
    } finally {
      if (mounted) setState(() => _editLoading = false);
    }
  }

  Future<void> _saveEdit() async {
    final uri = _current.path;
    final content = _editController.text;
    try {
      await FileApi.updateFileContent(uri, content);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack('保存失败：$e'));
      return;
    }
    // Cloudreve 的直链按「文件实体」签发：保存后文件已换成新实体，
    // 旧直链永远返回旧内容。必须先失效缓存/页面 URL，再回读校验。
    FileApi.invalidateUrlCache(uri);
    _urls.remove(uri);
    // 画质清单 / 播放进度跟着文件实体一起失效
    VideoQualityCache.invalidateUri(uri);
    PlaybackHistory.remove(
      site: await SpUtils.getString('CurrentBaseUrl'),
      uri: uri,
    );
    final verified = await _verifySavedContent(uri, content);
    if (!mounted) return;
    if (!verified) {
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('已提交，但回读内容不一致，请退出重进确认'));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(appSnack('已保存'));
    _exitEdit();
  }

  /// 回读远端内容与本地文本比对（忽略行尾 CRLF 差异）。
  /// 保存后实体切换可能有毫秒级延迟，最多重试 3 次，每次强制刷新直链。
  Future<bool> _verifySavedContent(String uri, String expected) async {
    final local = expected.replaceAll('\r\n', '\n').trimRight();
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        FileApi.invalidateUrlCache(uri);
        _urls.remove(uri);
        final url = await FileApi.getDownloadUrl(uri, download: false);
        final r = await Dio().get(url,
            options: Options(
                responseType: ResponseType.plain,
                headers: {'Cache-Control': 'no-cache'}));
        final remote =
            (r.data?.toString() ?? '').replaceAll('\r\n', '\n').trimRight();
        if (remote == local) return true;
        debugPrint('[save-verify] attempt=$attempt mismatch uri=$uri '
            'remoteLen=${remote.length} localLen=${local.length}');
        debugPrint(
            '[save-verify] remoteHead=${remote.length > 60 ? remote.substring(0, 60) : remote}');
        debugPrint(
            '[save-verify] localHead=${local.length > 60 ? local.substring(0, 60) : local}');
      } catch (e) {
        debugPrint('[save-verify] attempt=$attempt error uri=$uri $e');
      }
      await Future.delayed(const Duration(milliseconds: 300));
    }
    return false;
  }

  /// 下载当前文件
  Future<void> _downloadCurrent() async {
    try {
      final url = await FileApi.getDownloadUrl(_current.path);
      DownloadManager.instance
          .startDownload(_current.name, url, sourceUri: _current.path);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('开始下载 ${_current.name}'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack('下载失败：$e'));
    }
  }

  /// 分享当前文件（完整配置弹窗）
  Future<void> _shareCurrent() async {
    final share = await showShareDialog(context, _current.name);
    if (share == null || !mounted) return;
    try {
      final siteUrl = await SpUtils.getString('CurrentBaseUrl');
      final path = await ShareApi.createShare(
        _current.path,
        isPrivate: share.password.isNotEmpty,
        expireSeconds: share.expireSeconds,
        password: share.password.isEmpty ? null : share.password,
        remainDownloads: share.remainDownloads,
      );
      final fullUrl = ShareApi.buildFullUrl(siteUrl, path);
      await Clipboard.setData(ClipboardData(text: fullUrl));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack('分享链接已复制：$fullUrl'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack('创建分享失败：$e'));
    }
  }

  /// 删除当前文件（进回收站，返回列表）
  Future<void> _deleteCurrent() async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '删除',
      content: '确定将「${_current.name}」移入回收站吗？',
      danger: true,
    );
    if (!confirmed || !mounted) return;
    try {
      final ok = await deleteWithUnlock(context, [_current.path]);
      if (!ok || !mounted) return;
      // 文件已删：画质清单 / 播放进度一并清掉
      VideoQualityCache.invalidateUri(_current.path);
      _urls.remove(_current.path);
      PlaybackHistory.remove(
        site: await SpUtils.getString('CurrentBaseUrl'),
        uri: _current.path,
      );
      // 返回列表并通知刷新
      _changed = true;
      if (!mounted) return;
      Navigator.pop(context, _changed);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack('删除失败：$e'));
    }
  }

  /// 视频播放 / 暂停
  void _togglePlay() {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    setState(() {
      c.value.isPlaying ? c.pause() : c.play();
    });
  }

  /// 阅读设置弹窗：字号 / 行距
  void _showReaderSettings() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(pagePad),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 6),
                const SheetHandle(),
                const SizedBox(height: 16),
                Text('字号',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink3)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  children: [
                    for (final s in const [14.0, 16.0, 18.0, 20.0])
                      ChoiceChip(
                        label: Text('${s.round()}'),
                        selected: _fontSize == s,
                        showCheckmark: false,
                        selectedColor: AppColors.primarySoft,
                        labelStyle: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _fontSize == s
                              ? AppColors.primary
                              : AppColors.ink2,
                        ),
                        onSelected: (_) {
                          setSheet(() {});
                          setState(() => _fontSize = s);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Text('行距',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink3)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  children: [
                    for (final h in const [1.4, 1.7, 2.0])
                      ChoiceChip(
                        label: Text(h == 1.4 ? '紧凑' : (h == 1.7 ? '标准' : '宽松')),
                        selected: _lineHeight == h,
                        showCheckmark: false,
                        selectedColor: AppColors.primarySoft,
                        labelStyle: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _lineHeight == h
                              ? AppColors.primary
                              : AppColors.ink2,
                        ),
                        onSelected: (_) {
                          setSheet(() {});
                          setState(() => _lineHeight = h);
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 更多弹窗：重命名 / 详情
  void _showMore() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(pagePad),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 6),
              const SheetHandle(),
              const SizedBox(height: 16),
              ListTile(
                leading: Icon(Icons.drive_file_rename_outline,
                    color: AppColors.primary),
                title: const Text('重命名'),
                onTap: () {
                  Navigator.pop(ctx);
                  _renameCurrent();
                },
              ),
              ListTile(
                leading: Icon(Icons.link, color: AppColors.info),
                title: const Text('创建直链'),
                subtitle: const Text('复制可直接访问的下载地址（有时效）'),
                onTap: () {
                  Navigator.pop(ctx);
                  _copyDirectLink();
                },
              ),
              ListTile(
                leading: Icon(Icons.info_outline, color: AppColors.ink3),
                title: const Text('详情'),
                onTap: () {
                  Navigator.pop(ctx);
                  showFileDetailSheet(context, _current.path, _current.name);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 创建并复制当前文件直链（带签名、有时效）
  Future<void> _copyDirectLink() async {
    try {
      final links = await FileApi.createDirectLinks([_current.path]);
      if (links.isEmpty) throw Exception('服务端没有返回直链');
      await Clipboard.setData(ClipboardData(text: links.clipboardText));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack(links.toastText()));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('创建直链失败：${errorText(e, '未知错误')}'));
    }
  }

  /// 重命名当前文件
  Future<void> _renameCurrent() async {
    final name = await _promptRename();
    if (name == null || name.isEmpty || name == _current.name) return;
    try {
      await FileApi.renameFile(_current.path, name);
      if (!mounted) return;
      final old = _current;
      final slash = old.path.lastIndexOf('/');
      final newPath =
          slash <= 0 ? name : '${old.path.substring(0, slash)}/$name';
      // 换了 URI 就等于换了缓存 key：旧画质清单 / 旧直链一律失效
      VideoQualityCache.invalidateUri(old.path);
      _urls.remove(old.path);
      // 播放进度顺手搬到新 URI，重命名后仍能续播
      final site = await SpUtils.getString('CurrentBaseUrl');
      final entry = await PlaybackHistory.get(site: site, uri: old.path);
      if (entry != null) {
        await PlaybackHistory.save(
          site: site,
          uri: newPath,
          position: entry.position,
          duration: entry.duration,
        );
        await PlaybackHistory.remove(site: site, uri: old.path);
      }
      if (!mounted) return;
      setState(() {
        _items[_index] = FileItemModel(
          type: old.type,
          id: old.id,
          name: name,
          size: old.size,
          path: newPath,
          createdAt: old.createdAt,
          updatedAt: old.updatedAt,
          metadata: old.metadata,
        );
        _changed = true;
      });
      ScaffoldMessenger.of(context).showSnackBar(appSnack('已重命名'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(appSnack('重命名失败：$e'));
    }
  }

  /// 重命名输入弹窗
  Future<String?> _promptRename() {
    return showAppInput(
      context: context,
      title: '重命名',
      label: '新名称',
      hint: '输入新名称',
      initial: _current.name,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 订阅主题：深浅色切换时重建预览页配色
    Theme.of(context);
    // 顶栏 / 操作栏作为浮层叠加在内容之上（沉浸时滑出），
    // 内容区始终占满屏幕，避免收起控制栏时图片发生位移
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: Stack(
        children: [
          Positioned.fill(
            child: _editing
                ? _buildTextEditor()
                : (_hasSiblings
                    ? PageView.builder(
                        controller: _pageController,
                        onPageChanged: (i) {
                          // 手滑翻页 = 明确放弃自动下一集
                          // （进度保存由 _setupVideo 开头统一处理，避免重复落盘）
                          _cancelAutoNext(notify: false);
                          _setImmersive(false);
                          setState(() => _index = i);
                          _setupVideo();
                        },
                        itemCount: _items.length,
                        itemBuilder: (context, i) => _buildPage(_items[i]),
                      )
                    : _buildPage(_current)),
          ),
          if (!_editing) _buildTopBar(),
          if (_autoNextIndex != null) _buildAutoNextCard(),
          _buildBottomControlGroup(),
        ],
      ),
    );
  }

  /// 顶部浮层：返回 + 文件名 + 详情（沉浸时滑出屏幕）
  Widget _buildTopBar() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: AnimatedSlide(
        duration: const Duration(milliseconds: 200),
        offset: _immersive ? const Offset(0, -1) : Offset.zero,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: _immersive ? 0 : 1,
          child: IgnorePointer(
            ignoring: _immersive,
            child: Material(
              color: AppColors.surface,
              elevation: 0.5,
              child: SafeArea(
                bottom: false,
                child: SizedBox(
                  height: kToolbarHeight,
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.arrow_back_ios_new, size: 20),
                        color: AppColors.ink,
                        onPressed: () => Navigator.pop(context, _changed),
                      ),
                      Expanded(
                        child: Text(
                          _current.name,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w500,
                              color: AppColors.ink),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 单页内容（图片 / 视频 / 文本 / 其他），非图片类型点击同样切换沉浸
  Widget _buildPage(FileItemModel item) {
    final ext = item.name.split('.').last.toLowerCase();
    final Widget child;
    if (_imageExts.contains(ext)) {
      child = _buildImagePage(item);
    } else if (VideoFormats.isVideo(item.name)) {
      child = _buildVideoPage(item);
    } else if (_textExts.contains(ext)) {
      child = _buildTextViewer(item);
    } else {
      child = Center(
        child:
            Text('暂不支持该类型预览，请下载后查看', style: TextStyle(color: AppColors.ink3)),
      );
    }
    // 图片页已自带点击切换沉浸，其余类型统一包裹点击手势
    if (_imageExts.contains(ext)) return child;
    final isVideo = VideoFormats.isVideo(item.name);
    double? tapX;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        // 点画面视为「我要自己看」：取消自动下一集
        _cancelAutoNext();
        _setImmersive(!_immersive);
      },
      // 视频：双击左半屏快退 15s、右半屏快进 15s
      onDoubleTapDown: isVideo ? (d) => tapX = d.localPosition.dx : null,
      onDoubleTap: isVideo
          ? () {
              final w = MediaQuery.of(context).size.width;
              _seekInline((tapX ?? w / 2) < w / 2 ? -15 : 15);
            }
          : null,
      child: child,
    );
  }

  Widget _buildImagePage(FileItemModel item) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _setImmersive(!_immersive),
      child: FutureBuilder<String>(
        future: _urlOf(item.path),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          return InteractiveViewer(
            maxScale: 5,
            child: Center(
              child: Image.network(snapshot.data!, fit: BoxFit.contain),
            ),
          );
        },
      ),
    );
  }

  Widget _buildVideoPage(FileItemModel item) {
    // 播放失败（初始化失败 / 解码错误）：给明确提示 + 重试 + 下载入口，绝不黑屏
    if (item.path == _current.path && _videoError != null) {
      return _buildVideoErrorState();
    }
    final c = _videoController;
    if (item.path != _current.path || c == null || !c.value.isInitialized) {
      if (item.path == _current.path && c != null) {
        // 初始化中：中心显示缓冲速度
        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            BufferingIndicator(
                controller: c, bytesPerSecond: _bitrateBps, compact: true),
          ],
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    // 视频铺满内容底层，不叠加任何控件；控制胶囊位于底部浮层组中
    // 缓冲 / 卡顿时中心叠加下载速度
    return Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: AspectRatio(
            aspectRatio: c.value.aspectRatio,
            child: VideoPlayer(c),
          ),
        ),
        VideoCaptionOverlay(
          controller: c,
          bottom: _immersive ? 24 : 126,
        ),
        BufferingIndicator(
          controller: c,
          bytesPerSecond: _bitrateBps,
          compact: false,
        ),
      ],
    );
  }

  /// 视频播放失败兜底：错误原因 + 重试 + 下载后播放（不黑屏）
  Widget _buildVideoErrorState() {
    return VideoErrorView(
      message: _videoError,
      onRetry: _retryVideo,
      onDownload: _downloadCurrent,
    );
  }

  /// 自动下一集倒计时卡片（点击画面 / 滑动 / 取消都会终止）
  Widget _buildAutoNextCard() {
    return Positioned(
      left: 12,
      right: 12,
      bottom: 104,
      child: Material(
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              const Icon(Icons.skip_next, color: Colors.white, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '$_autoNextLeft 秒后播放下一集',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _autoNextName ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: _cancelAutoNext,
                style: TextButton.styleFrom(foregroundColor: Colors.white70),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: _playNextNow,
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF4C8DFF),
                ),
                child: const Text('立即播放'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 视频播放控制胶囊：系统相册磨砂半透明大圆角胶囊，
  /// 播放 / 当前时间 / 可拖拽进度 / 总时长 / 音量；
  /// 显隐由底部浮层组统一控制，位置跟随底部菜单栏
  Widget _buildVideoControls(VideoPlayerController c) {
    // 拦截点击，避免胶囊空白区域误触发「点击画面切换显隐」
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(20),
            ),
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: c,
              builder: (context, value, _) {
                final maxMs = value.duration.inMilliseconds > 0
                    ? value.duration.inMilliseconds.toDouble()
                    : 1.0;
                final availMs = value.duration.inMilliseconds;
                final curMs =
                    (_dragValue ?? value.position.inMilliseconds.toDouble())
                        .clamp(0.0, maxMs);
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                  child: Row(
                    children: [
                      _ctrlIconButton(
                        icon: value.isPlaying ? Icons.pause : Icons.play_arrow,
                        onTap: _togglePlay,
                      ),
                      const SizedBox(width: 3),
                      Text(_fmt(value.position),
                          style: const TextStyle(
                              fontSize: 11, color: Colors.white)),
                      Expanded(
                        child: StreamSeekBar(
                          positionMs: curMs,
                          totalMs: maxMs,
                          availableMs: availMs.toDouble(),
                          onChanged: (v) => setState(() => _dragValue = v),
                          onChangeEnd: (v) {
                            // 惰性分片：任意位置都能即时转，不必限制在已转区间
                            c.seekTo(Duration(milliseconds: v.round()));
                            setState(() => _dragValue = null);
                          },
                        ),
                      ),
                      Text(_fmt(value.duration),
                          style: const TextStyle(
                              fontSize: 11, color: Colors.white)),
                      const SizedBox(width: 3),
                      _ctrlIconButton(
                        icon: value.volume > 0
                            ? Icons.volume_up
                            : Icons.volume_off,
                        onTap: _toggleVolume,
                      ),
                      if (_trackCatalog.hasSubtitles)
                        _ctrlIconButton(
                          icon: _selectedSubtitleTrack == null
                              ? Icons.subtitles_off_outlined
                              : Icons.subtitles,
                          tooltip: '字幕',
                          onTap: _openSubtitleMenu,
                        ),
                      if (VideoTrackHelper.shouldShowAudioMenu(
                        _trackCatalog.audio,
                      ))
                        _ctrlIconButton(
                          icon: Icons.audiotrack,
                          tooltip: '音轨',
                          onTap: _openAudioMenu,
                        ),
                      if (_isVideo) ...[
                        const SizedBox(width: 2),
                        _qualityChip(),
                      ],
                      _ctrlIconButton(
                        icon: Icons.fullscreen,
                        onTap: _openFullscreen,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  /// 控制条上的小按钮（白色图标，紧凑）
  Widget _ctrlIconButton({
    required IconData icon,
    required VoidCallback onTap,
    String? tooltip,
  }) {
    return IconButton(
      icon: Icon(icon, color: Colors.white, size: 18),
      onPressed: onTap,
      tooltip: tooltip,
      padding: const EdgeInsets.all(3),
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      visualDensity: VisualDensity.compact,
    );
  }

  /// 画质切换入口（显示当前档位，如「原画」「720p」）
  Widget _qualityChip() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _openQualitySheet,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Text(
          _qualityLabel,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 11,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }

  /// 预览页内视频双击快进 / 快退（秒），边界收敛
  void _seekInline(int seconds) {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    final target = c.value.position + Duration(seconds: seconds);
    final clamped = target < Duration.zero
        ? Duration.zero
        : (target > c.value.duration ? c.value.duration : target);
    c.seekTo(clamped);
  }

  // ---------------- 画质 ----------------

  String _qualityLabel = '原画';

  /// 惰性分片模式下 playlist 自带完整时长，播放器的 duration 就是真实总长，
  /// 不再需要客户端伪造总时长或缓存区间。

  /// 当前播放流的平均码率（字节/秒），用于换算缓冲速度
  double _bitrateBps = 0;

  Future<void> _openQualitySheet() async {
    final uri = _current.path;
    // 打开时已经拉过就复用：同一次进入视频不再打第二次 qualities 接口
    var data = _qualities;
    var error = _qualityError;
    if (data.isEmpty) {
      final result = await VideoQualityHelper.load(uri);
      if (!mounted) return;
      data = result.data;
      error = result.hasError ? result.errorText : '';
      _qualityError = error;
      _qualities = data;
    }
    if (!mounted) return;
    if (data.isEmpty) {
      await VideoQualityHelper.showError(
        context,
        error.isEmpty ? '服务端没有返回画质数据' : error,
      );
      return;
    }

    final picked = await VideoQualityHelper.pick(
      context,
      data,
      currentLabel: _qualityLabel,
    );
    if (picked == null || !mounted) return;
    // 置灰档位（如原画直链为空）不可选
    if (picked['disabled'] == true) return;
    final label = picked['label']?.toString() ?? '';
    if (label == _qualityLabel) return;
    await _switchQuality(picked);
  }

  /// 原画解码失败时，自动切到能播的最高转码档（只试一次）。
  /// 返回 true 表示已重新发起播放，调用方不要再显示错误页。
  Future<bool> _tryTierFallback(String uri) async {
    if (_tierFallbackTried || !mounted) return false;
    if (_qualityLabel != '原画') return false;
    _tierFallbackTried = true;
    try {
      final result = await VideoQualityHelper.load(uri);
      final target = InitialQualityPlan.bestPlayable(result.data);
      final label = target?['label']?.toString() ?? '';
      if (target == null || label.isEmpty) return false;
      if (!mounted) return false;
      _pendingFallbackLabel = label;
      setState(() => _videoError = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('原画编码本机无法解码，已自动切换到 $label')),
      );
      debugPrint('[video] source decode failed, fallback=$label');
      await _setupVideo();
      return true;
    } catch (e) {
      debugPrint('[video] tier fallback failed: $e');
      return false;
    }
  }

  Future<void> _switchQuality(Map<String, dynamic> item) async {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    final position = c.value.position;
    final playing = c.value.isPlaying;
    final duration = c.value.duration;

    try {
      final ready = await VideoQualityHelper.ensureReady(
        context,
        _current.path,
        item,
      );
      final url = ready?['url']?.toString() ?? '';
      if (url.isEmpty) {
        throw Exception('没有拿到播放地址');
      }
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
      final old = _videoController;
      final h = (ready?['height'] as num?)?.toInt() ?? 0;
      final isSource = ready?['id'] == 'source';
      next.addListener(_onVideoValue);
      old?.removeListener(_onVideoValue);
      setState(() {
        _videoController = next;
        _controllerUri = _current.path;
        _completedHandled = false;
        _qualityStreamUrl = url;
        _playbackStreamUrl = url;
        _selectedAudioTrack = _trackCatalog.defaultAudio();
        _qualityLabel =
            ready?['label']?.toString() ?? item['label']?.toString() ?? '原画';
        // 服务端给了 bandwidth 就用它，没有才按高度估算
        _bitrateBps = isSource
            ? _bitrateOfSource(next)
            : VideoQualityHelper.bytesPerSecondOf(ready, h);
      });
      await old?.dispose();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('切换画质失败：$e')),
        );
      }
    }
  }

  Future<void> _openSubtitleMenu() async {
    final controller = _videoController;
    if (controller == null ||
        !controller.value.isInitialized ||
        !_trackCatalog.hasSubtitles) {
      return;
    }
    final picked = await VideoTrackMenus.pickSubtitle(
      context,
      tracks: _trackCatalog.subtitles,
      selectedTrackId: _selectedSubtitleTrack?.id,
    );
    if (picked == null || !mounted) return;

    if (picked.close) {
      await controller.setClosedCaptionFile(null);
      if (!mounted || !identical(_videoController, controller)) return;
      final site = await SpUtils.getString('CurrentBaseUrl');
      await VideoTrackPrefs.clearSubtitleTrackId(
        site: site,
        uri: _current.path,
      );
      if (!mounted || !identical(_videoController, controller)) return;
      setState(() {
        _selectedSubtitleTrack = null;
        _selectedCaptionFile = null;
      });
      return;
    }

    final track = picked.track!;
    if (track.id == _selectedSubtitleTrack?.id) return;
    try {
      final file = await VideoSubtitleLoader.load(track.url);
      if (!mounted || !identical(_videoController, controller)) return;
      await controller.setClosedCaptionFile(
        Future<ClosedCaptionFile>.value(file),
      );
      if (!mounted || !identical(_videoController, controller)) return;
      final site = await SpUtils.getString('CurrentBaseUrl');
      await VideoTrackPrefs.setSubtitleTrackId(
        site: site,
        uri: _current.path,
        trackId: track.id,
      );
      if (!mounted || !identical(_videoController, controller)) return;
      setState(() {
        _selectedSubtitleTrack = track;
        _selectedCaptionFile = file;
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('字幕加载失败，请稍后重试')),
      );
    }
  }

  Future<void> _openAudioMenu() async {
    if (!VideoTrackHelper.shouldShowAudioMenu(_trackCatalog.audio)) return;
    final picked = await VideoTrackMenus.pickAudio(
      context,
      tracks: _trackCatalog.audio,
      selectedTrackId: _selectedAudioTrack?.id,
    );
    if (picked == null || !mounted) return;
    if (picked.id == _selectedAudioTrack?.id) return;
    await _switchAudio(picked);
  }

  Future<void> _switchAudio(PlaybackAudioTrack track) async {
    final old = _videoController;
    if (old == null || !old.value.isInitialized) return;
    final position = old.value.position;
    final playing = old.value.isPlaying;
    final duration = old.value.duration;
    final url = track.url.isNotEmpty ? track.url : (_qualityStreamUrl ?? '');
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('该音轨没有可用播放地址')),
      );
      return;
    }

    try {
      final next = await VideoQualityHelper.buildController(
        url,
        position: position,
        play: playing,
        clampTo: duration,
        closedCaptionFile: _selectedCaptionFile == null
            ? null
            : Future<ClosedCaptionFile>.value(_selectedCaptionFile!),
        httpHeaders: await _authHeadersForUrl(url),
      );
      if (!mounted || !identical(_videoController, old)) {
        await next.dispose();
        return;
      }
      next.addListener(_onVideoValue);
      old.removeListener(_onVideoValue);
      setState(() {
        _videoController = next;
        _controllerUri = _current.path;
        _playbackStreamUrl = url;
        _selectedAudioTrack = track;
        _completedHandled = false;
      });
      await old.dispose();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('切换音轨失败，请稍后重试')),
      );
    }
  }

  /// Signed playback URLs may be cross-origin. Only attach the Cloudreve
  /// token when the playlist stays on the current site's exact origin.
  Future<Map<String, String>> _authHeadersForUrl(String url) async {
    try {
      final base = Uri.parse(await SpUtils.getString('CurrentBaseUrl'));
      final target = Uri.parse(url);
      if (base.scheme == target.scheme &&
          base.host == target.host &&
          base.port == target.port) {
        return _authHeaders();
      }
    } catch (_) {}
    return const {};
  }

  /// 进入全屏播放（横竖屏自由旋转、进度条可锁定）
  Future<void> _openFullscreen() async {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    // 全屏页自行管理系统 UI 与方向，返回后这里只需刷新一次状态
    await Navigator.of(context).push(
      PageRouteBuilder(
        opaque: true,
        pageBuilder: (_, __, ___) => VideoFullscreenPage(
          controller: c,
          title: _current.name,
          uri: _current.path,
          initialQualityLabel: _qualityLabel,
          bitrateBps: _bitrateBps,
          qualities: _qualities,
          subtitleTracks: _trackCatalog.subtitles,
          audioTracks: _trackCatalog.audio,
          initialSubtitleTrack: _selectedSubtitleTrack,
          initialCaptionFile: _selectedCaptionFile,
          initialAudioTrack: _selectedAudioTrack,
          currentQualityUrl: _qualityStreamUrl,
          currentPlaybackUrl: _playbackStreamUrl,
          onTracksLoaded: (data) {
            if (!mounted) return;
            final catalog = VideoTrackCatalog.fromQualities(data);
            setState(() {
              _qualities = data;
              _trackCatalog = catalog;
              _selectedAudioTrack ??= catalog.defaultAudio();
            });
          },
          onSubtitleChanged: (track, file) {
            if (!mounted) return;
            setState(() {
              _selectedSubtitleTrack = track;
              _selectedCaptionFile = file;
            });
          },
          onAudioChanged: (next, track, playbackUrl) {
            final old = _videoController;
            if (!mounted) {
              old?.dispose();
              return;
            }
            old?.removeListener(_onVideoValue);
            next.addListener(_onVideoValue);
            setState(() {
              _videoController = next;
              _controllerUri = _current.path;
              _playbackStreamUrl = playbackUrl;
              _selectedAudioTrack = track;
              _completedHandled = false;
            });
            if (old != null && old != next) old.dispose();
          },
          onQualityChanged: (next, label, qualityUrl) {
            // 全屏页切了画质：这里接管新控制器并回收旧的
            final old = _videoController;
            if (!mounted) {
              old?.dispose();
              return;
            }
            // 换了控制器要继续跟踪错误 / 完成 / 暂停保存，否则自动下一集失效
            old?.removeListener(_onVideoValue);
            next.addListener(_onVideoValue);
            setState(() {
              _videoController = next;
              _controllerUri = _current.path;
              _completedHandled = false;
              _qualityLabel = label;
              _qualityStreamUrl = qualityUrl;
              _playbackStreamUrl = qualityUrl;
              _selectedAudioTrack = _trackCatalog.defaultAudio();
            });
            if (old != null && old != next) old.dispose();
          },
        ),
        transitionsBuilder: (_, animation, __, child) =>
            FadeTransition(opacity: animation, child: child),
        transitionDuration: const Duration(milliseconds: 200),
      ),
    );
    if (!mounted) return;
    setState(() {});
  }

  /// 视频音量静音 / 恢复（记住切换前音量）
  void _toggleVolume() {
    final c = _videoController;
    if (c == null || !c.value.isInitialized) return;
    if (c.value.volume > 0) {
      _lastVolume = c.value.volume;
      c.setVolume(0);
    } else {
      c.setVolume(_lastVolume > 0 ? _lastVolume : 1.0);
    }
  }

  /// 视频时长格式化：mm:ss，超过 1 小时为 h:mm:ss
  String _fmt(Duration d) {
    if (d.isNegative) d = Duration.zero;
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  Widget _buildTextViewer(FileItemModel item) {
    return FutureBuilder<String>(
      future: _urlOf(item.path).then((url) => Dio()
          .get(url, options: Options(responseType: ResponseType.plain))
          .then((r) => r.data?.toString() ?? '')),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
              child: Text('文本加载失败', style: TextStyle(color: AppColors.ink3)));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final ext = item.name.split('.').last.toLowerCase();
        if (ext == 'md' || ext == 'markdown') {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 48),
            child: MarkdownBody(
              data: snapshot.data!,
              selectable: true,
              styleSheet: _markdownStyle(context),
            ),
          );
        }
        return SingleChildScrollView(
          // 上下加大留白，避免文字贴边 / 底部大段空白
          padding: const EdgeInsets.fromLTRB(20, 32, 20, 48),
          child: SelectableText(
            snapshot.data!,
            style: TextStyle(
              color: AppColors.ink,
              fontSize: _fontSize,
              height: _lineHeight,
            ),
          ),
        );
      },
    );
  }

  MarkdownStyleSheet _markdownStyle(BuildContext context) {
    final base = TextStyle(
      color: AppColors.ink,
      fontSize: _fontSize,
      height: _lineHeight,
    );
    return MarkdownStyleSheet(
      p: base,
      h1: base.copyWith(fontSize: _fontSize + 10, fontWeight: FontWeight.w700),
      h2: base.copyWith(fontSize: _fontSize + 6, fontWeight: FontWeight.w700),
      h3: base.copyWith(fontSize: _fontSize + 3, fontWeight: FontWeight.w600),
      h4: base.copyWith(fontSize: _fontSize + 1, fontWeight: FontWeight.w600),
      strong: base.copyWith(fontWeight: FontWeight.w700),
      em: base.copyWith(fontStyle: FontStyle.italic),
      code: TextStyle(
        fontFamily: 'monospace',
        fontSize: _fontSize - 2,
        color: AppColors.ink,
        backgroundColor: AppColors.surface,
      ),
      codeblockDecoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.line),
      ),
      codeblockPadding: const EdgeInsets.all(12),
      blockquoteDecoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(left: BorderSide(color: AppColors.primary, width: 3)),
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      listBullet: base,
      a: TextStyle(
          color: AppColors.primary, decoration: TextDecoration.underline),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.line)),
      ),
    );
  }

  Widget _buildMarkdownToolbar() {
    Widget btn(String label, VoidCallback onTap, {String? tip}) {
      return TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          minimumSize: const Size(42, 40),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          foregroundColor: AppColors.ink,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        child: Text(label,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      );
    }

    return Container(
      height: 46,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(bottom: BorderSide(color: AppColors.line)),
      ),
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        children: [
          btn('H1', () => _insertMdLine('# ')),
          btn('H2', () => _insertMdLine('## ')),
          btn('B', () => _insertMd('**', '**', '粗体')),
          btn('I', () => _insertMd('*', '*', '斜体')),
          btn('•', () => _insertMdLine('- ')),
          btn('❝', () => _insertMdLine('> ')),
          btn('</>', () => _insertMd('`', '`', '代码')),
          btn('链接', () => _insertMd('[', '](https://)', '链接文字')),
          btn('代码块', () => _insertMd('```\n', '\n```', '代码')),
          Container(
              width: 1,
              margin: const EdgeInsets.symmetric(vertical: 10),
              color: AppColors.line),
          btn(
            _mdMode == _mdSplit
                ? '纯编辑'
                : (_mdMode == _mdEditOnly ? '预览' : '分栏'),
            () {
              setState(() {
                _mdMode = (_mdMode + 1) % 3;
              });
            },
          ),
        ],
      ),
    );
  }

  void _insertMd(String before, String after, String placeholder) {
    final text = _editController.text;
    var sel = _editController.selection;
    var start = sel.isValid ? sel.start : text.length;
    var end = sel.isValid ? sel.end : text.length;
    if (start > end) {
      final t = start;
      start = end;
      end = t;
    }
    final picked = text.substring(start, end);
    final body = picked.isEmpty ? placeholder : picked;
    final insert = '$before$body$after';
    final updated = text.replaceRange(start, end, insert);
    _editController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + insert.length),
    );
    setState(() => _mdMode = _mdSplit);
  }

  void _insertMdLine(String prefix) {
    final text = _editController.text;
    final sel = _editController.selection;
    final cursor = sel.isValid ? sel.start : text.length;
    final lineStart = cursor <= 0 ? 0 : text.lastIndexOf('\n', cursor - 1) + 1;
    final updated = text.replaceRange(lineStart, lineStart, prefix);
    _editController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: cursor + prefix.length),
    );
    setState(() => _mdMode = _mdSplit);
  }

  Widget _buildPlainTextField() {
    return Padding(
      padding: const EdgeInsets.all(4),
      child: TextField(
        controller: _editController,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        autofocus: true,
        style: TextStyle(fontSize: 14, height: 1.6, color: AppColors.ink),
        cursorColor: AppColors.primary,
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: '输入内容…',
          hintStyle: TextStyle(color: AppColors.ink3),
          contentPadding: const EdgeInsets.all(12),
        ),
      ),
    );
  }

  Widget _buildMdPreviewPane({String? data}) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 40),
      child: MarkdownBody(
        data: data ?? _editController.text,
        selectable: true,
        styleSheet: _markdownStyle(context),
      ),
    );
  }

  Widget _buildTextEditor() {
    if (_editLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!_isMarkdown) return _buildPlainTextField();
    final editor = _buildPlainTextField();
    final preview = _buildMdPreviewPane();
    Widget body;
    if (_mdMode == _mdEditOnly) {
      body = editor;
    } else if (_mdMode == _mdPreviewOnly) {
      body = preview;
    } else {
      body = LayoutBuilder(
        builder: (context, constraints) {
          // 竖屏 / 窄屏上下分栏，横屏 / 平板左右分栏，边写边看渲染结果
          final vertical = constraints.maxWidth < 720;
          if (vertical) {
            return Column(
              children: [
                Expanded(child: editor),
                Container(height: 1, color: AppColors.line),
                Expanded(child: preview),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: editor),
              Container(width: 1, color: AppColors.line),
              Expanded(child: preview),
            ],
          );
        },
      );
    }
    return Column(
      children: [
        _buildMarkdownToolbar(),
        Expanded(child: body),
      ],
    );
  }

  /// 底部浮层组：视频控制胶囊 + 快捷操作栏，成对滑入 / 滑出。
  /// 胶囊位于操作栏上方固定间距，位置由底部菜单栏决定
  Widget _buildBottomControlGroup() {
    return Positioned(
      bottom: 0,
      left: 0,
      right: 0,
      child: AnimatedSlide(
        duration: const Duration(milliseconds: 200),
        offset: _immersive ? const Offset(0, 1) : Offset.zero,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: _immersive ? 0 : 1,
          child: IgnorePointer(
            ignoring: _immersive,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 视频控制胶囊：位于操作栏上方、左右留边距，跟随底部组一起滑入 / 滑出
                if (_isVideo && _videoController != null) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: _buildVideoControls(_videoController!),
                  ),
                  const SizedBox(height: 12),
                ],
                _buildActionBarBody(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 底部快捷操作栏主体（样式参考多选功能栏，按文件类型差异化展示）
  /// 文本编辑态替换为「取消 / 保存」
  Widget _buildActionBarBody() {
    final Widget bar;
    if (_editing) {
      bar = Row(
        children: [
          Expanded(
            child: _PreviewAction(
              icon: Icons.close,
              label: '取消',
              onTap: _exitEdit,
            ),
          ),
          Expanded(
            child: _PreviewAction(
              icon: Icons.check,
              label: '保存',
              onTap: _saveEdit,
            ),
          ),
        ],
      );
    } else {
      final items = <Widget>[
        if (_textExts.contains(_ext)) ...[
          _PreviewAction(
            icon: Icons.edit_outlined,
            label: '编辑',
            onTap: _startEdit,
          ),
          _PreviewAction(
            icon: Icons.format_size,
            label: '字号',
            onTap: _showReaderSettings,
          ),
        ],
        _PreviewAction(
          icon: Icons.download_outlined,
          label: '下载',
          onTap: _downloadCurrent,
        ),
        if (_isImage || _isVideo) ...[
          _PreviewAction(
            icon: Icons.share_outlined,
            label: '分享',
            onTap: _shareCurrent,
          ),
          _PreviewAction(
            icon: Icons.delete_outline,
            label: '删除',
            danger: true,
            onTap: _deleteCurrent,
          ),
        ],
        _PreviewAction(
          icon: Icons.more_horiz,
          label: '更多',
          onTap: _showMore,
        ),
      ];
      bar = Row(
        children: [for (final it in items) Expanded(child: it)],
      );
    }
    return Container(
      color: AppColors.surface,
      child: SafeArea(
        top: false,
        child: SizedBox(height: 62, child: bar),
      ),
    );
  }
}

/// 预览页底部操作项（样式与存储页多选功能栏保持一致）
class _PreviewAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool danger;
  final VoidCallback onTap;

  const _PreviewAction({
    required this.icon,
    required this.label,
    this.danger = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = danger ? AppColors.danger : AppColors.ink2;
    return InkWell(
      onTap: onTap,
      child: SizedBox.expand(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 21, color: color),
            const SizedBox(height: 4),
            Text(label,
                style: TextStyle(
                    fontSize: 11.5,
                    color: danger ? AppColors.danger : AppColors.ink2)),
          ],
        ),
      ),
    );
  }
}
