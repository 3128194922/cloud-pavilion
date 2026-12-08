import 'package:cloudpavilion/util/SpUtils.dart';

/// 在线视频默认画质偏好。
///
/// 首次打开任意在线视频时，按该偏好选流。
/// '自动' 交给 HLS master 做自适应；服务端不支持时回退原画。
class VideoPrefs {
  static const String key = 'video_default_quality';
  static const String automatic = '自动';

  /// 可选档位，顺序即展示顺序
  static const List<String> qualities = <String>[
    automatic,
    '原画',
    '1080p',
    '720p',
    '480p',
    '360p',
  ];

  /// 默认值保持「原画」，不改变既有用户行为；想要 ABR 的用户需显式选「自动」。
  static const String fallback = '原画';

  static Future<String> getDefaultQuality() async {
    final v = await SpUtils.getString(key, fallback);
    return qualities.contains(v) ? v : fallback;
  }

  static Future<void> setDefaultQuality(String value) async {
    await SpUtils.setString(key, value);
  }

  /// 档位名 → 高度；自动 / 原画返回 0
  static int heightOf(String label) {
    if (label == '原画') return 0;
    return int.tryParse(label.replaceAll('p', '')) ?? 0;
  }
}
