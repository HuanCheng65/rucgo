import 'dart:ui' show lerpDouble;

import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';

/// 欢迎页的开场：第一次打开时，从系统启动画面一镜到底接到欢迎页。
///
/// 这是欢迎页这一处例外里的一段编排，不是可以挪用的动效令牌：各段的时长、延迟与
/// 曲线只在这里出现，规格见 docs/design.md「欢迎页」。时间一律从欢迎页的第一帧算，
/// 单位毫秒。
abstract final class Opening {
  /// 整段的长度：最后一段「先随便看看」在 2650 毫秒淡入完。
  static const total = Duration(milliseconds: 2700);

  /// 开了「减少动态效果」时不播位移，整页一次淡入。
  static const reducedFade = Duration(milliseconds: 300);

  /// 磁贴落定以后开始慢浮动的时刻。
  static const floatFrom = 2400.0;

  /// 进出类默认曲线。
  static const enterCurve = Cubic(0.2, 0.8, 0.2, 1);

  /// 安卓 12 起系统启动画面上那枚标志的直径：108 画布的前景按 288dp 画，圆占画布的
  /// 50.4。开场第一帧的标志与它重合，见 android/app/src/main/res/values-v31。
  static const splashMarkDiameter = 288 * 50.4 / 108;

  /// 标志最后落在标语上方的槽位：圆的直径，以及它与标语的间距。
  static const markDiameter = 44.0;
  static const markGap = 18.0;

  // 标志：1300 毫秒，按关键帧分段，每段各走一遍曲线（与 CSS 关键帧的做法一样）。
  static const _markDuration = 1300.0;
  static const _markCurve = Cubic(0.45, 0, 0.2, 1);
  static const _markStops = [0.0, 0.18, 0.34, 0.62, 1.0];

  /// 标志直径相对启动画面的倍数；最后一帧落到 [markDiameter]。
  static const _markScales = [1.0, 0.92, 1.04, 0.8, markDiameter / splashMarkDiameter];

  /// 标志走过的路占全程位移的比例，横竖分开：竖向先走得多，走出一道向左下的弧。
  static const _markX = [0.0, 0.0, 0.0, 0.35, 1.0];
  static const _markY = [0.0, 0.0, 0.0, 0.7, 1.0];

  // 磁贴：六张同时沿平面法线从上方落到桌面，起始高度与起步略有不同，形成视差。
  // 顺序同主视觉：课程、校园卡、电量、研讨室、成绩、周次。
  static const _cardHeights = [170.0, 140.0, 190.0, 150.0, 180.0, 130.0];
  static const _cardDelays = [550.0, 590.0, 570.0, 610.0, 580.0, 600.0];
  static const _cardDuration = 1250.0;
  static const _cardCurve = Cubic(0.22, 1, 0.36, 1);

  /// 磁贴落下前的阴影：散而淡；落定时收成主视觉的那一道。
  static const cardShadowFrom = BoxShadow(
    color: Color(0x002A0508),
    offset: Offset(0, 80),
    blurRadius: 90,
  );
  static const cardShadow = BoxShadow(
    color: Color(0x552A0508),
    offset: Offset(0, 30),
    blurRadius: 40,
  );
}

/// 磁贴在开场里某一刻的样子。
typedef CardDrop = ({double z, double opacity, BoxShadow shadow});

/// 开场在某一时刻各部分的进度。
class OpeningFrame {
  /// 时间轴上第 [ms] 毫秒。
  const OpeningFrame.at(this.ms);

  /// 开场结束后的样子。
  static const end = OpeningFrame.at(double.infinity);

  final double ms;

  double _segment(double delay, double duration, Curve curve) =>
      curve.transform(((ms - delay) / duration).clamp(0.0, 1.0));

  /// 标志进度 [p] 处按关键帧插值，各帧的位置见 [Opening._markStops]。
  static double _keyframes(double p, List<double> values) {
    const stops = Opening._markStops;
    if (p >= 1) return values.last;
    var i = 0;
    while (p > stops[i + 1]) {
      i++;
    }
    final local = (p - stops[i]) / (stops[i + 1] - stops[i]);
    return lerpDouble(values[i], values[i + 1], Opening._markCurve.transform(local))!;
  }

  double get _markProgress => (ms / Opening._markDuration).clamp(0.0, 1.0);

  /// 标志此刻的直径。
  double get markDiameter =>
      Opening.splashMarkDiameter * _keyframes(_markProgress, Opening._markScales);

  /// 标志从屏幕正中走向槽位，已走过的比例。
  Offset get markTravel =>
      Offset(_keyframes(_markProgress, Opening._markX), _keyframes(_markProgress, Opening._markY));

  /// 第 [i] 张磁贴：离桌面的高度、不透明度、阴影。
  CardDrop card(int i) {
    final t = _segment(Opening._cardDelays[i], Opening._cardDuration, Opening._cardCurve);
    return (
      z: Opening._cardHeights[i] * (1 - t),
      opacity: t,
      shadow: BoxShadow.lerp(Opening.cardShadowFrom, Opening.cardShadow, t)!,
    );
  }

  /// 底色上那层径向渐变。
  double get backdrop => _segment(600, 1000, Opening.enterCurve);

  /// 主视觉下沿往下压暗的那一层。
  double get shade => _segment(1000, 800, Opening.enterCurve);

  /// 标语的第 [i] 个字。
  double titleChar(int i) => _segment(1500 + i * 60.0, 520, Opening.enterCurve);

  double get subtitle => _segment(1900, 500, Opening.enterCurve);

  double get signIn => _segment(2100, 500, Opening.enterCurve);

  double get browse => _segment(2250, 400, Opening.enterCurve);

  /// 磁贴该开始慢浮动了。
  bool get floating => ms >= Opening.floatFrom;
}
