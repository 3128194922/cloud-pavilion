/// 首次打开视频时「到底播哪个流」的决策结果。
///
/// 背景（P0 体验问题）：原实现是「先按原画创建播放器并 play()，
/// 再异步读默认画质偏好、再拉清单、再切档」，结果默认 720p 的用户
/// 一定会多拉一次原画流（起播后立刻被销毁），既慢又费流量。
///
/// 现在把决策提前：先确定目标档位，再**只创建一次**控制器。
/// 决策逻辑单独抽成纯函数（无 Flutter 依赖），便于单元测试断言
/// 「默认 720p 时不会请求原画地址」。
class InitialQualityPlan {
  static const String automaticLabel = '自动';
  static const String sourceLabel = '原画';

  /// 最终播放地址
  final String url;

  /// 播放中显示的档位名（'原画' / '720p' / …）
  final String label;

  /// 档位高度；原画为源视频高度（未知时 0）
  final int height;

  /// 是否回落到原画（源文件直链）
  final bool isSource;

  /// 选中档位的原始条目（含 bandwidth 等字段，供码率估算使用）
  final Map<String, dynamic> item;

  /// 本次决策过程中拉到的画质清单（原画回落时为空，交由面板按需拉取）
  final Map<String, dynamic> qualities;

  const InitialQualityPlan({
    required this.url,
    required this.label,
    required this.height,
    required this.isSource,
    this.item = const {},
    this.qualities = const {},
  });

  bool get hasUrl => url.isNotEmpty;

  /// 决策入口。
  ///
  /// - [preferredLabel] 为 `'自动'` 且响应有 `master_url` 时播放 master；
  /// - [preferredLabel] 为 `'原画'` 时不请求画质清单（少一次网络往返）；
  /// - 目标档位不可播（转码中 / 状态失败 / url 为空）时回落到原画；
  /// - 拉清单失败不阻塞播放，直接走原画。
  static Future<InitialQualityPlan> resolve({
    required String preferredLabel,
    required Future<Map<String, dynamic>> Function() loadQualities,
    required Future<String> Function() loadSourceUrl,
  }) async {
    Map<String, dynamic> data = const {};
    if (preferredLabel != sourceLabel) {
      try {
        data = await loadQualities();
      } catch (_) {
        data = const {};
      }
      if (preferredLabel == automaticLabel) {
        final masterUrl = data['master_url']?.toString().trim() ?? '';
        if (masterUrl.isNotEmpty) {
          final height = (data['height'] as num?)?.toInt() ?? 0;
          return InitialQualityPlan(
            url: masterUrl,
            label: automaticLabel,
            height: height,
            isSource: false,
            item: {
              'id': 'auto',
              'label': automaticLabel,
              'height': height,
              'status': 'ready',
              'url': masterUrl,
              'note': '按网络自动选择清晰度',
            },
            qualities: data,
          );
        }
      } else {
        final target = findPlayable(data, preferredLabel);
        if (target != null) {
          return InitialQualityPlan(
            url: target['url'].toString(),
            label: target['label']?.toString() ?? preferredLabel,
            height: (target['height'] as num?)?.toInt() ?? 0,
            isSource: false,
            item: target,
            qualities: data,
          );
        }
      }
    }
    final sourceUrl = await loadSourceUrl();
    return InitialQualityPlan(
      url: sourceUrl,
      label: sourceLabel,
      height: (data['height'] as num?)?.toInt() ?? 0,
      isSource: true,
      qualities: data,
    );
  }

  /// 在清单里找指定档位，且必须**真能播**（ready / streaming 且有地址）
  static Map<String, dynamic>? findPlayable(
    Map<String, dynamic> data,
    String label,
  ) {
    for (final raw in (data['qualities'] as List?) ?? const []) {
      if (raw is! Map) continue;
      if (raw['label']?.toString() != label) continue;
      final status = raw['status']?.toString() ?? '';
      final url = raw['url']?.toString() ?? '';
      if ((status == 'ready' || status == 'streaming') && url.isNotEmpty) {
        return Map<String, dynamic>.from(raw);
      }
      return null; // 同名档位但当前不可播：不再往下找，直接原画
    }
    return null;
  }

  /// 最高的可播转码档（不含原画）。原画解不了时用它兜底，例如 10bit 片源。
  static Map<String, dynamic>? bestPlayable(Map<String, dynamic> data) {
    Map<String, dynamic>? best;
    var bestHeight = -1;
    for (final raw in (data['qualities'] as List?) ?? const []) {
      if (raw is! Map) continue;
      if (raw['id']?.toString() == 'source') continue;
      final status = raw['status']?.toString() ?? '';
      final url = raw['url']?.toString() ?? '';
      if (status != 'ready' && status != 'streaming') continue;
      if (url.isEmpty) continue;
      final height = (raw['height'] as num?)?.toInt() ?? 0;
      if (height > bestHeight) {
        bestHeight = height;
        best = Map<String, dynamic>.from(raw);
      }
    }
    return best;
  }
}
