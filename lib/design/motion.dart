import 'package:flutter/widgets.dart';

/// 动效令牌。
///
/// 设计规范把状态变化分成四类，每类一种曲线、一档节奏，界面代码只取这里的值，
/// 不在调用处写时长与曲线：
///
/// | 类别 | 例子 | 取 |
/// |---|---|---|
/// | 即时反馈 | 按压、选中、开关 | [press] / [pressCurve] |
/// | 元素进出与变化 | 出现、消失、换内容、改大小 | [enter] / [exit]，[enterCurve] / [exitCurve] |
/// | 页面与层级转场 | 弹出面板、滚到某处 | [page] / [pageCurve] |
/// | 跟手与惯性 | 拖动、松手回位、让位 | [spring]，速度从手势接过来 |
///
/// 开了系统的「减少动态效果」时，位移与缩放直接到位，见 [reduced]。
abstract final class Motion {
  /// 即时反馈：按下立即响应，松开时回弹。
  static const press = Duration(milliseconds: 120);
  static const pressCurve = Curves.easeOutCubic;

  /// 元素进入、变化：快速减速。
  static const enter = Duration(milliseconds: 240);
  static const enterCurve = Cubic(0.2, 0, 0, 1);

  /// 元素退出：比进入更快。同样一出手就快：退场多半是点出来的，前几十毫秒看不出动静，
  /// 就像没点着。
  static const exit = Duration(milliseconds: 160);
  static const exitCurve = Cubic(0.2, 0, 0, 1);

  /// 同一个控制器倒着放（1 回到 0）时用的曲线，接在 `reverseCurve` 上。
  ///
  /// 倒放时曲线是从右往左读的：照搬 [enterCurve] 会先停着不动、最后一下子没了，看着像没反应。
  /// 翻过来以后，倒放也是一出手就走、落点前慢下来。
  static final backCurve = enterCurve.flipped;

  /// 页面与层级转场，稍慢，交代前后关系。
  static const page = Duration(milliseconds: 360);
  static const pageCurve = Cubic(0.2, 0, 0, 1);

  /// 底部面板收回去。比进来快，但走的路有大半屏长，取 [exit] 那一档就只剩两三帧看得见。
  static const sheetExit = Duration(milliseconds: 240);

  /// 从一个圆钮展开成整页（进入助手）、再收回圆钮。与 [page] 同一条曲线，慢一档：
  /// 圆要从圆钮那么大一直长到盖住整屏，走的路比横推长。
  static const reveal = Duration(milliseconds: 420);

  /// 进行中的一行字上那道光扫过一遍的时长（助手的过程行）。循环播放，不是进出。
  static const shimmer = Duration(milliseconds: 1800);

  /// 跟手的东西松手以后、被推开的东西让位时用的弹簧。
  ///
  /// 阻尼比略低于 1：落位时有一点点收住的感觉，但不越过终点来回晃（规范里的
  /// 「不做回弹过头」）。刚度定在约 0.3 秒落定，与 [enter] 同一档快慢。
  static final spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 380,
    ratio: 0.92,
  );

  /// 系统要求减少动态效果。位移、缩放类的动效此时直接切换。
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// 减少动态效果时为零，否则原样交回。
  static Duration of(BuildContext context, Duration d) =>
      reduced(context) ? Duration.zero : d;
}
