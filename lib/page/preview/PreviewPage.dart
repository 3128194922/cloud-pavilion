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
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/unlockDelete.dart';
import 'package:cloudpavilion/util/VideoPrefs.dart';
import 'package:cloudpavilion/page/preview/VideoFullscreenPage.dart';
import 'package:cloudpavilion/page/preview/VideoQualityHelper.dart';
import 'package:cloudpavilion/page/preview/BufferingIndicator.dart';
import 'package:cloudpavilion/page/preview/StreamSeekBar.dart';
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
  static const _videoExts = ['mp4', 'webm', 'mkv', 'avi', 'mov', '3gp'];
  static const _textExts = [
    'txt', 'md', 'json', 'js', 'css', 'html', 'xml', 'yaml', 'yml',
    'log', 'csv', 'conf', 'ini', 'sh', 'java', 'py', 'go', 'c', 'cpp',
    'h', 'dart', 'ts', 'php', 'rb',
  ];

  FileItemModel get _current => _items[_index];
  String get _ext => _current.name.split('.').last.toLowerCase();
  bool get _isMarkdown => _ext == 'md' || _ext == 'markdown';
  bool get _isImage => _imageExts.contains(_ext);
  bool get _isVideo => _videoExts.contains(_ext);
  bool get _hasSiblings => _items.length > 1;

  /// 获取文件预览地址（带缓存）
  Future<String> _urlOf(String path) =>
      _urls.putIfAbsent(path, () => FileApi.getDownloadUrl(path, download: false));

  @override
  void initState() {
    super.initState();
    if (widget.siblings != null && widget.siblings!.isNotEmpty) {
      _items = List.of(widget.siblings!);
      _index = widget.initialIndex.clamp(0, _items.length - 1);
    } else {
      _items = [
        FileItemModel(
            type: 0, id: '', name: widget.fileName, size: 0, path: widget.fileUri)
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
    _videoController?.dispose();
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

  /// 为当前文件初始化视频播放器（切换文件时重建）
  void _setupVideo() {
    _videoController?.dispose();
    _videoController = null;
    _dragValue = null;
    _qualityLabel = '原画';
    if (!_isVideo) return;
    _refreshQualities();
    _urlOf(_current.path).then((url) {
      if (!mounted) return;
      _videoController = VideoPlayerController.networkUrl(Uri.parse(url));
      _videoController!.initialize().then((_) {
        if (!mounted) return;
        // 原画：用文件大小 / 时长换算码率，供缓冲速度估算
        final dur = _videoController!.value.duration.inMilliseconds;
        if (dur > 0 && _current.size > 0) {
          _bitrateBps = _current.size / (dur / 1000.0);
        } else {
          _bitrateBps = 0;
        }
        setState(() {});
        _videoController!.play();
        // 应用「在线视频默认画质」：原画则不切
        _applyDefaultQuality();
      }).catchError((_) {});
    });
  }

  /// 首次打开视频时自动切到设置里的默认画质。
  /// 服务端所有档位都是 ready，切换过程不会弹转码等待框。
  Future<void> _applyDefaultQuality() async {
    if (!_isVideo) return;
    final want = await VideoPrefs.getDefaultQuality();
    if (!mounted || want == '原画' || want == _qualityLabel) return;
    if (!mounted) return;
    final data = await VideoQualityHelper.fetch(_current.path);
    if (!mounted) return;
    final list = (data['qualities'] as List?) ?? const [];
    Map<String, dynamic>? target;
    for (final e in list) {
      if (e is Map && e['label']?.toString() == want) {
        target = Map<String, dynamic>.from(e);
        break;
      }
    }
    // 源片分辨率不够时没有该档位，保持原画
    if (target == null) return;
    if (!mounted) return;
    await _switchQuality(target);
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
          options: Options(responseType: ResponseType.plain,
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
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('保存失败：$e'));
      return;
    }
    // Cloudreve 的直链按「文件实体」签发：保存后文件已换成新实体，
    // 旧直链永远返回旧内容。必须先失效缓存/页面 URL，再回读校验。
    FileApi.invalidateUrlCache(uri);
    _urls.remove(uri);
    final verified = await _verifySavedContent(uri, content);
    if (!mounted) return;
    if (!verified) {
      ScaffoldMessenger.of(context).showSnackBar(
          appSnack('已提交，但回读内容不一致，请退出重进确认'));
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
            options: Options(responseType: ResponseType.plain,
                headers: {'Cache-Control': 'no-cache'}));
        final remote = (r.data?.toString() ?? '')
            .replaceAll('\r\n', '\n')
            .trimRight();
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
      DownloadManager.instance.startDownload(_current.name, url, sourceUri: _current.path);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('开始下载 ${_current.name}'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('下载失败：$e'));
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
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('分享链接已复制：$fullUrl'));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('创建分享失败：$e'));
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
      // 返回列表并通知刷新
      _changed = true;
      Navigator.pop(context, _changed);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('删除失败：$e'));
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
                        label: Text(
                            h == 1.4 ? '紧凑' : (h == 1.7 ? '标准' : '宽松')),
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
      ScaffoldMessenger.of(context)
          .showSnackBar(appSnack('重命名失败：$e'));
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
    } else if (_videoExts.contains(ext)) {
      child = _buildVideoPage(item);
    } else if (_textExts.contains(ext)) {
      child = _buildTextViewer(item);
    } else {
      child = Center(
        child: Text('暂不支持该类型预览，请下载后查看',
            style: TextStyle(color: AppColors.ink3)),
      );
    }
    // 图片页已自带点击切换沉浸，其余类型统一包裹点击手势
    if (_imageExts.contains(ext)) return child;
    final isVideo = _videoExts.contains(ext);
    double? tapX;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _setImmersive(!_immersive),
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
    final c = _videoController;
    if (item.path != _current.path || c == null || !c.value.isInitialized) {
      if (item.path == _current.path && c != null) {
        // 初始化中：中心显示缓冲速度
        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            BufferingIndicator(controller: c, bytesPerSecond: _bitrateBps, compact: true),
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
        BufferingIndicator(
          controller: c,
          bytesPerSecond: _bitrateBps,
          compact: false,
        ),
      ],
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
                final curMs = (_dragValue ??
                        value.position.inMilliseconds.toDouble())
                    .clamp(0.0, maxMs);
                return Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                  child: Row(
                    children: [
                      _ctrlIconButton(
                        icon: value.isPlaying
                            ? Icons.pause
                            : Icons.play_arrow,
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
                          onChanged: (v) =>
                              setState(() => _dragValue = v),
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
  }) {
    return IconButton(
      icon: Icon(icon, color: Colors.white, size: 18),
      onPressed: onTap,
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

  /// 档位对应的目标码率（字节/秒）
  double _bitrateForHeight(int height) {
    switch (height) {
      case 1080:
        return 4800 * 1000 / 8;
      case 720:
        return 2800 * 1000 / 8;
      case 480:
        return 1400 * 1000 / 8;
      case 360:
        return 800 * 1000 / 8;
      default:
        return 0;
    }
  }

  Future<void> _refreshQualities() async {
    if (!_isVideo) return;
    // 提前拉一次，点开画质面板时可以直接出列表
    final data = await VideoQualityHelper.fetch(_current.path);
    if (!mounted || data.isEmpty) return;
  }


  Future<void> _openQualitySheet() async {
    final data = await VideoQualityHelper.fetch(_current.path);
    if (!mounted) return;
    if (data.isEmpty) {
      await VideoQualityHelper.showError(
        context,
        VideoQualityHelper.lastError.isEmpty
            ? '服务端没有返回画质数据'
            : VideoQualityHelper.lastError,
      );
      return;
    }

    final picked = await VideoQualityHelper.pick(
      context,
      data,
      currentLabel: _qualityLabel,
    );
    if (picked == null || !mounted) return;
    final label = picked['label']?.toString() ?? '';
    if (label == _qualityLabel) return;
    await _switchQuality(picked);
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
      );
      if (!mounted) {
        await next.dispose();
        return;
      }
      final old = _videoController;
      final h = (ready?['height'] as num?)?.toInt() ?? 0;
      setState(() {
        _videoController = next;
        _qualityLabel =
            ready?['label']?.toString() ?? item['label']?.toString() ?? '原画';
        _bitrateBps = h > 0 ? _bitrateForHeight(h) : 0;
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
          onQualityChanged: (next, label) {
            // 全屏页切了画质：这里接管新控制器并回收旧的
            final old = _videoController;
            if (!mounted) {
              old?.dispose();
              return;
            }
            setState(() {
              _videoController = next;
              _qualityLabel = label;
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
      a: TextStyle(color: AppColors.primary, decoration: TextDecoration.underline),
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
          Container(width: 1, margin: const EdgeInsets.symmetric(vertical: 10), color: AppColors.line),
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
      selection:
          TextSelection.collapsed(offset: start + insert.length),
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
