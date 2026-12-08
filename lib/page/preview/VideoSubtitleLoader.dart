import 'package:dio/dio.dart';
import 'package:video_player/video_player.dart';

/// Loads signed WebVTT URLs without Cloudreve authentication.
///
/// A dedicated Dio instance is important here: [DioUtil] carries auth
/// interceptors, while subtitle URLs may point at an external CDN.
class VideoSubtitleLoader {
  VideoSubtitleLoader._();

  static Future<WebVTTCaptionFile> load(
    String url, {
    Dio? client,
  }) async {
    final dio = client ?? Dio();
    try {
      final response = await dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {
            'Accept': 'text/vtt,text/plain;q=0.9,*/*;q=0.1',
          },
        ),
      );
      final text = (response.data ?? '').replaceFirst('\uFEFF', '');
      if (!text.trimLeft().startsWith('WEBVTT')) {
        throw const FormatException('字幕内容不是 WebVTT');
      }
      return WebVTTCaptionFile(text);
    } finally {
      if (client == null) dio.close(force: true);
    }
  }
}
