import 'package:flutter/material.dart';

import 'package:cloudpavilion/page/preview/VideoTrackHelper.dart';

class VideoTrackMenus {
  VideoTrackMenus._();

  /// 副标题只显示「名称里没写到的信息」，避免「简体中文 (SC)」下面又重复「简体中文」。
  static Widget? _subtitleLine(VideoSubtitleTrack? track) {
    if (track == null) return null;
    final label = track.languageLabel;
    if (label.isEmpty) return null;
    if (track.displayName.contains(label)) return null;
    return Text(
      label,
      style: const TextStyle(color: Colors.white54, fontSize: 11),
    );
  }

  static Future<SubtitleMenuOption?> pickSubtitle(
    BuildContext context, {
    required List<VideoSubtitleTrack> tracks,
    required String? selectedTrackId,
  }) {
    final options = VideoTrackHelper.subtitleMenu(tracks);
    if (options.isEmpty) return Future.value();
    return showModalBottomSheet<SubtitleMenuOption>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '字幕',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            for (final option in options)
              ListTile(
                dense: true,
                onTap: () => Navigator.of(ctx).pop(option),
                leading: Icon(
                  option.close
                      ? Icons.subtitles_off_outlined
                      : Icons.subtitles_outlined,
                  color: option.close ? Colors.white54 : Colors.white,
                  size: 20,
                ),
                title: Text(
                  option.label,
                  style: TextStyle(
                    color: option.track?.id == selectedTrackId
                        ? const Color(0xFF4C8DFF)
                        : Colors.white,
                    fontSize: 14,
                    fontWeight: option.track?.id == selectedTrackId
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
                subtitle: _subtitleLine(option.track),
                trailing: option.track?.id == selectedTrackId
                    ? const Icon(
                        Icons.check,
                        color: Color(0xFF4C8DFF),
                        size: 18,
                      )
                    : null,
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  static Future<PlaybackAudioTrack?> pickAudio(
    BuildContext context, {
    required List<PlaybackAudioTrack> tracks,
    required int? selectedTrackId,
  }) {
    if (!VideoTrackHelper.shouldShowAudioMenu(tracks)) return Future.value();
    return showModalBottomSheet<PlaybackAudioTrack>(
      context: context,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '音轨',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            for (final track in tracks)
              ListTile(
                dense: true,
                onTap: () => Navigator.of(ctx).pop(track),
                leading: Icon(
                  Icons.audiotrack,
                  color: track.id == selectedTrackId
                      ? const Color(0xFF4C8DFF)
                      : Colors.white70,
                  size: 20,
                ),
                title: Text(
                  track.name,
                  style: TextStyle(
                    color: track.id == selectedTrackId
                        ? const Color(0xFF4C8DFF)
                        : Colors.white,
                    fontSize: 14,
                    fontWeight: track.id == selectedTrackId
                        ? FontWeight.w600
                        : FontWeight.normal,
                  ),
                ),
                subtitle: Text(
                  track.detail,
                  style: const TextStyle(
                    color: Colors.white54,
                    fontSize: 11,
                  ),
                ),
                trailing: track.id == selectedTrackId
                    ? const Icon(
                        Icons.check,
                        color: Color(0xFF4C8DFF),
                        size: 18,
                      )
                    : null,
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
