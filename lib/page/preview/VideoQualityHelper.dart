import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/page/preview/InitialQualityPlan.dart';
import 'package:cloudpavilion/page/preview/VideoTrackHelper.dart';
import 'package:cloudpavilion/util/SpUtils.dart';
import 'package:cloudpavilion/util/TokenManager.dart';
import 'package:cloudpavilion/util/VideoQualityCache.dart';

/// 一次画质清单请求的结果。
///
/// 原先用 `static String lastError` 传错误信息：多个页面/并发请求会互相覆盖，
/// A 请求的失败原因可能被 B 请求写成空串。改成每次请求返回独立结果对象。
class VideoQualityResult {
  final Map<String, dynamic> data;
  final String error;
  final bool fromCache;

  const VideoQualityResult({
    this.data = const {},
    this.error = '',
    this.fromCache = false,
  });

  bool get isEmpty => data.isEmpty;
  bool get hasError => error.isNotEmpty;

  /// 界面提示文案：没有具体原因时给兜底
  String get errorText => error.isEmpty ? '服务端没有返回画质数据' : error;
}

/// 视频画质选择与转码等待。
/// 服务端按源分辨率给出可下探的档位（1080p/720p/480p/360p，严格低于源），
/// 首次选择某档时由服务端用 ffmpeg 转 HLS，转完缓存复用。
class VideoQualityHelper {
  /// 拉取画质清单（含每档状态与播放地址）。
  ///
  /// 走 [VideoQualityCache]：同一站点 + URI 在 TTL 内只打一次网络请求，
  /// 并发调用合并；失败结果不缓存，下次仍会重试。
  /// [forceRefresh] 用于转码进度轮询等必须拿最新状态的场景。
  static Future<VideoQualityResult> load(
    String uri, {
    bool forceRefresh = false,
    Future<Map<String, dynamic>> Function(String uri)? loader,
  }) async {
    final site = await SpUtils.getString('CurrentBaseUrl');
    if (!forceRefresh) {
      final hit = VideoQualityCache.peek(site, uri);
      if (hit != null) {
        return VideoQualityResult(data: hit, fromCache: true);
      }
    }
    final fetch = loader ?? FileApi.videoQualities;
    try {
      final data = await VideoQualityCache.share(site, uri, () => fetch(uri));
      if (data.isEmpty) {
        return const VideoQualityResult(error: '服务端未返回画质数据');
      }
      VideoQualityCache.put(site, uri, data);
      return VideoQualityResult(data: data);
    } catch (e) {
      return VideoQualityResult(error: _describe(e));
    }
  }

  static String _describe(Object e) {
    if (e is DioException) {
      final code = e.response?.statusCode;
      final data = e.response?.data;
      if (data is Map && data['msg'] != null) {
        return 'HTTP $code · ${data['msg']}（code ${data['code']}）';
      }
      final detail = data?.toString();
      if (detail != null && detail.isNotEmpty && detail.length < 200) {
        return 'HTTP $code · $detail';
      }
      return 'HTTP $code · ${e.message ?? e.type.name}';
    }
    final s = e.toString();
    return s.length > 200 ? '${s.substring(0, 200)}…' : s;
  }

