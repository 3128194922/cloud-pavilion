import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// Flutter-rendered WebVTT captions shared by inline and fullscreen playback.
class VideoCaptionOverlay extends StatelessWidget {
  final VideoPlayerController controller;
  final double bottom;
  final double horizontalPadding;

  const VideoCaptionOverlay({
    super.key,
    required this.controller,
    this.bottom = 24,
    this.horizontalPadding = 20,
  });

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: horizontalPadding,
      right: horizontalPadding,
      bottom: bottom,
      child: IgnorePointer(
        child: ValueListenableBuilder<VideoPlayerValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            final text = value.caption.text.trim();
            if (text.isEmpty) return const SizedBox.shrink();
            final width = MediaQuery.sizeOf(context).width;
            final fontSize = (width * 0.04).clamp(16.0, 28.0).toDouble();
            return Center(
              child: Container(
                constraints: BoxConstraints(
                  maxWidth:
                      (width - horizontalPadding * 2).clamp(0, 920).toDouble(),
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: fontSize,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                    shadows: const [
                      Shadow(
                        color: Colors.black87,
                        blurRadius: 2,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
