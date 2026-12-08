import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import 'package:cloudpavilion/api/FileApi.dart';
import 'package:cloudpavilion/config/AppTheme.dart';
import 'package:cloudpavilion/model/FileListPage.dart';
import 'package:cloudpavilion/util/SpUtils.dart';

/// 网络测速：延迟 / 下载 / 上传，全部针对当前登录的服务器。
///
/// - 延迟：连续请求站点 ping 接口，取最小 / 平均 / 最大与抖动；
/// - 下载：取云盘根目录里最大的文件，按 Range 只拉前 16 MB 计算吞吐；
/// - 上传：真实写入一个 8 MB 的临时文件再立即删除，测完自动清理。
class NetworkSpeedTestPage extends StatefulWidget {
  const NetworkSpeedTestPage({super.key});

  @override
  State<NetworkSpeedTestPage> createState() => _NetworkSpeedTestPageState();
}

enum _Stage { idle, ping, download, upload, done }

class _SpeedResult {
  final double mbps;
  final int bytes;
  final int ms;
  const _SpeedResult(this.mbps, this.bytes, this.ms);
}

class _NetworkSpeedTestPageState extends State<NetworkSpeedTestPage> {
  static const int _downloadLimit = 16 * 1024 * 1024; // 16 MB
  static const int _uploadSize = 8 * 1024 * 1024; // 8 MB

  _Stage _stage = _Stage.idle;
  String? _error;

  String _server = '';
  String _serverHost = '';

  // 延迟
  int _pingMin = 0, _pingAvg = 0, _pingMax = 0, _pingJitter = 0;
  int _pingLoss = 0, _pingTotal = 0;

  // 下载 / 上传
  _SpeedResult? _down;
  _SpeedResult? _up;
  String? _downFile;
  String? _downNote;
  String? _upNote;

  bool get _running =>
      _stage == _Stage.ping ||
      _stage == _Stage.download ||
      _stage == _Stage.upload;

  @override
  void initState() {
    super.initState();
    _loadServer();
  }

  Future<void> _loadServer() async {
    final base = await SpUtils.getString('CurrentBaseUrl');
    if (!mounted) return;
    setState(() {
      _server = base;
      _serverHost = Uri.tryParse(base)?.host ?? base;
    });
  }

  Future<void> _runAll() async {
    if (_running) return;
    setState(() {
      _error = null;
      _pingMin = _pingAvg = _pingMax = _pingJitter = 0;
      _pingLoss = _pingTotal = 0;
      _down = null;
      _up = null;
      _downFile = null;
      _upNote = null;
      _stage = _Stage.ping;
    });

    final pingOk = await _runPing();
    if (!mounted) return;
    if (!pingOk) {
      setState(() => _stage = _Stage.idle);
      return;
    }

    await _runDownload();
    if (!mounted) return;

    await _runUpload();
    if (!mounted) return;
    setState(() => _stage = _Stage.done);
  }

  // ---------------- 延迟 ----------------

  Future<bool> _runPing() async {
    setState(() => _stage = _Stage.ping);
    final base = await SpUtils.getString('CurrentBaseUrl');
    if (base.isEmpty) {
      setState(() {
        _error = '未配置服务器地址';
        _stage = _Stage.idle;
      });
      return false;
    }
    final url = '$base/api/v4/site/ping';
    final dio = Dio(BaseOptions(
      connectTimeout: const Duration(seconds: 8),
      receiveTimeout: const Duration(seconds: 8),
      validateStatus: (_) => true,
    ));

    final samples = <int>[];
    var loss = 0;
    const rounds = 5;
    for (var i = 0; i < rounds; i++) {
      final sw = Stopwatch()..start();
      try {
        final r = await dio.get(url,
            options: Options(headers: {'Cache-Control': 'no-cache'}));
        sw.stop();
        if (r.statusCode != null && r.statusCode! < 500) {
          samples.add(sw.elapsedMilliseconds);
        } else {
          loss++;
        }
      } catch (_) {
        sw.stop();
        loss++;
      }
      if (mounted) {
        setState(() => _pingTotal = i + 1);
      }
      await Future.delayed(const Duration(milliseconds: 120));
    }
    dio.close();

    if (samples.isEmpty) {
      setState(() {
        _error = '无法连接服务器，请检查网络或服务器地址';
        _stage = _Stage.idle;
      });
      return false;
    }

    samples.sort();
    final avg = samples.reduce((a, b) => a + b) ~/ samples.length;
    var jitter = 0;
    if (samples.length > 1) {
      for (var i = 1; i < samples.length; i++) {
        jitter += (samples[i] - samples[i - 1]).abs();
      }
      jitter = jitter ~/ (samples.length - 1);
    }
    if (!mounted) return false;
    setState(() {
      _pingMin = samples.first;
      _pingMax = samples.last;
      _pingAvg = avg;
      _pingJitter = jitter;
      _pingLoss = loss;
      _pingTotal = rounds;
    });
    return true;
  }