  /// 失败详情弹窗（可长按复制，便于反馈问题）
  static Future<void> showError(BuildContext context, String message) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1C1C1E),
        title: const Text('画质信息获取失败',
            style: TextStyle(color: Colors.white, fontSize: 16)),
        content: SingleChildScrollView(
          child: SelectableText(
            message,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 画质面板的条目列表（原画 + 服务端档位）。
  ///
  /// 纯函数，便于单元测试「source_url 为空时原画置灰」。
  static List<Map<String, dynamic>> options(Map<String, dynamic> data) {
    final list = <Map<String, dynamic>>[];
    final sourceUrl = data['source_url']?.toString() ?? '';
    final masterUrl = data['master_url']?.toString().trim() ?? '';
    final srcHeight = (data['height'] as num?)?.toInt() ?? 0;
    final sourceUsable = sourceUrl.isNotEmpty;
    if (masterUrl.isNotEmpty) {
      list.add({
        'id': 'auto',
        'label': InitialQualityPlan.automaticLabel,
        'height': srcHeight,
        'status': 'ready',
        'url': masterUrl,
        'note': '按网络自动选择清晰度',
      });
    }
    list.add({
      'id': 'source',
      'label': InitialQualityPlan.sourceLabel,
      'height': srcHeight,
      'status': sourceUsable ? 'ready' : 'unavailable',
      'url': sourceUrl,
      'note':
          sourceUsable ? (srcHeight > 0 ? '$srcHeight P' : '源文件') : '源文件直链不可用',
      'disabled': !sourceUsable,
    });
    for (final raw in (data['qualities'] as List?) ?? const []) {
      if (raw is! Map) continue;
      list.add(Map<String, dynamic>.from(raw));
    }
    return list;
  }

  /// 弹出画质选择面板，返回用户选中的条目（含 url / height / label / status）
  ///
  /// 「原画」依赖服务端返回的 `source_url`；为空时该档位**置灰不可点**，
  /// 避免用户选中后拿到空地址、播放器重建失败黑屏。
  static Future<Map<String, dynamic>?> pick(
    BuildContext context,
    Map<String, dynamic> data, {
    required String currentLabel,
  }) {
    final list = options(data);

    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('画质',
                      style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                ),
              ),
              for (final item in list) _pickTile(ctx, item, currentLabel),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  /// 单个档位行：不可用（如原画直链为空）时置灰且不可点
  static Widget _pickTile(
    BuildContext ctx,
    Map<String, dynamic> item,
    String currentLabel,
  ) {
    final disabled = item['disabled'] == true;
    final selected = item['label'] == currentLabel;
    final color = disabled
        ? Colors.white30
        : (selected ? const Color(0xFF4C8DFF) : Colors.white);
    return ListTile(
      dense: true,
      enabled: !disabled,
      onTap: disabled ? null : () => Navigator.of(ctx).pop(item),
      title: Text(
        '${item['label']}',
        style: TextStyle(
          color: color,
          fontSize: 14,
          fontWeight:
              selected && !disabled ? FontWeight.w600 : FontWeight.normal,
        ),
      ),
      subtitle: Text(
        _statusText(item),
        style: TextStyle(
          color: disabled ? Colors.white24 : Colors.white54,
          fontSize: 11,
        ),
      ),
      trailing: selected && !disabled
          ? const Icon(Icons.check, color: Color(0xFF4C8DFF), size: 18)
          : (disabled
              ? const Icon(Icons.block, color: Colors.white24, size: 16)
              : null),
    );
  }

  static String _statusText(Map<String, dynamic> item) {
    final note = item['note']?.toString();
    if (note != null && note.isNotEmpty) return note;
    final status = item['status']?.toString() ?? '';
    final progress = (item['progress'] as num?)?.toInt() ?? 0;
    switch (status) {
      case 'unavailable':
        return '地址不可用';
      case 'ready':
        return '已就绪';
      case 'streaming':
        // 边转边播：立即可看，后台继续转
        final playable = (item['playable'] as num?)?.toDouble() ?? 0;
        final dur = (item['duration'] as num?)?.toDouble() ?? 0;
        if (playable > 0 && dur > 0) {
          return '边转边播 · 可看 ${_mmss(playable)} / 共 ${_mmss(dur)}';
        }
        return '边转边播 · 转码 $progress%';
      case 'running':
        return '转码中 $progress%';
      case 'queued':
        return '排队中';
      case 'failed':
        return '转码失败：${item['error'] ?? '未知错误'}';
      default:
        return '首次播放需转码';
    }
  }

  /// 秒 → 分:秒
  static String _mmss(double seconds) {
    final total = seconds.round();
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// 该档位是否可以直接播放（ready 或 streaming）
  static bool isPlayable(Map<String, dynamic> item) {
    final status = item['status']?.toString() ?? '';
    final url = item['url']?.toString() ?? '';
    return (status == 'ready' || status == 'streaming') && url.isNotEmpty;
  }

  /// 档位估算码率（字节/秒），用于把「已缓冲时长增速」换算成下载速度。
  ///
  /// 优先用服务端返回的 `bandwidth`（HLS BANDWIDTH，单位 bit/s），
  /// 没有就回退按高度估算的 [_bitrateForHeight]。
  static double bytesPerSecondOf(Map<String, dynamic>? item, int height) {
    final bandwidth = (item?['bandwidth'] as num?)?.toDouble() ?? 0;
    if (bandwidth > 0) return bandwidth / 8;
    return _bitrateForHeight(height);
  }

  /// 档位对应的目标码率（字节/秒），服务端没给 bandwidth 时使用
  static double _bitrateForHeight(int height) {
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

  /// 确保目标档位可用；需要转码时弹进度框并轮询，返回带 url 的条目。
  static Future<Map<String, dynamic>?> ensureReady(
    BuildContext context,
    String uri,
    Map<String, dynamic> item,
  ) async {
    if (item['id'] == 'source' || isPlayable(item)) {
      return item;
    }

    final height = (item['height'] as num?)?.toInt() ?? 0;
    if (height <= 0) return item;

    final progress = ValueNotifier<int>(0);
    final label = item['label']?.toString() ?? '$height';

    if (context.mounted) {
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _TranscodeDialog(progress: progress, label: label),
      );
    }

    try {
      var data = await FileApi.requestTranscode(uri, height);
      for (var i = 0; i < 600; i++) {
        final q = _find(data, height);
        final status = q?['status']?.toString() ?? '';
        progress.value = (q?['progress'] as num?)?.toInt() ?? 0;

        // 边转边播：首个分片出来就返回，剩余部分在后台继续转
        if (q != null && isPlayable(q)) return q;
        if (status == 'failed') {
          throw Exception(q?['error'] ?? '转码失败');
        }
        await Future.delayed(const Duration(seconds: 2));
        // 转码进度必须拿最新状态，绕过缓存
        data = (await load(uri, forceRefresh: true)).data;
      }
      throw Exception('转码超时，请稍后再试');
    } finally {
      progress.dispose();
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }
  }

  static Map<String, dynamic>? _find(Map<String, dynamic> data, int height) {
    for (final raw in (data['qualities'] as List?) ?? const []) {
      if (raw is! Map) continue;
      if ((raw['height'] as num?)?.toInt() == height) {
        return Map<String, dynamic>.from(raw);
      }
    }
    return null;
  }

  /// 用给定地址新建播放器，并把进度 / 播放状态接续过去
  static Future<VideoPlayerController> buildController(
    String url, {
    required Duration position,
    required bool play,
    required Duration clampTo,
    Future<ClosedCaptionFile>? closedCaptionFile,
    Map<String, String>? httpHeaders,
  }) async {
    var headers = httpHeaders;
    if (headers == null) {
      String? token;
      try {
        token = await TokenManager.getAccessToken();
      } catch (_) {}
      headers = token == null || token.isEmpty
          ? const {}
          : {'Authorization': 'Bearer $token'};
    }

    final controller = VideoPlayerController.networkUrl(
      Uri.parse(url),
      httpHeaders: headers,
      closedCaptionFile: closedCaptionFile,
    );
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      rethrow;
    }

    final newDuration = controller.value.duration > Duration.zero
        ? controller.value.duration
        : clampTo;
    final resume = VideoTrackHelper.resumePlan(
      position: position,
      wasPlaying: play,
      targetDuration: newDuration,
    );
    if (resume.position > Duration.zero) {
      await controller.seekTo(resume.position);
    }
    if (resume.play) {
      await controller.play();
    }
    return controller;
  }
}

class _TranscodeDialog extends StatelessWidget {
  final ValueNotifier<int> progress;
  final String label;

  const _TranscodeDialog({required this.progress, required this.label});

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF1C1C1E),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('正在准备 $label',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            const Text('边转边播：首个分段生成后立即开始播放，无需等待整片转完',
                style: TextStyle(color: Colors.white54, fontSize: 12)),
            const SizedBox(height: 14),
            ValueListenableBuilder<int>(
              valueListenable: progress,
              builder: (_, value, __) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: value <= 0 ? null : value / 100.0,
                      minHeight: 6,
                      backgroundColor: Colors.white12,
                      valueColor:
                          const AlwaysStoppedAnimation(Color(0xFF4C8DFF)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(value <= 0 ? '准备中…' : '$value%',
                      style:
                          const TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
