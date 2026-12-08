import 'package:cloudpavilion/util/SpUtils.dart';

/// 在线视频默认画质偏好。
///
/// 首次打开任意在线视频时，自动切到该档位；'原画' 表示不做切换。
class VideoPrefs {
  static const String key = 'video_default_quality';

  /// 可选档位，顺序即展示顺序
  static const List<String> qualities = <String>[
    '原画',
    '1080p',
    '720p',
    '480p',
    '360p',
  ];

  static Future<String> getDefaultQuality() async {
    final v = await SpUtils.getString(key, '原画');
    return qualities.contains(v) ? v : '原画';
  }

  static Future<void> setDefaultQuality(String value) async {
    await SpUtils.setString(key, value);
  }

  /// 档位名 → 高度；原画返回 0
  static int heightOf(String label) {
    if (label == '原画') return 0;
    return int.tryParse(label.replaceAll('p', '')) ?? 0;
  }
}
