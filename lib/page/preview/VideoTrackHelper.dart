import 'dart:convert';

import 'package:cloudpavilion/util/SpUtils.dart';

/// One WebVTT subtitle track returned by `qualities.subtitle_tracks`.
class VideoSubtitleTrack {
  /// Server ids are opaque strings: embedded tracks use `s<stream>` and
  /// external files use `e<index>`, so this must never be cast to a number.
  final String id;
  final String language;
  final String name;
  final String format;
  final bool isDefault;
  final String url;

  const VideoSubtitleTrack({
    required this.id,
    required this.language,
    required this.name,
    required this.format,
    required this.isDefault,
    required this.url,
  });

  static VideoSubtitleTrack? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    final url = raw['url']?.toString().trim() ?? '';
    final format = raw['format']?.toString().trim().toLowerCase() ?? '';
    if (id.isEmpty || url.isEmpty) return null;
    if (format.isNotEmpty && format != 'vtt') return null;
    final language = raw['language']?.toString().trim() ?? '';
    final name = raw['name']?.toString().trim() ?? '';
    return VideoSubtitleTrack(
      id: id,
      language: language.isEmpty ? 'und' : language,
      name: name.isEmpty ? '字幕 $id' : name,
      format: format.isEmpty ? 'vtt' : format,
      isDefault: raw['default'] == true,
      url: url,
    );
  }

  String get displayName => name;

  /// 语言码转人类可读，`und`/未知返回空串（界面上不显示）。
  String get languageLabel => languageDisplay(language);
}

/// 语言码 → 中文/英文等可读名。未知码原样大写返回，`und` 返回空串。
String languageDisplay(String raw) {
  final code = raw.trim().toLowerCase().replaceAll('_', '-');
  switch (code) {
    case 'zh-hans':
    case 'zh-cn':
    case 'chs':
      return '简体中文';
    case 'zh-hant':
    case 'zh-tw':
    case 'zh-hk':
    case 'cht':
      return '繁體中文';
    case 'zh':
    case 'zho':
    case 'chi':
      return '中文';
    case 'en':
    case 'eng':
      return 'English';
    case 'ja':
    case 'jpn':
      return '日本語';
    case 'ko':
    case 'kor':
      return '한국어';
    case 'und':
    case '':
      return '';
  }
  return code.toUpperCase();
}

/// One audio rendition returned by `qualities.audio_tracks`.
class PlaybackAudioTrack {
  final int id;
  final String language;
  final String name;
  final int channels;
  final String codec;
  final bool isDefault;
  final String url;

  const PlaybackAudioTrack({
    required this.id,
    required this.language,
    required this.name,
    required this.channels,
    required this.codec,
    required this.isDefault,
    required this.url,
  });

  static PlaybackAudioTrack? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final id = (raw['id'] as num?)?.toInt();
    if (id == null) return null;
    final language = raw['language']?.toString().trim() ?? '';
    final name = raw['name']?.toString().trim() ?? '';
    return PlaybackAudioTrack(
      id: id,
      language: language.isEmpty ? 'und' : language,
      name: name.isEmpty ? '音轨 $id' : name,
      channels: (raw['channels'] as num?)?.toInt() ?? 0,
      codec: raw['codec']?.toString().trim().toLowerCase() ?? '',
      isDefault: raw['default'] == true,
      url: raw['url']?.toString().trim() ?? '',
    );
  }

  String get detail {
    final lang = languageDisplay(language);
    final parts = <String>[
      if (lang.isNotEmpty) lang,
      if (channels > 0) '$channels 声道',
      if (codec.isNotEmpty) codec,
    ];
    return parts.join(' · ');
  }
}

/// Parsed track catalog from one `qualities` response.
class VideoTrackCatalog {
  final List<VideoSubtitleTrack> subtitles;
  final List<PlaybackAudioTrack> audio;

  const VideoTrackCatalog({
    this.subtitles = const [],
    this.audio = const [],
  });

  bool get hasSubtitles => subtitles.isNotEmpty;
  bool get hasMultipleAudio => audio.length > 1;

