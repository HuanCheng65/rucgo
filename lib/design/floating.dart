import 'package:flutter/widgets.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
// 底栏自己的玻璃由这个函数解析；别的浮在底部的玻璃件取同一个结果，和底栏才是同
// 一块材质。库没有把它放进公开接口。
// ignore: implementation_imports
import 'package:liquid_glass_widgets/src/widgets/surfaces/tab_bar_bottom_internal.dart'
    show resolveBarGlassSettings;

import '../debug/render_switches.dart';
import 'tokens.dart';

/// 是否处于高对比度／减少透明度模式。
///
/// 按 Apple HIG 无障碍要求，自定义液态玻璃在开启高对比度或减少透明度时需退化为实色
/// 表面，保证文字与图标清晰可读。
bool rucReduceTransparency(BuildContext context) =>
    MediaQuery.highContrastOf(context);

/// 浮在页面底部、和底栏并排或替代底栏的玻璃件（助手圆钮、输入条）用的玻璃参数：与
/// [GlassTabBar.bottom] 解析出来的材质一致。
///
/// 在 `GlassBackdropGroup` 开启 `distinctFilters` 时，`frostWeight != 1` 会让每个
/// 成员各自构造 `ImageFilter.compose(blur, ColorFilter)`，在 Impeller 上退化为多次
/// 整屏过滤；保持 `frostWeight: 1` 让磨砂走原生裁剪的 `ImageFilter.blur`，完整保留
/// 高画质折射、磨砂云雾、幻影与边缘高光。
LiquidGlassSettings floatingGlassSettings(BuildContext context) {
  if (rucReduceTransparency(context)) {
    return LiquidGlassSettings(
      glassColor: context.colors.surface,
      blur: 0,
      frostOpacity: 1,
      frostWeight: 1.0,
    );
  }
  final settings = resolveBarGlassSettings(context, null).copyWith(frostWeight: 1.0);
  // 排查卡顿用：去掉磨砂里透出的幻影，量它在真机上的开销。
  return DebugRender.frostGhost.value ? settings : settings.copyWith(frostOpacity: 1);
}

/// 与底栏同一档画质。底栏不传 quality 时取的就是它。排查卡顿时可在调试页临时降为标准。
GlassQuality get floatingGlassQuality =>
    DebugRender.premiumGlass.value ? GlassQuality.premium : GlassQuality.standard;

/// 浮在底部的东西后面那一段：越往下越糊、底色越浓，到浮层上方渐渐清楚。内容滚到
/// 浮层后面时不是被一条直线切开，而是慢慢没进去。[t] 为 1 时完全显出，随浮层让开
/// 降到 0。与顶栏是同一种渐进模糊。
class RucBottomFade extends StatelessWidget {
  const RucBottomFade({super.key, this.t = 1, this.color});

  final double t;

  /// 渐隐成什么颜色，不给就是 `background`。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (t <= 0) return const SizedBox.shrink();
    final bg = color ?? context.colors.background;
    final opaque = rucReduceTransparency(context);
    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!opaque)
            ValueListenableBuilder(
              valueListenable: DebugRender.blur,
              builder: (context, on, _) => on
                  ? ProgressiveBlur(
                      maxSigma: 6 * t,
                      direction: ProgressiveBlurDirection.bottomToTop,
                    )
                  : const SizedBox.expand(),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  bg.withValues(alpha: 0),
                  bg.withValues(alpha: (opaque ? 0.92 : 0.7) * t),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 能放进顶栏共用玻璃的东西：图标按钮、打开菜单的按钮。
///
/// 顶栏右边有几个这样的按钮时合成一枚玻璃，靠它认。把按钮包成自己的组件（应用的
/// 「⋯」）时也要写上，漏了就各画一枚。
abstract interface class RucBarItem implements Widget {}

/// 这一块已经在一枚共用的玻璃里：里面的按钮只画图标，不再各自套玻璃。
class RucGlassGroup extends InheritedWidget {
  const RucGlassGroup({super.key, required super.child});

  static bool contains(BuildContext context) => context.dependOnInheritedWidgetOfExactType<RucGlassGroup>() != null;

  @override
  bool updateShouldNotify(RucGlassGroup oldWidget) => false;
}
