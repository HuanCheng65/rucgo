import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/ui/assistant/remi.dart';

/// 按 60 帧一秒往前推 [seconds] 秒。
void _run(RemiMotion m, double seconds) {
  for (var t = 0.0; t < seconds; t += 1 / 60) {
    m.advance(1 / 60);
  }
}

/// 此刻的外形与 [s] 差多少（各采样点半径之差的最大值）。
double _off(RemiMotion m, RemiShape s) {
  var worst = 0.0;
  for (var i = 0; i < remiSamples; i++) {
    worst = math.max(worst, (m.shape[i] - s.radius(i / remiSamples * 2 * math.pi)).abs());
  }
  return worst;
}

void main() {
  test('七瓣饼干有一瓣朝正上方', () {
    expect(RemiShape.cookie7.radius(-math.pi / 2), closeTo(1, 1e-9));
    final m = RemiMotion(RemiMood.idle);
    expect(_off(m, RemiShape.cookie7), 0);
  });

  test('待命：不呼吸；只在眨眼与看向的那几段在动，其余时间停着并说出还要等多久', () {
    final m = RemiMotion(RemiMood.idle);
    expect(m.moving, isFalse);
    expect(m.untilNext, closeTo(2.4, 1e-9));
    var still = 0, busy = 0;
    var blink = 1.0, left = 0.0;
    for (var i = 0; i < 60 * 16; i++) {
      m.advance(1 / 60);
      expect(m.scale, 1);
      m.moving ? busy++ : still++;
      blink = math.min(blink, m.leftEyeScaleY);
      left = math.min(left, m.lookX);
    }
    // 16 秒里：眨眼 3 次各 0.15 秒，看向 6 次各 0.4 秒，约 2.85 秒在动。
    expect(busy / 60, closeTo(2.85, 0.2));
    expect(blink, lessThan(0.2));
    expect(left, closeTo(-3, 1e-6));
  });

  test('待命：像界面那样停停走走跑上十分钟，每分钟出帧的时长不变', () {
    final m = RemiMotion(RemiMood.idle);
    final busy = List.filled(10, 0.0);
    var t = 0.0;
    var steps = 0;
    while (t < 600 && steps++ < 200000) {
      if (m.moving) {
        m.advance(1 / 120);
        busy[(t / 60).floor().clamp(0, 9)] += 1 / 120;
        t += 1 / 120;
      } else {
        final wait = m.untilNext!;
        expect(wait, greaterThan(0));
        m.advance(wait);
        t += wait;
      }
    }
    expect(t, greaterThanOrEqualTo(600), reason: '时钟没有走下去');
    // 一分钟约 13 次眨眼（各 0.15 秒）与 22.5 次看向（各 0.4 秒），约 11 秒在动。
    for (final b in busy) {
      expect(b, closeTo(11, 1));
    }
  });

  test('待命：停着时跳过等待的那段，样子不变', () {
    final m = RemiMotion(RemiMood.idle);
    _run(m, 3);
    final x = m.lookX;
    final wait = m.untilNext!;
    expect(wait, greaterThan(0));
    m.advance(wait);
    expect(m.lookX, closeTo(x, 1e-6));
    expect(m.moving, isTrue);
  });

  test('想：420 毫秒变成九瓣饼干，转起来，眼睛往右上看、纵向 0.8', () {
    final m = RemiMotion(RemiMood.idle)..mood = RemiMood.thinking;
    _run(m, 0.2);
    expect(_off(m, RemiShape.cookie9), greaterThan(0));
    _run(m, 0.6);
    expect(_off(m, RemiShape.cookie9), lessThan(1e-9));
    expect(m.rotation, greaterThan(0.3));
    expect(m.lookX, closeTo(4, 1e-6));
    expect(m.lookY, closeTo(-5, 1e-6));
  });

  test('做事：每 0.75 秒换一种外形', () {
    final m = RemiMotion(RemiMood.thinking)..mood = RemiMood.working;
    _run(m, 0.7);
    expect(_off(m, RemiShape.cookie9), lessThan(1e-9));
    _run(m, 0.75);
    expect(_off(m, RemiShape.clover), lessThan(1e-9));
    _run(m, 0.75);
    expect(_off(m, RemiShape.sun), lessThan(1e-9));
    _run(m, 0.75);
    expect(_off(m, RemiShape.burst), lessThan(1e-9));
  });

  test('完成：变成太阳并弹一下，0.9 秒后回到七瓣饼干，转角归零，然后停下', () {
    final m = RemiMotion(RemiMood.working);
    _run(m, 1);
    m.mood = RemiMood.done;
    _run(m, 0.3);
    expect(m.scale, greaterThan(1.05));
    _run(m, 0.5);
    expect(_off(m, RemiShape.sun), lessThan(1e-9));
    expect(m.smileOpacity, 1);
    expect(m.eyesOpacity, 0);
    _run(m, 3);
    expect(_off(m, RemiShape.cookie7), lessThan(1e-9));
    expect(m.rotation, 0);
    expect(m.moving, isFalse);
  });

  test('出错：左右抖一下，眼睛变横线、往下沉 3，然后停下', () {
    final m = RemiMotion(RemiMood.thinking);
    _run(m, 1);
    m.mood = RemiMood.error;
    var left = 0.0, right = 0.0;
    for (var i = 0; i < 30; i++) {
      m.advance(1 / 60);
      left = math.min(left, m.shift);
      right = math.max(right, m.shift);
    }
    expect(left, lessThan(-3.5));
    expect(right, greaterThan(3.5));
    _run(m, 1);
    expect(m.shift, 0);
    expect(m.flatOpacity, 1);
    expect(m.lookY, closeTo(3, 1e-6));
    _run(m, 2);
    expect(m.moving, isFalse);
  });

  test('打招呼：只眨右眼，歪头到 -8°', () {
    final m = RemiMotion(RemiMood.idle)..greet();
    _run(m, 0.8);
    expect(m.rightEyeScaleY, closeTo(0.08, 1e-6));
    expect(m.leftEyeScaleY, 1);
    expect(m.tilt, closeTo(-8 * math.pi / 180, 1e-3));
    _run(m, 1);
    expect(m.tilt, 0);
  });

  test('一开始就是完成：直接是落定的样子，不动', () {
    final m = RemiMotion(RemiMood.done);
    expect(m.moving, isFalse);
    expect(m.smileOpacity, 1);
    expect(_off(m, RemiShape.cookie7), 0);
  });

  test('减少动态效果：换状态直接到位，不转不动', () {
    final m = RemiMotion(RemiMood.idle)..reduced = true;
    m.mood = RemiMood.thinking;
    expect(m.moving, isFalse);
    expect(_off(m, RemiShape.cookie9), 0);
    expect(m.rotation, 0);
    expect(m.lookY, -5);
  });

  test('减少动态效果：换状态会通知重画', () {
    final m = RemiMotion(RemiMood.thinking)..reduced = true;
    var notified = 0;
    m.addListener(() => notified++);
    m.mood = RemiMood.done;
    expect(notified, 1);
    expect(m.smileOpacity, 1);
  });

  test('完成后 0.9 秒内转成出错：照样落定停下', () {
    final m = RemiMotion(RemiMood.working)..mood = RemiMood.done;
    _run(m, 0.3);
    m.mood = RemiMood.error;
    _run(m, 4);
    expect(m.moving, isFalse);
    expect(_off(m, RemiShape.cookie7), lessThan(1e-9));
  });
}