  VideoSubtitleTrack? subtitleById(String? id) {
    if (id == null) return null;
    for (final track in subtitles) {
      if (track.id == id) return track;
    }
    return null;
  }

  PlaybackAudioTrack? defaultAudio() {
    for (final track in audio) {
      if (track.isDefault) return track;
    }
    return audio.isEmpty ? null : audio.first;
  }

  static VideoTrackCatalog fromQualities(Map<String, dynamic> data) {
    final subtitles = <VideoSubtitleTrack>[];
    for (final raw in (data['subtitle_tracks'] as List?) ?? const []) {
      final track = VideoSubtitleTrack.fromMap(raw);
      if (track != null) subtitles.add(track);
    }
    final audio = <PlaybackAudioTrack>[];
    for (final raw in (data['audio_tracks'] as List?) ?? const []) {
      final track = PlaybackAudioTrack.fromMap(raw);
      if (track != null) audio.add(track);
    }
    return VideoTrackCatalog(subtitles: subtitles, audio: audio);
  }
}

/// One subtitle bottom-sheet row. [track] is null for the "off" action.
class SubtitleMenuOption {
  final VideoSubtitleTrack? track;
  final bool close;

  const SubtitleMenuOption.track(this.track) : close = false;
  const SubtitleMenuOption.close()
      : track = null,
        close = true;

  String get label => close ? '关闭' : track!.displayName;
}

/// Position and playback state to apply after rebuilding the controller.
class AudioResumePlan {
  final Duration position;
  final bool play;

  const AudioResumePlan({required this.position, required this.play});
}

class VideoTrackHelper {
  VideoTrackHelper._();

  /// Empty input returns no menu. A non-empty catalog always includes "关闭".
  static List<SubtitleMenuOption> subtitleMenu(
    List<VideoSubtitleTrack> tracks,
  ) {
    if (tracks.isEmpty) return const [];
    return <SubtitleMenuOption>[
      for (final track in tracks) SubtitleMenuOption.track(track),
      const SubtitleMenuOption.close(),
    ];
  }

  /// A single audio track is represented by the normal video stream.
  static List<PlaybackAudioTrack> audioMenu(List<PlaybackAudioTrack> tracks) =>
      tracks.length > 1 ? tracks : const [];

  static bool shouldShowAudioMenu(List<PlaybackAudioTrack> tracks) =>
      audioMenu(tracks).isNotEmpty;

  /// Restore the previous position against the new stream duration. Playback
  /// state is restored exactly as it was before the controller swap.
  static AudioResumePlan resumePlan({
    required Duration position,
    required bool wasPlaying,
    required Duration targetDuration,
  }) {
    var target = position.isNegative ? Duration.zero : position;
    if (targetDuration > Duration.zero && target > targetDuration) {
      target = targetDuration;
    }
    return AudioResumePlan(position: target, play: wasPlaying);
  }
}

/// Subtitle selection persistence, scoped by site + video URI.
class VideoTrackPrefs {
  VideoTrackPrefs._();

  static const String prefKey = 'video_subtitle_track_v1';

  static String entryKey(String site, String uri) =>
      '${site.isEmpty ? 'default' : site}|$uri';

  static Future<String?> subtitleTrackId({
    required String site,
    required String uri,
  }) async {
    final values = await _load();
    final id = values[entryKey(site, uri)]?.toString().trim() ?? '';
    return id.isEmpty ? null : id;
  }

  static Future<void> setSubtitleTrackId({
    required String site,
    required String uri,
    required String trackId,
  }) async {
    final values = await _load();
    values[entryKey(site, uri)] = trackId;
    await SpUtils.setString(prefKey, jsonEncode(values));
  }

  static Future<void> clearSubtitleTrackId({
    required String site,
    required String uri,
  }) async {
    final values = await _load();
    if (values.remove(entryKey(site, uri)) == null) return;
    if (values.isEmpty) {
      await SpUtils.remove(prefKey);
    } else {
      await SpUtils.setString(prefKey, jsonEncode(values));
    }
  }

  static Future<Map<String, dynamic>> _load() async {
    final raw = await SpUtils.getString(prefKey);
    if (raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }
}
