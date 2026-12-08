import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cloudpavilion/page/preview/InitialQualityPlan.dart';
import 'package:cloudpavilion/page/preview/VideoErrorView.dart';
import 'package:cloudpavilion/page/preview/VideoQualityHelper.dart';
import 'package:cloudpavilion/util/PlaybackHistory.dart';
import 'package:cloudpavilion/util/VideoFormats.dart';
import 'package:cloudpavilion/util/VideoPrefs.dart';
import 'package:cloudpavilion/util/VideoQualityCache.dart';

/// 视频播放 P0 体验修复的回归测试。
///
/// 覆盖：
/// 1. 默认画质决策（不再「先播原画再切档」）
/// 2. 画质清单缓存（TTL / clear / 并发合并）
/// 3. 播放记录与续播（保存 / 恢复 / 越界 clamp / 完成清除 / 200 条裁剪）
/// 4. 原画 source_url 为空时面板置灰
/// 5. 扩展名识别
/// 6. 初始化失败的错误页 + 重试入口
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    VideoQualityCache.resetForTest();
    PlaybackHistory.clock = DateTime.now;
  });

  group('InitialQualityPlan 默认画质决策（不双拉流）', () {
    Map<String, dynamic> qualitiesData() => {
          'source_url': 'https://cdn.example.com/v/src.mp4',
          'height': 1080,
          'qualities': [
            {
              'label': '1080p',
              'height': 1080,
              'status': 'ready',
              'url': 'https://cdn/v/1080.m3u8'
            },
            {
              'label': '720p',
              'height': 720,
              'status': 'ready',
              'url': 'https://cdn/v/720.m3u8',
              'bandwidth': 2800000,
            },
            {'label': '480p', 'height': 480, 'status': 'queued', 'url': ''},
          ],
        };

    test('默认 720p：选 720p 且完全不请求原画直链（只发起一次播放请求）', () async {
      var sourceRequests = 0;
      var qualityRequests = 0;
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: '720p',
        loadQualities: () async {
          qualityRequests++;
          return qualitiesData();
        },
        loadSourceUrl: () async {
          sourceRequests++;
          return 'https://cdn.example.com/v/src.mp4';
        },
      );
      expect(plan.label, '720p');
      expect(plan.url, 'https://cdn/v/720.m3u8');
      expect(plan.isSource, isFalse);
      expect(qualityRequests, 1);
      // 关键断言：不会再拿原画地址去创建第二个播放器
      expect(sourceRequests, 0);
    });

    test('默认自动且有 master_url：播放 master，不请求原画直链', () async {
      var sourceRequests = 0;
      final data = {
        ...qualitiesData(),
        'master_url': 'https://cdn/v/master.m3u8',
      };
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: '自动',
        loadQualities: () async => data,
        loadSourceUrl: () async {
          sourceRequests++;
          return 'https://cdn.example.com/v/src.mp4';
        },
      );

      expect(plan.label, '自动');
      expect(plan.url, 'https://cdn/v/master.m3u8');
      expect(plan.isSource, isFalse);
      expect(plan.qualities, same(data));
      expect(sourceRequests, 0);
    });

    test('默认自动但无 master_url：回退原画', () async {
      var sourceRequests = 0;
      final data = qualitiesData();
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: '自动',
        loadQualities: () async => data,
        loadSourceUrl: () async {
          sourceRequests++;
          return 'https://cdn.example.com/v/src.mp4';
        },
      );

      expect(plan.label, '原画');
      expect(plan.url, 'https://cdn.example.com/v/src.mp4');
      expect(plan.isSource, isTrue);
      expect(sourceRequests, 1);
    });

    test('具体档位优先于自动：有 master_url 仍播放所选 playlist', () async {
      var sourceRequests = 0;
      final data = {
        ...qualitiesData(),
        'master_url': 'https://cdn/v/master.m3u8',
      };
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: '720p',
        loadQualities: () async => data,
        loadSourceUrl: () async {
          sourceRequests++;
          return 'https://cdn.example.com/v/src.mp4';
        },
      );

      expect(plan.label, '720p');
      expect(plan.url, 'https://cdn/v/720.m3u8');
      expect(plan.isSource, isFalse);
      expect(sourceRequests, 0);
    });

    test('默认档位转码中（无 url）：回落原画', () async {
      var sourceRequests = 0;
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: '480p',
        loadQualities: () async => qualitiesData(),
        loadSourceUrl: () async {
          sourceRequests++;
          return 'https://cdn.example.com/v/src.mp4';
        },
      );
      expect(plan.label, '原画');
      expect(plan.isSource, isTrue);
      expect(plan.url, 'https://cdn.example.com/v/src.mp4');
      expect(sourceRequests, 1);
    });

    test('默认档位不存在（源片分辨率更低）：回落原画', () async {
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: '1080p',
        loadQualities: () async => {
          'source_url': 'https://cdn/src.mp4',
          'height': 480,
          'qualities': [
            {
              'label': '360p',
              'height': 360,
              'status': 'ready',
              'url': 'https://cdn/360.m3u8'
            },
          ],
        },
        loadSourceUrl: () async => 'https://cdn/src.mp4',
      );
      expect(plan.label, '原画');
      expect(plan.isSource, isTrue);
    });

    test('偏好为原画：连画质清单都不请求', () async {
      var qualityRequests = 0;
      var sourceRequests = 0;
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: '原画',
        loadQualities: () async {
          qualityRequests++;
          return qualitiesData();
        },
        loadSourceUrl: () async {
          sourceRequests++;
          return 'https://cdn/src.mp4';
        },
      );
      expect(plan.label, '原画');
      expect(qualityRequests, 0);
      expect(sourceRequests, 1);
    });

    test('画质接口异常：不阻塞播放，直接走原画', () async {
      final plan = await InitialQualityPlan.resolve(
        preferredLabel: '720p',
        loadQualities: () async => throw Exception('HTTP 500'),
        loadSourceUrl: () async => 'https://cdn/src.mp4',
      );
      expect(plan.label, '原画');
      expect(plan.url, 'https://cdn/src.mp4');
    });

    test('streaming（边转边播）档位可直接选', () {
      final hit = InitialQualityPlan.findPlayable(
        {
          'qualities': [
            {
              'label': '720p',
              'height': 720,
              'status': 'streaming',
              'url': 'https://cdn/720.m3u8'
            },
          ],
        },
        '720p',
      );
      expect(hit, isNotNull);
      expect(hit!['url'], 'https://cdn/720.m3u8');
    });
  });

  group('VideoQualityHelper.load 画质清单缓存', () {
    Map<String, dynamic> payload(String url) => {
          'source_url': 'https://cdn/src.mp4',
          'qualities': [
            {'label': '720p', 'height': 720, 'status': 'ready', 'url': url},
          ],
        };

    test('TTL 内多次调用只请求一次', () async {
      var calls = 0;
      Future<Map<String, dynamic>> loader(String uri) async {
        calls++;
        return payload('https://cdn/$calls.m3u8');
      }

      final a =
          await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      final b =
          await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      final c =
          await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);

      expect(calls, 1);
      expect(a.data, isNotEmpty);
      // 后两次命中缓存
      expect(b.fromCache, isTrue);
      expect(c.fromCache, isTrue);
      expect(c.data['qualities'], a.data['qualities']);
    });

    test('TTL 过期后重新请求', () async {
      var calls = 0;
      Future<Map<String, dynamic>> loader(String uri) async {
        calls++;
        return payload('https://cdn/x$calls.m3u8');
      }

      await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      expect(calls, 1);

      // 手动把时钟推到 TTL 之后
      final late = DateTime.now().add(const Duration(seconds: 90));
      VideoQualityCache.clock = () => late;
      final again =
          await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      expect(calls, 2);
      expect(again.fromCache, isFalse);
    });

    test('clear 之后不再命中（账号切换）', () async {
      var calls = 0;
      Future<Map<String, dynamic>> loader(String uri) async {
        calls++;
        return payload('https://cdn/x$calls.m3u8');
      }

      await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      VideoQualityCache.clear();
      await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      expect(calls, 2);
    });

    test('invalidateUri 只失效指定文件（编辑 / 重命名 / 删除）', () async {
      var calls = 0;
      Future<Map<String, dynamic>> loader(String uri) async {
        calls++;
        return payload('https://cdn/x$calls.m3u8');
      }

      await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      await VideoQualityHelper.load('cloudreve://my/b.mp4', loader: loader);
      expect(calls, 2);

      VideoQualityCache.invalidateUri('cloudreve://my/a.mp4');
      await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      await VideoQualityHelper.load('cloudreve://my/b.mp4', loader: loader);
      // a 重取一次，b 仍命中
      expect(calls, 3);
    });

    test('并发调用合并成一次请求', () async {
      var calls = 0;
      Future<Map<String, dynamic>> loader(String uri) async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return payload('https://cdn/once.m3u8');
      }

      final results = await Future.wait([
        VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader),
        VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader),
        VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader),
      ]);
      expect(calls, 1);
      expect(results.every((r) => r.data.isNotEmpty), isTrue);
    });

    test('失败（空结果）不写缓存，下次仍重试', () async {
      var calls = 0;
      Future<Map<String, dynamic>> loader(String uri) async {
        calls++;
        return calls == 1
            ? <String, dynamic>{}
            : payload('https://cdn/ok.m3u8');
      }

      final first =
          await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      expect(first.isEmpty, isTrue);
      expect(first.error, isNotEmpty);

      final second =
          await VideoQualityHelper.load('cloudreve://my/a.mp4', loader: loader);
      expect(calls, 2);
      expect(second.data, isNotEmpty);
    });

    test('异常不会写成 static 状态污染其他请求（无 lastError）', () async {
      final bad = await VideoQualityHelper.load(
        'cloudreve://my/bad.mp4',
        loader: (_) async => throw Exception('boom'),
      );
      final good = await VideoQualityHelper.load(
        'cloudreve://my/good.mp4',
        loader: (_) async => payload('https://cdn/ok.m3u8'),
      );
      expect(bad.hasError, isTrue);
      expect(good.hasError, isFalse);
      expect(good.data, isNotEmpty);
    });
  });

  group('画质面板：source_url 为空时原画置灰', () {
    test('source_url 为空 → 原画 disabled 且无地址', () {
      final options = VideoQualityHelper.options({
        'source_url': '',
        'height': 1080,
        'qualities': [
          {
            'label': '720p',
            'height': 720,
            'status': 'ready',
            'url': 'https://cdn/720.m3u8'
          },
        ],
      });
      final source = options.firstWhere((e) => e['label'] == '原画');
      expect(source['disabled'], isTrue);
      expect(source['url'], '');
      expect(source['status'], 'unavailable');
      expect(options.length, 2); // 原画仍展示（置灰），档位照常可选
      expect(options[1]['label'], '720p');
    });

    test('source_url 正常 → 原画可选', () {
      final options = VideoQualityHelper.options({
        'source_url': 'https://cdn/src.mp4',
        'height': 1080,
        'qualities': const [],
      });
      expect(options.single['disabled'], isFalse);
      expect(options.single['url'], 'https://cdn/src.mp4');
    });

    test('有 master_url 时展示自动选项并指向 master', () {
      final options = VideoQualityHelper.options({
        'source_url': 'https://cdn/src.mp4',
        'master_url': 'https://cdn/master.m3u8',
        'height': 1080,
        'qualities': const [],
      });

      expect(options.first['label'], '自动');
      expect(options.first['url'], 'https://cdn/master.m3u8');
      expect(options.first['disabled'], isNull);
    });

    test('无 master_url 时不展示自动选项', () {
      final options = VideoQualityHelper.options({
        'source_url': 'https://cdn/src.mp4',
        'height': 1080,
        'qualities': const [],
      });

      expect(options.map((e) => e['label']), isNot(contains('自动')));
      expect(options.single['label'], '原画');
    });

    test('bandwidth 有值时优先使用服务端 bps', () {
      expect(
        VideoQualityHelper.bytesPerSecondOf({'bandwidth': 3100000}, 720),
        closeTo(387500, 1),
      );
    });

    test('bandwidth 缺失时按高度回退', () {
      expect(
        VideoQualityHelper.bytesPerSecondOf(const {}, 720),
        closeTo(350000, 1),
      );
      expect(
          VideoQualityHelper.bytesPerSecondOf(null, 480), closeTo(175000, 1));
    });

    test('bandwidth=0 时按高度回退', () {
      expect(
        VideoQualityHelper.bytesPerSecondOf({'bandwidth': 0}, 720),
        closeTo(350000, 1),
      );
    });
  });

  group('VideoPrefs 自动画质偏好', () {
    test('默认仍是原画（不改变既有行为），自动位于选项第一位', () async {
      expect(VideoPrefs.qualities.first, '自动');
      expect(await VideoPrefs.getDefaultQuality(), '原画');
    });

    test('自动选择可持久化', () async {
      await VideoPrefs.setDefaultQuality('720p');
      expect(await VideoPrefs.getDefaultQuality(), '720p');

      await VideoPrefs.setDefaultQuality('自动');
      expect(await VideoPrefs.getDefaultQuality(), '自动');
    });
  });

  group('PlaybackHistory 播放记录与续播', () {
    const site = 'https://pan.example.com';
    const uri = 'cloudreve://my/a.mp4';

    test('保存后可读回 position / duration', () async {
      await PlaybackHistory.save(
        site: site,
        uri: uri,
        position: const Duration(minutes: 3),
        duration: const Duration(minutes: 40),
      );
      final e = await PlaybackHistory.get(site: site, uri: uri);
      expect(e, isNotNull);
      expect(e!.position, const Duration(minutes: 3));
      expect(e.duration, const Duration(minutes: 40));
    });

    test('不同站点 / 不同文件互不串用', () async {
      await PlaybackHistory.save(
        site: site,
        uri: uri,
        position: const Duration(seconds: 30),
        duration: const Duration(minutes: 10),
      );
      expect(
        await PlaybackHistory.get(site: 'https://other.example.com', uri: uri),
        isNull,
      );
      expect(
        await PlaybackHistory.get(site: site, uri: 'cloudreve://my/b.mp4'),
        isNull,
      );
    });

    PlaybackEntry entry(Duration pos, Duration dur) => PlaybackEntry(
          position: pos,
          duration: dur,
          updatedAt: DateTime(2026, 1, 1),
        );

    test('resumeOf：[10s, duration-10s] 内续播', () {
      expect(
        PlaybackHistory.resumeOf(
            entry(const Duration(seconds: 30), const Duration(minutes: 10))),
        const Duration(seconds: 30),
      );
    });

    test('resumeOf：不足 10 秒不续播（刚点开就退出）', () {
      expect(
        PlaybackHistory.resumeOf(
            entry(const Duration(seconds: 5), const Duration(minutes: 10))),
        isNull,
      );
    });

    test('resumeOf：已播到结尾附近不续播（避免一进去就播完）', () {
      expect(
        PlaybackHistory.resumeOf(
            entry(const Duration(seconds: 599), const Duration(minutes: 10))),
        isNull,
      );
    });

    test('resumeOf：位置越界收敛到 duration - 10s，绝不 seek 到时长之外', () {
      expect(
        PlaybackHistory.resumeOf(
            entry(const Duration(seconds: 612), const Duration(seconds: 620))),
        const Duration(seconds: 610),
      );
    });

    test('resumeOf：片长未知时只要有 10 秒以上进度就续播', () {
      expect(
        PlaybackHistory.resumeOf(
            entry(const Duration(seconds: 45), Duration.zero)),
        const Duration(seconds: 45),
      );
    });

    test('resumeOf：无记录返回 null（从头播放）', () {
      expect(PlaybackHistory.resumeOf(null), isNull);
    });

    test('播放完成后 remove 会清掉记录（不再续播）', () async {
      await PlaybackHistory.save(
        site: site,
        uri: uri,
        position: const Duration(minutes: 5),
        duration: const Duration(minutes: 5),
      );
      await PlaybackHistory.remove(site: site, uri: uri);
      expect(await PlaybackHistory.get(site: site, uri: uri), isNull);
    });

    test('超过 200 条时裁剪，保留最近更新的 200 条', () async {
      // 基准时间取「刚刚」往前一天，避免被 30 天过期规则提前清掉
      final base = DateTime.now().subtract(const Duration(days: 1));
      for (var i = 0; i < 205; i++) {
        await PlaybackHistory.save(
          site: site,
          uri: 'cloudreve://my/v$i.mp4',
          position: Duration(seconds: 30 + i),
          duration: const Duration(minutes: 10),
          now: base.add(Duration(minutes: i)),
        );
      }
      final all = await PlaybackHistory.loadAll();
      expect(all.length, PlaybackHistory.maxEntries);
      // 最早写入的 5 条被淘汰
      expect(
          all.containsKey(PlaybackHistory.keyOf(site, 'cloudreve://my/v0.mp4')),
          isFalse);
      expect(
          all.containsKey(PlaybackHistory.keyOf(site, 'cloudreve://my/v4.mp4')),
          isFalse);
      // 最新的还在
      expect(
          all.containsKey(
              PlaybackHistory.keyOf(site, 'cloudreve://my/v204.mp4')),
          isTrue);
    });

    test('超过 30 天的记录被丢弃', () async {
      final old = DateTime.now().subtract(const Duration(days: 40));
      await PlaybackHistory.save(
        site: site,
        uri: uri,
        position: const Duration(minutes: 3),
        duration: const Duration(minutes: 40),
        now: old,
      );
      // 写入时用旧时间戳，读取时用真实时间 → 已超 30 天
      expect(await PlaybackHistory.get(site: site, uri: uri), isNull);

      // 同一份记录在 30 天内可读
      await PlaybackHistory.save(
        site: site,
        uri: uri,
        position: const Duration(minutes: 3),
        duration: const Duration(minutes: 40),
        now: DateTime.now().subtract(const Duration(days: 29)),
      );
      expect(await PlaybackHistory.get(site: site, uri: uri), isNotNull);
    });

    test('时长格式化：mm:ss / h:mm:ss', () {
      expect(
          PlaybackHistory.formatPosition(const Duration(seconds: 65)), '01:05');
      expect(
          PlaybackHistory.formatPosition(
              const Duration(hours: 1, minutes: 2, seconds: 3)),
          '1:02:03');
    });
  });

  group('VideoFormats 扩展名识别', () {
    test('新增容器格式都被识别为视频', () {
      for (final ext in ['m3u8', 'ts', 'flv', 'wmv', 'rm', 'rmvb', 'ogv']) {
        expect(VideoFormats.isVideo('movie.$ext'), isTrue, reason: ext);
      }
    });

    test('原有格式仍然支持（不回归）', () {
      for (final ext in ['mp4', 'webm', 'mkv', 'avi', 'mov', '3gp']) {
        expect(VideoFormats.isVideo('movie.$ext'), isTrue, reason: ext);
      }
    });

    test('大小写 / 无扩展名 / 文本文件不误判', () {
      expect(VideoFormats.isVideo('MOVIE.MP4'), isTrue);
      expect(VideoFormats.isVideo('README'), isFalse);
      expect(VideoFormats.isVideo('trailing.'), isFalse);
      expect(VideoFormats.isVideo('notes.txt'), isFalse);
      expect(VideoFormats.isVideo('a.m3u8.bak'), isFalse);
      expect(VideoFormats.extOf('dir.v2/name.MKV'), 'mkv');
    });
  });

  group('VideoErrorView 播放失败兜底（初始化失败重试）', () {
    testWidgets('显示原因 + 重试 + 下载后播放，且按钮可用', (tester) async {
      var retried = 0;
      var downloaded = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: VideoErrorView(
            message: 'MediaCodec 初始化失败',
            onRetry: () => retried++,
            onDownload: () => downloaded++,
          ),
        ),
      ));

      expect(find.text('这个视频无法在线播放'), findsOneWidget);
      expect(find.text('MediaCodec 初始化失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('下载后播放'), findsOneWidget);

      await tester.tap(find.text('重试'));
      await tester.tap(find.text('下载后播放'));
      expect(retried, 1);
      expect(downloaded, 1);
    });

    testWidgets('原因为空时用兜底文案（不留空白黑屏）', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: VideoErrorView(onRetry: () {}, onDownload: () {}),
        ),
      ));
      expect(find.text('播放器初始化失败，可能是编码格式不受支持'), findsOneWidget);
    });
  });
}
