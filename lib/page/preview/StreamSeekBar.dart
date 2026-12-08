import 'package:flutter/material.dart';

/// 支持「已缓存区间」的进度条。
///
/// 边转边播时播放器的 duration 只等于已生成分片的长度（可能只有几十秒），
/// 直接用 Slider 会出现「进度条只有几秒」。这里把时间轴拆成三段：
///   - 总时长 totalMs：源视频真实长度，作为整条轨道
///   - 已缓存 availableMs：服务端已转好、可无缝播放的部分
///   - 已播放 positionMs
class StreamSeekBar extends StatelessWidget {
  final double positionMs;
  final double totalMs;
  final double availableMs;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final Color activeColor;
  final Color availableColor;
  final Color inactiveColor;

  const StreamSeekBar({
    super.key,
    required this.positionMs,
    required this.totalMs,
    required this.availableMs,
    this.onChanged,
    this.onChangeEnd,
    this.activeColor = Colors.white,
    this.availableColor = const Color(0x66FFFFFF),
    this.inactiveColor = const Color(0x33FFFFFF),
  });

  double get _max => totalMs > 0 ? totalMs : 1.0;

  double _clamp(double v) => v.clamp(0.0, _max);

  void _emit(Offset local, double width, {required bool end}) {
    if (width <= 0) return;
    final ratio = (local.dx / width).clamp(0.0, 1.0);
    final v = ratio * _max;
    if (end) {
      onChangeEnd?.call(v);
    } else {
      onChanged?.call(v);
    }
  }

  @override
  Widget build(BuildContext context) {
    final played = _clamp(positionMs) / _max;
    final cached = _clamp(availableMs <= 0 ? positionMs : availableMs) / _max;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => _emit(d.localPosition, width, end: true),
          onHorizontalDragStart: (d) => _emit(d.localPosition, width, end: false),
          onHorizontalDragUpdate: (d) => _emit(d.localPosition, width, end: false),
          onHorizontalDragEnd: (_) {
            // 拖动结束时用当前位置落点
            final last = _clamp(positionMs) / _max;
            onChangeEnd?.call(last * _max);
          },
          child: SizedBox(
            height: 26,
            child: CustomPaint(
              painter: _SeekPainter(
                played: played,
                cached: cached.clamp(played, 1.0),
                activeColor: activeColor,
                availableColor: availableColor,
                inactiveColor: inactiveColor,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SeekPainter extends CustomPainter {
  final double played;
  final double cached;
  final Color activeColor;
  final Color availableColor;
  final Color inactiveColor;

  _SeekPainter({
    required this.played,
    required this.cached,
    required this.activeColor,
    required this.availableColor,
    required this.inactiveColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const barHeight = 3.0;
    final cy = size.height / 2;
    final rect = Rect.fromLTWH(0, cy - barHeight / 2, size.width, barHeight);
    final r = Radius.circular(barHeight / 2);

    final paint = Paint()..style = PaintingStyle.fill;

    // 全时长轨道
    paint.color = inactiveColor;
    canvas.drawRRect(RRect.fromRectAndRadius(rect, r), paint);

    // 已缓存（已转码可就绪）区间
    if (cached > 0) {
      paint.color = availableColor;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, rect.top, size.width * cached, barHeight),
          r,
        ),
        paint,
      );
    }

    // 已播放区间
    if (played > 0) {
      paint.color = activeColor;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, rect.top, size.width * played, barHeight),
          r,
        ),
        paint,
      );
    }

    // 滑块
    final thumbX = (size.width * played).clamp(3.0, size.width - 3.0);
    canvas.drawCircle(Offset(thumbX, cy), 6, Paint()..color = activeColor);
  }

  @override
  bool shouldRepaint(_SeekPainter old) =>
      old.played != played ||
      old.cached != cached ||
      old.activeColor != activeColor;
}
