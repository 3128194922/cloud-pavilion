import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/page/tools/ShareFlow.dart';
import 'package:cloudpavilion/page/tools/ShareSheet.dart';
import 'package:cloudpavilion/util/DirectLinks.dart';

void main() {
  group('直链结果', () {
    test('单条：提示文案与剪贴板内容', () {
      final t = DateTime(2026, 12, 9, 11, 2);
      final links = DirectLinks(
        urls: ['http://pan/api/v4/file/content/abc/x.mp4?sign=1'],
        expires: t,
      );
      expect(links.isEmpty, isFalse);
      expect(links.clipboardText, contains('sign=1'));
      expect(links.expiryLabel, '12-09 11:02');
      expect(links.toastText(), '直链已复制（有效至 12-09 11:02）');
    });

    test('多条：按行拼接并提示条数', () {
      final links = DirectLinks(
        urls: ['http://a/1', 'http://a/2', 'http://a/3'],
        expires: DateTime(2026, 1, 2, 3, 4),
      );
      expect(links.clipboardText.split('\n').length, 3);
      expect(links.toastText(), '已复制 3 条直链（有效至 01-02 03:04）');
    });

    test('没有失效时间时不显示有效期', () {
      final links = DirectLinks(urls: ['http://a/1']);
      expect(links.expiryLabel, '');
      expect(links.toastText(), '直链已复制');
    });

    test('空结果', () {
      const links = DirectLinks(urls: []);
      expect(links.isEmpty, isTrue);
      expect(links.clipboardText, '');
    });
  });

  group('分享方式提示', () {
    test('直链：单条/多条都带有效期', () {
      const one = ShareOutcome(
          direct: true, count: 1, text: 'x', expiryLabel: '12-09 11:02');
      expect(one.toast(), '直链已复制，有效至 12-09 11:02');

      const many = ShareOutcome(
          direct: true, count: 3, text: 'x', expiryLabel: '12-09 11:02');
      expect(many.toast(), '已复制 3 条直链，有效至 12-09 11:02');
    });

    test('分享链接：不说有效期', () {
      const one = ShareOutcome(direct: false, count: 1, text: 'x');
      expect(one.toast(), '分享链接已创建，已复制');

      const many = ShareOutcome(direct: false, count: 2, text: 'x');
      expect(many.toast(), '已创建 2 个分享链接，已复制');
    });

    test('失败与跳过文件夹都会提示', () {
      const o = ShareOutcome(
          direct: true, count: 2, text: 'x', failed: 1, skipped: 3,
          expiryLabel: '01-02 03:04');
      final t = o.toast();
      expect(t, contains('1 个失败'));
      expect(t, contains('跳过 3 个文件夹'));
    });
  });

  group('分享执行', () {
    test('没有文件时返回空结果，并保留所选方式', () async {
      final direct = await executeShare(
        uris: const [],
        params: const ShareParams(directLink: true),
        siteUrl: 'https://pan.example.com',
        skipped: 2,
      );
      expect(direct.isEmpty, isTrue);
      expect(direct.direct, isTrue);
      expect(direct.skipped, 2);

      final share = await executeShare(
        uris: const ['  '],
        params: const ShareParams(),
        siteUrl: 'https://pan.example.com',
      );
      expect(share.isEmpty, isTrue);
      expect(share.direct, isFalse);
    });
  });

  group('批量切块', () {
    List<int> range(int n) => List.generate(n, (i) => i);

    test('整除与不整除都正确', () {
      expect(DirectLinks.chunk(range(100), 50).map((e) => e.length), [50, 50]);
      expect(DirectLinks.chunk(range(101), 50).map((e) => e.length), [50, 50, 1]);
      expect(DirectLinks.chunk(range(3), 50).map((e) => e.length), [3]);
    });

    test('空列表不产生块，非法块大小原样返回', () {
      expect(DirectLinks.chunk<int>([], 50), isEmpty);
      expect(DirectLinks.chunk(range(3), 0).single.length, 3);
    });

    test('切块后顺序不变', () {
      final all = DirectLinks.chunk(range(7), 3).expand((e) => e).toList();
      expect(all, range(7));
    });
  });
}
