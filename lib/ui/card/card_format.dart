import 'package:flutter/material.dart';

import '../../design/tokens.dart';

/// 分 → 「4.30」。
String yuan(int cents) {
  final abs = cents.abs();
  return '${cents < 0 ? '-' : ''}${abs ~/ 100}.${(abs % 100).toString().padLeft(2, '0')}';
}

/// 分 → 「¥4.30」。
String yuanSign(int cents) =>
    cents < 0 ? '−¥${yuan(-cents)}' : '¥${yuan(cents)}';

/// 流水里的金额：支出「−1.06」、入账「+10.00」。
///
/// 用真正的减号（U+2212）而不是连字符：等宽数字里连字符比数字窄一截，一列金额的
/// 符号就对不齐了。
String signedYuan(int cents) =>
    cents < 0 ? '−${yuan(-cents)}' : '+${yuan(cents)}';

/// 电量：整数不带小数点，否则保留一位。
String kwh(double value) =>
    value == value.roundToDouble() ? '${value.round()}' : value.toStringAsFixed(1);

/// 「数字 + 单位」排在同一条基线上，单位小一截。
class FigureWithUnit extends StatelessWidget {
  const FigureWithUnit({
    super.key,
    required this.figure,
    required this.unit,
    required this.style,
    this.color,
  });

  final String figure;
  final String unit;
  final TextStyle style;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: figure, style: style.copyWith(color: color)),
        TextSpan(text: ' $unit', style: t.unit.copyWith(color: color)),
      ]),
    );
  }
}

/// 圆形图标加名字，用在校园卡页的功能行与「全部功能」里。
class RoundAction extends StatelessWidget {
  const RoundAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.iconColor,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? iconColor;

  /// 实心黑底。窗口前那个最常用的动作用它。
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final background = RoundActionBackground.of(context) ?? c.surface;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.inner),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.xs),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: filled ? c.textPrimary : background,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon,
                    size: 22,
                    color: filled ? c.surface : (iconColor ?? c.textPrimary)),
              ),
              const SizedBox(height: 6),
              Text(label,
                  style: context.type.badge
                      .copyWith(fontSize: 13, fontWeight: FontWeight.w700,
                          color: c.textPrimary)),
            ],
          ),
        ),
      ),
    );
  }
}

/// 给一片 [RoundAction] 换圆底的颜色。
///
/// 圆底默认是白的，压在页面底色上；放进白色的面板里就得换成页面底色，否则看不出
/// 是个按钮。
class RoundActionBackground extends InheritedWidget {
  const RoundActionBackground({
    super.key,
    required this.color,
    required super.child,
  });

  final Color color;

  static Color? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<RoundActionBackground>()
      ?.color;

  @override
  bool updateShouldNotify(RoundActionBackground old) => old.color != color;
}

/// 二级页面的顶部：一个返回按钮，下面是粗体大标题。
///
/// 不用 AppBar 的居中小标题：这套样式里页面名就是页面上最大的字。
class CardPageHeader extends StatelessWidget {
  const CardPageHeader({super.key, required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, 0, 0),
          child: BackButton(color: context.colors.textPrimary),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
              pageInset + Gap.xs, Gap.xs, pageInset, Gap.l),
          child: Row(
            children: [
              Expanded(child: Text(title, style: context.type.pageTitle)),
              ?trailing,
            ],
          ),
        ),
      ],
    );
  }
}
