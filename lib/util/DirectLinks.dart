/// 直链（Cloudreve `POST /api/v4/file/url` 的返回结果）。
///
/// 服务端返回的是**带签名、有时效**的临时直链（默认 1 小时），
/// 不是永久公开地址，因此界面上必须把失效时间一并告诉用户。
class DirectLinks {
  final List<String> urls;
  final DateTime? expires;

  const DirectLinks({required this.urls, this.expires});

  bool get isEmpty => urls.isEmpty;

  /// 复制到剪贴板的内容：多个链接按行分开，便于粘贴到微信/记事本。
  String get clipboardText => urls.join('\n');

  /// 「有效至 12-09 11:02」，取不到失效时间时返回空串。
  String get expiryLabel => formatExpiry(expires);

  static String formatExpiry(DateTime? expires) {
    if (expires == null) return '';
    final local = expires.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  /// 批量取直链时按服务端上限切块（默认上限 100，留余量取 50）。
  static List<List<T>> chunk<T>(List<T> items, int size) {
    if (size <= 0) return [items];
    final out = <List<T>>[];
    for (var i = 0; i < items.length; i += size) {
      final end = i + size < items.length ? i + size : items.length;
      out.add(items.sublist(i, end));
    }
    return out;
  }

  /// 复制成功后的提示文案。
  String toastText() {
    final n = urls.length;
    final head = n > 1 ? '已复制 $n 条直链' : '直链已复制';
    final exp = expiryLabel;
    return exp.isEmpty ? head : '$head（有效至 $exp）';
  }
}
