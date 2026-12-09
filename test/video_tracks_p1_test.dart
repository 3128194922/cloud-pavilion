import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import 'package:cloudpavilion/page/preview/InitialQualityPlan.dart';
import 'package:cloudpavilion/page/preview/VideoSubtitleLoader.dart';
import 'package:cloudpavilion/page/preview/VideoTrackHelper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('WebVTT', () {
    const source = '''
WEBVTT

00:00:00.500 --> 00:00:02.000
第一句

00:00:02.000 --> 00:00:04.250
第二句
第二行
''';

    Caption? captionAt(List<Caption> captions, Duration position) {
      for (final caption in captions) {
        if (position >= caption.start && position < caption.end) {
          return caption;
        }
      }
      return null;
    }

    test('解析固定 VTT 并按时间点取到正确文本', () {
      final file = WebVTTCaptionFile(source);

      expect(file.captions, hasLength(2));
      expect(
        captionAt(file.captions, const Duration(milliseconds: 1250))?.text,
        '第一句',
      );
      expect(
        captionAt(file.captions, const Duration(milliseconds: 3000))?.text,
        '第二句\n第二行',
      );
      expect(
        captionAt(file.captions, const Duration(milliseconds: 4500)),
        isNull,
      );
    });

    test('签名 VTT 请求不携带 Authorization', () async {
      final adapter = _CaptureHeadersAdapter(source);
      final dio = Dio()..httpClientAdapter = adapter;

      await VideoSubtitleLoader.load(
        'https://other-cdn.example/movie.vtt?sign=secret',
        client: dio,
      );

      expect(adapter.request?.headers.containsKey('Authorization'), isFalse);
      expect(adapter.request?.headers['Accept'], contains('text/vtt'));
      dio.close(force: true);
    });
  });

  group('字幕菜单', () {
    VideoSubtitleTrack track(String id, String name) => VideoSubtitleTrack(
          id: id,
          language: id == 's1' ? 'zh-Hans' : 'zh-Hant',
          name: name,
          format: 'vtt',
          isDefault: id == 's1',
          url: 'https://cdn.example/subtitle/$id.vtt',
        );

    test('0 条时不构建菜单', () {
      expect(VideoTrackHelper.subtitleMenu(const []), isEmpty);
    });

    test('2 条时含 SC / TC 与关闭', () {
      final menu = VideoTrackHelper.subtitleMenu([
        track('s1', 'SC'),
        track('s2', 'TC'),
      ]);

      expect(menu.map((option) => option.label), ['SC', 'TC', '关闭']);
      expect(menu.last.close, isTrue);
      expect(menu.where((option) => !option.close), hasLength(2));
    });
  });

  group('qualities 轨道清单', () {
    test('读取 subtitle_tracks / audio_tracks 并保留服务端字段', () {
      final catalog = VideoTrackCatalog.fromQualities({
        'subtitle_tracks': [
          {
            'id': -1,
            'language': 'zh',
            'name': 'SC',
            'format': 'vtt',
            'default': true,
            'url': 'https://cdn.example/sc.vtt',
          },
        ],
        'audio_tracks': [
          {
            'id': 0,
            'language': 'zh',
            'name': '国语',
            'channels': 2,
            'codec': 'aac',
            'default': true,
            'url': 'https://cdn.example/audio/0.m3u8',
          },
        ],
      });

      expect(catalog.subtitles.single.name, 'SC');
      expect(catalog.subtitles.single.isDefault, isTrue);
      expect(catalog.audio.single.name, '国语');
      expect(catalog.defaultAudio()?.id, 0);
    });
  });

  group('音轨菜单', () {
    PlaybackAudioTrack track(int id) => PlaybackAudioTrack(
          id: id,
          language: id == 0 ? 'zh' : 'en',
          name: id == 0 ? '国语' : '英语',
          channels: 2,
          codec: 'aac',
          isDefault: id == 0,
          url: 'https://cdn.example/audio/$id.m3u8',
        );

    test('1 条时不显示菜单', () {
      expect(VideoTrackHelper.shouldShowAudioMenu([track(0)]), isFalse);
      expect(VideoTrackHelper.audioMenu([track(0)]), isEmpty);
    });

    test('2 条时显示菜单', () {
      final menu = VideoTrackHelper.audioMenu([track(0), track(1)]);

      expect(VideoTrackHelper.shouldShowAudioMenu(menu), isTrue);
      expect(menu.map((track) => track.name), ['国语', '英语']);
      expect(menu.first.detail, contains('2 声道'));
    });
  });

  group('字幕选择持久化', () {
    test('按站点 + 视频写入后重新读取一致', () async {
      const site = 'https://pan.example.com';
      const uri = 'cloudreve://my/movie.mp4';

      await VideoTrackPrefs.setSubtitleTrackId(
        site: site,
        uri: uri,
        trackId: 's2',
      );

      expect(
        await VideoTrackPrefs.subtitleTrackId(site: site, uri: uri),
        's2',
      );
      expect(
        await VideoTrackPrefs.subtitleTrackId(
          site: 'https://other.example.com',
          uri: uri,
        ),
        isNull,
      );
      expect(
        await VideoTrackPrefs.subtitleTrackId(
          site: site,
          uri: 'cloudreve://my/other.mp4',
        ),
        isNull,
      );
    });
  });

  group('字幕轨 id 兼容服务端字符串', () {
    test('字符串 id 不再抛 num 转换异常', () {
      final track = VideoSubtitleTrack.fromMap(<String, dynamic>{
        'id': 's2',
        'name': 'SC',
        'url': 'https://pan.example.com/sub.vtt',
        'format': 'vtt',
      });
      expect(track, isNotNull);
      expect(track!.id, 's2');
      expect(track.displayName, 'SC');
    });

    test('数字 id 与缺省字段也能解析', () {
      final track = VideoSubtitleTrack.fromMap(<String, dynamic>{
        'id': 3,
        'url': 'https://pan.example.com/a.vtt',
      });
      expect(track!.id, '3');
      expect(track.name, '字幕 3');
    });

    test('缺少 id 或 url 直接丢弃', () {
      expect(VideoSubtitleTrack.fromMap(<String, dynamic>{'id': 's1'}), isNull);
      expect(VideoSubtitleTrack.fromMap(<String, dynamic>{'url': 'x'}), isNull);
    });
  });

  group('原画解不了时的降级档选择', () {
    test('跳过原画与不可播档位，取最高可播', () {
      final data = <String, dynamic>{
        'qualities': [
          {'id': 'source', 'label': '原画', 'height': 1080, 'status': 'ready', 'url': 'https://a/raw.mkv'},
          {'id': '1080p', 'label': '1080p', 'height': 1080, 'status': 'failed', 'url': ''},
          {'id': '720p', 'label': '720p', 'height': 720, 'status': 'ready', 'url': 'https://a/720.m3u8'},
          {'id': '480p', 'label': '480p', 'height': 480, 'status': 'streaming', 'url': 'https://a/480.m3u8'},
        ],
      };
      final best = InitialQualityPlan.bestPlayable(data);
      expect(best?['label'], '720p');
    });

    test('没有可播档位时返回 null', () {
      final data = <String, dynamic>{
        'qualities': [
          {'id': 'source', 'label': '原画', 'status': 'ready', 'url': 'https://a/raw.mkv'},
        ],
      };
      expect(InitialQualityPlan.bestPlayable(data), isNull);
    });
  });

  group('音轨切换的位置恢复', () {
    test('保留原播放状态并 seek 到原位置', () {
      final plan = VideoTrackHelper.resumePlan(
        position: const Duration(minutes: 12, seconds: 34),
        wasPlaying: true,
        targetDuration: const Duration(hours: 2),
      );

      expect(plan.position, const Duration(minutes: 12, seconds: 34));
      expect(plan.play, isTrue);
    });

    test('新流更短时 clamp 到末尾，且暂停状态保持暂停', () {
      final plan = VideoTrackHelper.resumePlan(
        position: const Duration(minutes: 30),
        wasPlaying: false,
        targetDuration: const Duration(minutes: 20),
      );

      expect(plan.position, const Duration(minutes: 20));
      expect(plan.play, isFalse);
    });

    test('负位置收敛为零；新时长未知时不改写有效位置', () {
      expect(
        VideoTrackHelper.resumePlan(
          position: const Duration(seconds: -1),
          wasPlaying: false,
          targetDuration: Duration.zero,
        ).position,
        Duration.zero,
      );
      expect(
        VideoTrackHelper.resumePlan(
          position: const Duration(seconds: 45),
          wasPlaying: true,
          targetDuration: Duration.zero,
        ).position,
        const Duration(seconds: 45),
      );
    });
  });

  group('字幕语言标签', () {
    test('und 和空值不显示，中文/英文映射正确', () {
      expect(languageDisplay('und'), '');
      expect(languageDisplay(''), '');
      expect(languageDisplay('zh-Hans'), '简体中文');
      expect(languageDisplay('chi'), '中文');
      expect(languageDisplay('cht'), '繁體中文');
      expect(languageDisplay('eng'), 'English');
      expect(languageDisplay('jpn'), '日本語');
      expect(languageDisplay('xx'), 'XX');
    });

    test('字幕轨 languageLabel 与音轨 detail 都用可读名', () {
      final subtitle = VideoSubtitleTrack.fromMap(<String, dynamic>{
        'id': 's2',
        'name': 'SC',
        'language': 'zh-Hans',
        'url': 'https://cdn.example/s2.vtt',
      });
      expect(subtitle!.languageLabel, '简体中文');

      final undTrack = VideoSubtitleTrack.fromMap(<String, dynamic>{
        'id': 's3',
        'name': 'TC',
        'language': 'und',
        'url': 'https://cdn.example/s3.vtt',
      });
      expect(undTrack!.languageLabel, '');

      final audio = PlaybackAudioTrack.fromMap(<String, dynamic>{
        'id': 1,
        'language': 'jpn',
        'channels': 6,
        'codec': 'opus',
        'url': 'https://cdn.example/a.m3u8',
      });
      expect(audio!.detail, contains('日本語'));
      expect(audio.detail, isNot(contains('jpn')));
    });
  });
}

class _CaptureHeadersAdapter implements HttpClientAdapter {
  final String body;
  RequestOptions? request;

  _CaptureHeadersAdapter(this.body);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.textPlainContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
