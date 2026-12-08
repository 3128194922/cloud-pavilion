/// 在线预览的格式判定（纯逻辑，便于单元测试）。
class VideoFormats {
  VideoFormats._();

  /// 可在线播放的容器 / 流格式。
  ///
  /// - `m3u8` 是 HLS 播放列表，ExoPlayer 原生支持（转码后的主要形态）；
  /// - `ts/flv/wmv/rm/rmvb/ogv` 依赖设备自带解码器，**可能初始化失败**，
  ///   失败时页面会显示错误提示 + 「重试 / 下载后播放」，不会黑屏；
  /// - `ts` 与文本扩展名冲突（TypeScript 源码）：云盘里 `.ts` 更多是
  ///   MPEG-TS 分片，因此这里按视频处理。
  static const List<String> videoExts = [
    'mp4', 'webm', 'mkv', 'avi', 'mov', '3gp', 'm4v',
    'm3u8', 'ts', 'flv', 'wmv', 'rm', 'rmvb', 'ogv',
  ];

  /// 取扩展名（小写，不含点）；没有扩展名返回空串
  static String extOf(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) return '';
    return fileName.substring(dot + 1).toLowerCase();
  }

  /// 文件名是否为可尝试在线播放的视频
  static bool isVideo(String fileName) => videoExts.contains(extOf(fileName));
}
