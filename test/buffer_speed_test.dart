import 'package:flutter_test/flutter_test.dart';

import 'package:cloudpavilion/page/preview/BufferingIndicator.dart';

void main() {
  const tier = 400000.0; // 约 400 KB/s 的档位码率

  Duration ms(int v) => Duration(milliseconds: v);

  test('首采样只建立基准，不产生速度', () {
    final m = BufferSpeedMeter();
    final v = m.sample(
      bufferedEnd: ms(4000),
      position: Duration.zero,
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    expect(v, 0);
    expect(m.hasSample, isFalse);
    expect(m.bytesPerSecond, 0);
  });

  test('正常增量：0.5 秒内缓冲多了 4 秒 → 8 倍速', () {
    final m = BufferSpeedMeter();
    m.sample(
      bufferedEnd: ms(4000),
      position: Duration.zero,
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    final v = m.sample(
      bufferedEnd: ms(8000),
      position: ms(500),
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    expect(v, closeTo(tier * 8, 1));
    expect(m.bytesPerSecond, closeTo(tier * 8, 1));
  });

  test('拖动进度导致的 bufferedEnd 跳 3000 秒不算下载（6048MB/s 回归）', () {
    final m = BufferSpeedMeter();
    m.sample(
      bufferedEnd: ms(4000),
      position: Duration.zero,
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    final v = m.sample(
      // 拖动到 3000 秒，缓冲区整体重排
      bufferedEnd: ms(3004000),
      position: ms(3000000),
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    expect(v, 0);
    expect(m.hasSample, isFalse);
    expect(m.bytesPerSecond, 0);
  });

  test('位置没动但缓冲猛增 3000 秒，同样丢弃', () {
    final m = BufferSpeedMeter();
    m.sample(
      bufferedEnd: ms(4000),
      position: Duration.zero,
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    final v = m.sample(
      bufferedEnd: ms(3004000),
      position: ms(400),
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    expect(v, 0);
    expect(m.bytesPerSecond, 0);
  });

  test('折算超过码率 20 倍的样本被丢弃', () {
    final m = BufferSpeedMeter();
    m.sample(
      bufferedEnd: ms(4000),
      position: Duration.zero,
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    // 0.4 秒内多 12 秒 = 30 倍速，超出可信范围
    final v = m.sample(
      bufferedEnd: ms(16000),
      position: ms(400),
      buffering: true,
      elapsedSeconds: 0.4,
      tierBytesPerSecond: tier,
    );
    expect(v, 0);
    expect(m.hasSample, isFalse);
  });

  test('切档 reset 后重新建立基准', () {
    final m = BufferSpeedMeter();
    m.sample(
      bufferedEnd: ms(4000),
      position: Duration.zero,
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    m.sample(
      bufferedEnd: ms(8000),
      position: ms(500),
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    expect(m.hasSample, isTrue);

    m.reset();
    expect(m.hasSample, isFalse);

    final v = m.sample(
      bufferedEnd: ms(200000),
      position: Duration.zero,
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    expect(v, 0); // 只重建基准
  });

  test('暂停且缓冲不再增长时读数归零', () {
    final m = BufferSpeedMeter();
    m.sample(
      bufferedEnd: ms(4000),
      position: Duration.zero,
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    m.sample(
      bufferedEnd: ms(8000),
      position: ms(500),
      buffering: true,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    m.sample(
      bufferedEnd: ms(8000),
      position: ms(1000),
      buffering: false,
      elapsedSeconds: 0.5,
      tierBytesPerSecond: tier,
    );
    expect(m.bytesPerSecond, 0);
  });
}
