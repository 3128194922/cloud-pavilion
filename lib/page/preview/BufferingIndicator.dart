import 'dart:async';

import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// 用「已缓冲时长的增量」估算下载速度。
///
/// ExoPlayer 不暴露已下载字节数，只能用「缓冲秒数增长速度 × 码率」换算。
/// 惰性 HLS 下 `bufferedEnd` 在拖动进度、切档、缓冲区重排时会一步跳几千秒，
/// 直接相减会算出 6048 MB/s 这种离谱数字，因此这里对每个采样做三重校验：
/// 1. 首采样只建立基准，不产生速度；
/// 2. 位置跳变超过 [seekThreshold] 视为拖动，丢弃该窗口并重建基准；
/// 3. 单窗增量超过 [maxGainSeconds]、或折算速度超过码率 [maxRatio] 倍，一律丢弃。
class BufferSpeedMeter {
  Duration _lastEnd = Duration.zero;
  Duration _lastPos = Duration.zero;
  bool _primed = false;
  double _smoothed = 0;
  bool _hasSample = false;

  /// 单窗内可信的最大缓冲增量（秒）。真实下载 4 秒分片也不会超过这个量级。
  static const double maxGainSeconds = 12;

  /// 相对该档位码率的最大可信倍数（本机转码约 10 倍速，20 倍已属异常）。
  static const double maxRatio = 20;

  /// 位置跳变阈值，超过即认为发生了拖动。
  static const Duration seekThreshold = Duration(milliseconds: 1500);

  bool get hasSample => _hasSample;
  double get bytesPerSecond => _hasSample ? _smoothed : 0;

  /// 提交一次采样。[elapsedSeconds] 为距上次采样的真实时间。
  /// 返回本次可用的瞬时速度，0 表示本次数据不可信。
  double sample({
    required Duration bufferedEnd,
    required Duration position,
    required bool buffering,
    required double elapsedSeconds,
    required double tierBytesPerSecond,
  }) {
    if (elapsedSeconds <= 0) return 0;

    final seeked =
        (position - _lastPos).inMilliseconds.abs() > seekThreshold.inMilliseconds;
    final gained = (bufferedEnd - _lastEnd).inMilliseconds / 1000.0;

    var instant = 0.0;
    final plausible =
        _primed && !seeked && gained > 0 && gained <= maxGainSeconds;
    if (plausible && tierBytesPerSecond > 0) {
      final candidate = gained / elapsedSeconds * tierBytesPerSecond;
      if (candidate <= tierBytesPerSecond * maxRatio) {
        _smoothed = _hasSample ? _smoothed * 0.6 + candidate * 0.4 : candidate;
        _hasSample = true;
        instant = candidate;
      }
    } else if (_primed && !seeked && gained <= 0 && !buffering) {
      _smoothed = 0;
      _hasSample = false;
    }

    if (!_primed || seeked) {
      // 基准重建：本次不算速度，也别留着旧读数
      _hasSample = false;
      _smoothed = 0;
      _primed = true;
    }

    _lastEnd = bufferedEnd;
    _lastPos = position;
    return instant;
  }

  /// 播放源换了（切档 / 换集）：基准全部作废。
  void reset() {
    _lastEnd = Duration.zero;
    _lastPos = Duration.zero;
    _primed = false;
    _smoothed = 0;
    _hasSample = false;
  }
}

/// 播放卡顿 / 缓冲时在画面中央显示进度与实时下载速度。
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
  final BufferSpeedMeter _meter = BufferSpeedMeter();
  DateTime _lastAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _lastAt = DateTime.now();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _sample());
    widget.controller.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant BufferingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _meter.reset();
      _lastAt = DateTime.now();
    }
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
    final now = DateTime.now();
    final elapsed = now.difference(_lastAt).inMilliseconds / 1000.0;
    if (elapsed < 0.4) return;

    _meter.sample(
      bufferedEnd: _bufferedEnd(value),
      position: value.position,
      buffering: value.isBuffering,
      elapsedSeconds: elapsed,
      tierBytesPerSecond: widget.bytesPerSecond,
    );
    _lastAt = now;
    setState(() {});
  }

  String get _speedText {
    final bps = _meter.bytesPerSecond;
    // 超过 200 MB/s 必然是错数据（本机转码上限约 10 倍速），宁可显示「缓存中」
    if (!_meter.hasSample || bps <= 0 || bps > 200 * 1024 * 1024) {
      return '缓存中…';
    }
    final mb = bps / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB/s';
    return '${(bps / 1024).toStringAsFixed(0)} KB/s';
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
