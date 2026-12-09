import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/api/ShareApi.dart';
import 'package:cloudpavilion/page/tools/ShareSheet.dart';

/// 分享执行结果：剪贴板文本 + 提示文案所需的信息。
class ShareOutcome {
  final bool direct;
  final int count;
  final int failed;
  final int skipped;
  final String expiryLabel;
  final String text;

  const ShareOutcome({
    required this.direct,
    required this.count,
    required this.text,
    this.failed = 0,
    this.skipped = 0,
    this.expiryLabel = '',
  });

  bool get isEmpty => text.isEmpty;

  /// 统一提示文案：分享链接与直链的区别只说一次，避免各处措辞不一致。
  String toast() {
    final parts = <String>[];
    if (direct) {
      parts.add(count > 1 ? '已复制 $count 条直链' : '直链已复制');
      if (expiryLabel.isNotEmpty) parts.add('有效至 $expiryLabel');
    } else {
      parts.add(count > 1 ? '已创建 $count 个分享链接' : '分享链接已创建');
      parts.add('已复制');
    }
    var out = parts.join('，');
    if (failed > 0) out += '，$failed 个失败';
    if (skipped > 0) out += '，跳过 $skipped 个文件夹';
    return out;
  }
}

/// 按用户在分享弹窗里的选择执行分享。
///
/// - 直链：`POST /api/v4/file/url`，返回带签名、有时效的地址，复制后可被任何人直接下载；
/// - 分享链接：创建 Cloudreve 分享（可设密码 / 有效期 / 下载次数），复制 /s/xxx 页面地址。
///
/// [uris] 只应包含文件（调用方负责剔除文件夹），[skipped] 仅用于提示。
Future<ShareOutcome> executeShare({
  required List<String> uris,
  required ShareParams params,
  required String siteUrl,
  int skipped = 0,
}) async {
  final plain = uris.where((e) => e.trim().isNotEmpty).toList();
  if (plain.isEmpty) {
    return ShareOutcome(
        direct: params.directLink, count: 0, skipped: skipped, text: '');
  }

  if (params.directLink) {
    final links = await FileApi.createDirectLinks(plain);
    return ShareOutcome(
      direct: true,
      count: links.urls.length,
      text: links.clipboardText,
      skipped: skipped,
      expiryLabel: links.expiryLabel,
    );
  }

  final links = <String>[];
  var failed = 0;
  for (final uri in plain) {
    try {
      final path = await ShareApi.createShare(
        uri,
        isPrivate: params.password.isNotEmpty,
        expireSeconds: params.expireSeconds,
        password: params.password.isEmpty ? null : params.password,
        remainDownloads: params.remainDownloads,
      );
      links.add(ShareApi.buildFullUrl(siteUrl, path));
    } catch (_) {
      failed++;
    }
  }
  return ShareOutcome(
    direct: false,
    count: links.length,
    failed: failed,
    skipped: skipped,
    text: links.join('\n'),
  );
}
