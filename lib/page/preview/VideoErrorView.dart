import 'package:flutter/material.dart';

/// 视频无法在线播放时的兜底界面。
///
/// 要求：不能黑屏 —— 必须说清「为什么放不了」，并给两条出路：
/// 重试（换直链/清缓存后重新初始化）、下载后用本地播放器看。
class VideoErrorView extends StatelessWidget {
  const VideoErrorView({
    super.key,
    this.message,
    required this.onRetry,
    required this.onDownload,
  });

  /// 失败原因（可为空，空时用兜底文案）
  final String? message;

  final VoidCallback onRetry;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.play_disabled_outlined,
                  color: Colors.white70, size: 40),
              const SizedBox(height: 12),
              const Text(
                '这个视频无法在线播放',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                (message ?? '').isEmpty
                    ? '播放器初始化失败，可能是编码格式不受支持'
                    : message!,
                textAlign: TextAlign.center,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    onPressed: onRetry,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('重试'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Colors.white30),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FilledButton.icon(
                    onPressed: onDownload,
                    icon: const Icon(Icons.download_outlined, size: 16),
                    label: const Text('下载后播放'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
