import 'package:flutter/foundation.dart' show visibleForTesting;

/// 在线视频画质清单的**进程内**缓存（站点 + URI 维度，短 TTL）。
///
/// 背景：画质清单原来在「预取 / 打开画质面板 / 应用默认画质 / 全屏页预取」
/// 四处各自请求，一次进入视频会打 2~3 次 `/file/video/qualities`。
/// 服务端每次都要读转码状态，重复请求既慢又浪费流量。
///
/// 这里统一成一处缓存：
/// - 命中条件 = 同一站点、同一 URI、未超过 [ttl]；
/// - 同一 key 的并发请求合并成一次（[share]）；
/// - 文件编辑 / 重命名 / 删除按 URI 失效，账号切换 / 登出全清。
class VideoQualityCache {
  VideoQualityCache._();

  /// 清单 TTL：转码状态变化不频繁，45 秒足够覆盖「进入视频 → 打开面板」的操作。
  static Duration ttl = const Duration(seconds: 45);

  /// 时钟注入点（测试用）
  static DateTime Function() clock = DateTime.now;

  static final Map<String, _Entry> _entries = {};

  /// 同一 key 的在途请求，避免并发重复拉取
  static final Map<String, Future<Map<String, dynamic>>> _inflight = {};

  static String keyOf(String site, String uri) =>
      '${site.isEmpty ? 'default' : site}|$uri';

  /// 读取缓存；过期立即丢弃
  static Map<String, dynamic>? peek(String site, String uri) {
    final key = keyOf(site, uri);
    final entry = _entries[key];
    if (entry == null) return null;
    if (clock().isAfter(entry.expiresAt)) {
      _entries.remove(key);
      return null;
    }
    return entry.data;
  }

  /// 写入缓存。**空结果不缓存**：一次失败不应该让画质入口在 TTL 内一直不可用。
  static void put(String site, String uri, Map<String, dynamic> data) {
    if (data.isEmpty) return;
    _entries[keyOf(site, uri)] = _Entry(data, clock().add(ttl));
  }

  /// 合并同一 key 的并发请求：同时只有一个 [load] 真正执行。
  static Future<Map<String, dynamic>> share(
    String site,
    String uri,
    Future<Map<String, dynamic>> Function() load,
  ) {
    final key = keyOf(site, uri);
    final existing = _inflight[key];
    if (existing != null) return existing;
    final future = load().whenComplete(() {
      // 注意必须用块体：箭头函数会把 remove 的返回值（本 future 自身）
      // 当成「需要等待的 Future」，从而自我等待、永远不完成。
      _inflight.remove(key);
    });
    _inflight[key] = future;
    return future;
  }

  /// 按 URI 失效（编辑保存 / 重命名 / 删除后调用）
  static void invalidateUri(String uri) {
    final suffix = '|$uri';
    _entries.removeWhere((key, _) => key.endsWith(suffix));
    _inflight.removeWhere((key, _) => key.endsWith(suffix));
  }

  /// 全清（账号切换 / 登出）
  static void clear() {
    _entries.clear();
    _inflight.clear();
  }

  @visibleForTesting
  static int get entryCount => _entries.length;

  @visibleForTesting
  static void resetForTest() {
    _entries.clear();
    _inflight.clear();
    ttl = const Duration(seconds: 45);
    clock = DateTime.now;
  }
}

class _Entry {
  final Map<String, dynamic> data;
  final DateTime expiresAt;

  const _Entry(this.data, this.expiresAt);
}
