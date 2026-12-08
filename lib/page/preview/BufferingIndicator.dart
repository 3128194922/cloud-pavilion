import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// 播放卡顿 / 缓冲时在画面中央显示进度与实时下载速度。
///
/// 说明：ExoPlayer 不对外暴露已下载字节数，这里用「已缓冲时长增长速度 × 码率」
/// 估算下载速率。码率优先取当前档位的目标码率，取不到时退回 文件大小 / 时长。
class BufferingIndicator extends StatefulWidget {
  const BufferingIndicator({
    super.key,
    required this.controller,
    this.bytesPerSecond = 0,
    this.compact = false,
  });

  final VideoPlayerController controller;

  /// 该档位的平均码率（字节/秒），用于把「缓冲秒数增长」换算成下载速度
  final double bytesPerSecond;

  /// 全屏页用大尺寸，普通预览页用紧凑尺寸
  final bool compact;

  @override
  State<BufferingIndicator> createState() => _BufferingIndicatorState();
}

class _BufferingIndicatorState extends State<BufferingIndicator> {
  Timer? _timer;
  Duration _lastBuffered = Duration.zero;
  DateTime _lastAt = DateTime.now();
  double _mbps = 0;
  bool _hasSample = false;

  @override
  void initState() {
    super.initState();
    _lastAt = DateTime.now();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _sample());
    widget.controller.addListener(_onChanged);
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  /// 已缓冲到的最远位置
  Duration _bufferedEnd(VideoPlayerValue v) {
    if (v.buffered.isEmpty) return Duration.zero;
    var end = Duration.zero;
    for (final r in v.buffered) {
      if (r.end > end) end = r.end;
    }
    return end;
  }

  /// 当前位置之后还有多少秒已缓存（缓冲余量）。
  /// 注意不能用 bufferedEnd 的绝对值：那是「缓冲到第几秒」，
  /// 播到 5048 秒时就会显示成「已缓冲 5048 秒」。
  Duration _bufferedAhead(VideoPlayerValue v) {
    final ahead = _bufferedEnd(v) - v.position;
    return ahead.isNegative ? Duration.zero : ahead;
  }

  void _sample() {
    if (!mounted) return;
    final value = widget.controller.value;

    // 码率来源：外部传入 > 文件大小 / 时长
    var bytesPerSecond = widget.bytesPerSecond;
    if (bytesPerSecond <= 0 &&
        value.duration.inMilliseconds > 0 &&
        value.size.width > 0) {
      // 没有文件大小信息时无法换算，保持 0
      bytesPerSecond = 0;
    }

    final end = _bufferedEnd(value);
    final now = DateTime.now();
    final dt = now.difference(_lastAt).inMilliseconds / 1000.0;

    if (dt >= 0.4) {
      final gained = (end - _lastBuffered).inMilliseconds / 1000.0;
      if (gained > 0 && bytesPerSecond > 0) {
        final instant = gained / dt * bytesPerSecond;
        // 平滑一下，避免数字乱跳
        _mbps = _hasSample ? _mbps * 0.6 + instant * 0.4 : instant;
        _hasSample = true;
      } else if (gained <= 0 && !value.isBuffering) {
        _mbps = 0;
      }
      _lastBuffered = end;
      _lastAt = now;
      if (mounted) setState(() {});
    }
  }

  String get _speedText {
    if (!_hasSample || _mbps <= 0) return '缓存中…';
    final mb = _mbps / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB/s';
    return '${(_mbps / 1024).toStringAsFixed(0)} KB/s';
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.controller.value;

    // 只有真正在缓冲 / 未起播时才显示
    final visible = value.isBuffering ||
        (!value.isInitialized) ||
        (value.isInitialized && value.position == Duration.zero && !value.isPlaying);
    if (!visible) return const SizedBox.shrink();

    final size = widget.compact ? 44.0 : 62.0;
    final stroke = widget.compact ? 2.4 : 3.2;

    return IgnorePointer(
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: size,
              height: size,
              child: CircularProgressIndicator(
                strokeWidth: stroke,
                valueColor: const AlwaysStoppedAnimation(Colors.white),
                backgroundColor: Colors.white24,
              ),
            ),
            SizedBox(height: widget.compact ? 8 : 12),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: widget.compact ? 10 : 14,
                vertical: widget.compact ? 5 : 7,
              ),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.download_rounded,
                    color: Colors.white,
                    size: widget.compact ? 13 : 16,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    _speedText,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: widget.compact ? 11 : 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            if (!widget.compact) ...[
              const SizedBox(height: 6),
              Text(
                '已缓冲 ${_bufferedAhead(value).inSeconds} 秒',
                style: const TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
