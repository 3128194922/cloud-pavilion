import 'dart:convert';

import 'package:cloudpavilion/util/SpUtils.dart';

/// 一条播放记录
class PlaybackEntry {
  final Duration position;
  final Duration duration;
  final DateTime updatedAt;

  const PlaybackEntry({
    required this.position,
    required this.duration,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'p': position.inMilliseconds,
        'd': duration.inMilliseconds,
        't': updatedAt.millisecondsSinceEpoch,
      };

  static PlaybackEntry fromJson(Map<String, dynamic> json) => PlaybackEntry(
        position: Duration(milliseconds: (json['p'] as num?)?.toInt() ?? 0),
        duration: Duration(milliseconds: (json['d'] as num?)?.toInt() ?? 0),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
            (json['t'] as num?)?.toInt() ?? 0),
      );
}

/// 在线视频播放进度记录（本机 SharedPreferences，不引入数据库依赖）。
///
/// - key = 站点 + 文件 URI，切站点 / 切账号互不干扰；
/// - 最多保留 [maxEntries] 条，超过 [maxAge] 的自动丢弃；
/// - 只在「看进去了一点、又没看完」的区间内自动续播（见 [resumeOf]）。
class PlaybackHistory {
  PlaybackHistory._();

  static const String prefKey = 'video_playback_history_v1';

  /// 记录条数上限
  static const int maxEntries = 200;

  /// 记录保留时长
  static const Duration maxAge = Duration(days: 30);

  /// 小于这个位置不值得续播（刚点开就退出的不算）
  static const Duration minPosition = Duration(seconds: 10);

  /// 距结尾小于这个余量视为「已看完」
  static const Duration tailMargin = Duration(seconds: 10);

  /// 时钟注入点（测试用）
  static DateTime Function() clock = DateTime.now;

  static String keyOf(String site, String uri) =>
      '${site.isEmpty ? 'default' : site}|$uri';

  /// 读取全部记录（顺带清理过期项；不写回，避免读放大 IO）
  static Future<Map<String, PlaybackEntry>> loadAll({DateTime? now}) async {
    final at = now ?? clock();
    final raw = await SpUtils.getString(prefKey);
    if (raw.isEmpty) return <String, PlaybackEntry>{};
    final result = <String, PlaybackEntry>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return result;
      decoded.forEach((key, value) {
        if (value is! Map) return;
        final entry = PlaybackEntry.fromJson(Map<String, dynamic>.from(value));
        if (at.difference(entry.updatedAt) > maxAge) return;
        result[key.toString()] = entry;
      });
    } catch (_) {}
    return result;
  }

  /// 写入 / 更新一条记录
  static Future<void> save({
    required String site,
    required String uri,
    required Duration position,
    required Duration duration,
    DateTime? now,
  }) async {
    final at = now ?? clock();
    final all = await loadAll(now: at);
    all[keyOf(site, uri)] = PlaybackEntry(
      position: position,
      duration: duration,
      updatedAt: at,
    );
    await _persist(all, now: at);
  }

  /// 读取一条记录（已过期返回 null）
  static Future<PlaybackEntry?> get({
    required String site,
    required String uri,
    DateTime? now,
  }) async {
    final all = await loadAll(now: now);
    return all[keyOf(site, uri)];
  }

  /// 删除一条记录（播放完成 / 用户选择从头播放）
  static Future<void> remove({
    required String site,
    required String uri,
    DateTime? now,
  }) async {
    final at = now ?? clock();
    final all = await loadAll(now: at);
    if (all.remove(keyOf(site, uri)) == null) return;
    await _persist(all, now: at);
  }

  /// 清空全部记录
  static Future<void> clear() async {
    await SpUtils.remove(prefKey);
  }

  /// 该记录是否应该自动续播，返回续播位置；null 表示从头播放。
  ///
  /// 规则：
  /// - 位置不足 [minPosition] → 不续播；
  /// - 片长未知（服务端没给时长）→ 只要有 10 秒以上进度就续播；
  /// - 位置越过 `duration - tailMargin` → 视为已看完，不续播（避免「一进去就播完」）；
  /// - 位置超过当前时长（文件被替换 / 时长变短）→ clamp 到 `duration - tailMargin`。
  static Duration? resumeOf(PlaybackEntry? entry) {
    if (entry == null) return null;
    final pos = entry.position;
    final dur = entry.duration;
    if (pos < minPosition) return null;
    if (dur <= Duration.zero) return pos;
    // 太短的片子没有续播价值
    if (dur <= minPosition + tailMargin) return null;
    // 已经播到结尾（含播放完成但未来得及清除记录）
    if (pos >= dur - const Duration(seconds: 2)) return null;
    final maxPos = dur - tailMargin;
    if (pos > maxPos) return maxPos; // 越界收敛，绝不 seek 到时长之外
    return pos;
  }

  /// 秒 → mm:ss（用于「已从 12:34 继续播放」提示）
  static String formatPosition(Duration d) {
    if (d.isNegative) d = Duration.zero;
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  /// 落盘：淘汰过期 + 按最近更新保留 [maxEntries] 条
  static Future<void> _persist(
    Map<String, PlaybackEntry> all, {
    required DateTime now,
  }) async {
    all.removeWhere((_, e) => now.difference(e.updatedAt) > maxAge);
    if (all.length > maxEntries) {
      final keys = all.keys.toList()
        ..sort((a, b) => all[b]!.updatedAt.compareTo(all[a]!.updatedAt));
      for (final key in keys.skip(maxEntries)) {
        all.remove(key);
      }
    }
    final json = <String, dynamic>{};
    all.forEach((key, entry) => json[key] = entry.toJson());
    await SpUtils.setString(prefKey, jsonEncode(json));
  }
}
