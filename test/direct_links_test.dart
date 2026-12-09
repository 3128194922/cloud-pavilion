import 'package:flutter_test/flutter_test.dart';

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