  // ---------------- 下载 ----------------

  Future<void> _runDownload() async {
    setState(() {
      _stage = _Stage.download;
      _downNote = null;
    });
    String? probeUri;
    try {
      var target = await _pickTestFile();

      // 云盘里确实没有可用文件时，上传一份临时文件当靶子，测完删掉
      if (target == null) {
        if (mounted) setState(() => _downNote = '云盘没有可用文件，正在生成测速文件…');
        probeUri = _tempUri();
        target = await _createProbeFile(probeUri);
      }

      if (target == null) {
        setState(() {
          _down = null;
          _error = '下载测速失败：云盘无可用文件，且生成测速文件也失败了';
        });
        return;
      }

      _downFile = target.name;
      final url = await FileApi.getDownloadUrl(target.uri, download: true);

      final dio = Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 40),
        validateStatus: (_) => true,
      ));

      // 目标总字节：文件够大就取 16MB，太小就多传几趟凑够 8MB
      final totalTarget =
          min(_downloadLimit, max(target.size, 8 * 1024 * 1024));
      var received = 0;
      var passes = 0;
      final sw = Stopwatch()..start();
      while (received < totalTarget &&
          passes < 5 &&
          sw.elapsed < const Duration(seconds: 30)) {
        final want = min(totalTarget - received, target.size);
        final got = await _downloadOnce(dio, url, want);
        received += got;
        passes++;
        if (got < want && got < 64 * 1024) break; // 服务端没按预期返回，避免死循环
      }
      sw.stop();
      dio.close();

      if (received <= 0) {
        setState(() => _error = '下载测速失败：未收到数据');
        return;
      }
      final seconds = max(sw.elapsedMilliseconds, 1) / 1000.0;
      final mbps = (received / (1024 * 1024)) / seconds;
      if (!mounted) return;
      setState(() {
        _down = _SpeedResult(mbps, received, sw.elapsedMilliseconds);
        _downFile =
            '${target!.name}${passes > 1 ? '（$passes 趟）' : ''}';
      });
    } catch (e) {
      if (mounted) setState(() => _error = '下载测速失败：${_brief(e)}');
    } finally {
      if (probeUri != null) {
        try {
          await FileApi.deleteFiles([probeUri]);
          FileApi.invalidateListCache();
        } catch (_) {}
      }
    }
  }

  /// 下载一次，最多读 [limit] 字节，返回实际收到字节数。
  Future<int> _downloadOnce(Dio dio, String url, int limit) async {
    final resp = await dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        headers: {'Range': 'bytes=0-${max(limit - 1, 0)}'},
      ),
    );
    var received = 0;
    final body = resp.data;
    if (body == null) return 0;
    final completer = Completer<void>();
    late StreamSubscription<List<int>> sub;
    sub = body.stream.listen(
      (chunk) {
        received += chunk.length;
        if (received >= limit) {
          sub.cancel();
          if (!completer.isCompleted) completer.complete();
        }
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete();
      },
      onError: (Object e) {
        if (!completer.isCompleted) completer.complete();
      },
      cancelOnError: true,
    );
    await completer.future;
    return received;
  }

  String _tempUri() =>
      '${FileApi.myRootUri}/.speedtest_${DateTime.now().millisecondsSinceEpoch}.bin';

  /// 上传一个 8MB 临时文件作为测速靶子。
  Future<_TestFile?> _createProbeFile(String uri) async {
    String? sessionId;
    var created = false;
    try {
      const size = 8 * 1024 * 1024;
      final session = await FileApi.createUploadSession(uri, size);
      sessionId = session['session_id']?.toString() ??
          session['id']?.toString() ??
          '';
      await FileApi.uploadChunk(sessionId, 0, _randomBytes(size));
      created = true;
      FileApi.invalidateListCache();
      return _TestFile(uri, '测速文件（临时）', size);
    } catch (e) {
      if (sessionId != null && sessionId.isNotEmpty && !created) {
        try {
          await FileApi.deleteUploadSession(sessionId, uri);
        } catch (_) {}
      }
      if (mounted) setState(() => _downNote = '生成测速文件失败：${_brief(e)}');
      return null;
    }
  }

  /// 广度优先找可用文件：根目录 + 两层子目录，门槛 256KB
  Future<_TestFile?> _pickTestFile() async {
    const minSize = 256 * 1024;
    const enoughSize = 8 * 1024 * 1024;
    _TestFile? best;
    final queue = <_DirTask>[const _DirTask(FileApi.myRootUri, 0)];
    var visited = 0;

    while (queue.isNotEmpty && visited < 40) {
      final task = queue.removeAt(0);
      visited++;
      try {
        final data = await FileApi.listFiles(task.uri);
        final page = FileListPage.fromData(data);
        for (final f in page.items) {
          if (f.type == 1) {
            if (task.depth < 2 && f.path.isNotEmpty) {
              queue.add(_DirTask(f.path, task.depth + 1));
            }
            continue;
          }
          if (f.size < minSize || f.path.isEmpty) continue;
          if (best == null || f.size > best.size) {
            best = _TestFile(f.path, f.name, f.size);
          }
        }
      } catch (_) {
        // 某个目录读不到就跳过
      }
      if (best != null && best.size >= enoughSize) break;
    }
    return best;
  }

  // ---------------- 上传 ----------------

  Future<void> _runUpload() async {
    setState(() => _stage = _Stage.upload);
    final uri =
        '${FileApi.myRootUri}/.speedtest_${DateTime.now().millisecondsSinceEpoch}.bin';
    String? sessionId;
    var created = false;
    try {
      final bytes = _randomBytes(_uploadSize);
      final session = await FileApi.createUploadSession(uri, _uploadSize);
      sessionId = session['session_id']?.toString() ??
          session['id']?.toString() ??
          '';

      // 单分片：chunk_size 通常 >= 25MB，8MB 一次传完
      final sw = Stopwatch()..start();
      await FileApi.uploadChunk(sessionId, 0, bytes);
      sw.stop();
      created = true;

      final seconds = max(sw.elapsedMilliseconds, 1) / 1000.0;
      final mbps = (_uploadSize / (1024 * 1024)) / seconds;
      if (!mounted) return;
      setState(() {
        _up = _SpeedResult(mbps, _uploadSize, sw.elapsedMilliseconds);
        _upNote = null;
      });

      // 清理临时文件
      try {
        await FileApi.deleteFiles([uri]);
        FileApi.invalidateListCache();
      } catch (_) {
        if (mounted) {
          setState(() => _upNote = '测速文件删除失败，可在根目录手动删除 $uri');
        }
      }
    } catch (e) {
      if (sessionId != null && sessionId.isNotEmpty && !created) {
        try {
          await FileApi.deleteUploadSession(sessionId, uri);
        } catch (_) {}
      }
      if (mounted) {
        setState(() =>
            _upNote = '上传测速未完成：${_brief(e)}（部分服务器禁止此类上传）');
      }
    }
  }

  Uint8List _randomBytes(int size) {
    final rnd = Random();
    final data = Uint8List(size);
    for (var i = 0; i < size; i++) {
      data[i] = rnd.nextInt(256);
    }
    return data;
  }

  String _brief(Object e) {
    if (e is DioException) {
      return e.message ?? e.type.name;
    }
    final s = e.toString();
    return s.length > 80 ? '${s.substring(0, 80)}…' : s;
  }

  // ---------------- UI ----------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('网络测速'),
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.ink,
        elevation: 0.5,
      ),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          _buildServerCard(),
          const SizedBox(height: 12),
          _buildActionCard(),
          const SizedBox(height: 12),
          _buildPingCard(),
          const SizedBox(height: 12),
          _buildSpeedCard(
            title: '下载速度',
            icon: Icons.download_rounded,
            result: _down,
            running: _stage == _Stage.download,
            subtitle: _downNote ??
                (_downFile == null
                    ? null
                    : '测试文件：$_downFile'),
          ),
          const SizedBox(height: 12),
          _buildSpeedCard(
            title: '上传速度',
            icon: Icons.upload_rounded,
            result: _up,
            running: _stage == _Stage.upload,
            subtitle: _upNote ?? (_up == null ? null : '已上传并删除 8 MB 临时文件'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            _buildError(_error!),
          ],
          const SizedBox(height: 20),
          Center(
            child: Text(
              '测速只针对当前服务器，会消耗相应流量',
              style: TextStyle(fontSize: 12, color: AppColors.ink3),
            ),
          ),
        ],
      ),
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.line),
      ),
      child: child,
    );
  }

  Widget _buildServerCard() {
    return _card(
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.primarySoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.dns_outlined, size: 20, color: AppColors.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_serverHost.isEmpty ? '未连接服务器' : _serverHost,
                    style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: AppColors.ink)),
                const SizedBox(height: 2),
                Text(_server,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: AppColors.ink3)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionCard() {
    final label = switch (_stage) {
      _Stage.ping => '测试延迟…',
      _Stage.download => '测试下载…',
      _Stage.upload => '测试上传…',
      _ => '开始测速',
    };
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: FilledButton.icon(
        onPressed: _running ? null : _runAll,
        icon: _running
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              )
            : const Icon(Icons.speed, size: 20),
        label: Text(label),
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.primary,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  Widget _buildPingCard() {
    final hasData = _pingAvg > 0;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.network_ping, size: 18, color: AppColors.primary),
              const SizedBox(width: 8),
              Text('延迟',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink)),
              const Spacer(),
              if (_stage == _Stage.ping)
                Text('$_pingTotal/5',
                    style: TextStyle(fontSize: 12, color: AppColors.ink3)),
              if (hasData)
                Text('丢包 $_pingLoss/${_pingTotal == 0 ? 5 : _pingTotal}',
                    style: TextStyle(fontSize: 12, color: AppColors.ink3)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _metric('平均', hasData ? '$_pingAvg' : '--', 'ms'),
              _metric('最低', hasData ? '$_pingMin' : '--', 'ms'),
              _metric('最高', hasData ? '$_pingMax' : '--', 'ms'),
              _metric('抖动', hasData ? '$_pingJitter' : '--', 'ms'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSpeedCard({
    required String title,
    required IconData icon,
    required _SpeedResult? result,
    required bool running,
    String? subtitle,
  }) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: AppColors.primary),
              const SizedBox(width: 8),
              Text(title,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.ink)),
              const Spacer(),
              if (running)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                result == null ? '--' : result.mbps.toStringAsFixed(2),
                style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink),
              ),
              const SizedBox(width: 6),
              Text('MB/s',
                  style: TextStyle(fontSize: 12, color: AppColors.ink3)),
              const Spacer(),
              if (result != null)
                Text(
                  '${_fmtBytes(result.bytes)} · ${result.ms} ms',
                  style: TextStyle(fontSize: 12, color: AppColors.ink3),
                ),
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 6),
            Text(subtitle,
                style: TextStyle(fontSize: 11.5, color: AppColors.ink3)),
          ],
        ],
      ),
    );
  }

  Widget _metric(String label, String value, String unit) {
    return Expanded(
      child: Column(
        children: [
          Text(value,
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: AppColors.ink)),
          const SizedBox(height: 2),
          Text('$label($unit)',
              style: TextStyle(fontSize: 11, color: AppColors.ink3)),
        ],
      ),
    );
  }

  Widget _buildError(String msg) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF1F0),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFFCCC7)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 18, color: Color(0xFFCF1322)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(msg,
                style: const TextStyle(fontSize: 12.5, color: Color(0xFFCF1322))),
          ),
        ],
      ),
    );
  }

  String _fmtBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }
}

class _TestFile {
  final String uri;
  final String name;
  final int size;
  const _TestFile(this.uri, this.name, this.size);
}

class _DirTask {
  final String uri;
  final int depth;
  const _DirTask(this.uri, this.depth);
}
