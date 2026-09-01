import 'package:flutter/material.dart';

/// 设计令牌。
///
/// 颜色与字体只在这里取值一次，界面代码一律引用令牌，不写颜色字面量、不写
/// 字号。深浅两套配色是同一组语义槽位的两次取值，因此组件不需要判断当前是
/// 哪套主题——取到的 [RucColors] 已经是对的那一套。
///
/// 间距与圆角不随主题变化，用普通常量即可，不必进主题。

// ---------------------------------------------------------------------------
// 间距与圆角
// ---------------------------------------------------------------------------

/// 四的倍数构成的间距梯级。只用这几档，不在界面里写任意数值。
abstract final class Gap {
  static const xs = 4.0;
  static const s = 8.0;
  static const m = 12.0;
  static const l = 16.0;
  static const xl = 20.0;
  static const xxl = 28.0;
}

abstract final class Radii {
  static const card = 14.0;
  static const pill = 999.0;
}

// ---------------------------------------------------------------------------
// 颜色
// ---------------------------------------------------------------------------

@immutable
class RucColors extends ThemeExtension<RucColors> {
  const RucColors({
    required this.background,
    required this.surface,
    required this.surfaceMuted,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.brand,
    required this.brandMuted,
    required this.brandOnMuted,
    required this.warning,
  });

  /// 页面底色。
  final Color background;

  /// 卡片等抬起表面的底色。
  final Color surface;

  /// 表面之上再压一层的底色，用于角标、占位块。
  final Color surfaceMuted;

  /// 发丝级分隔线。
  final Color border;

  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;

  /// 人大红。作为强调色使用，不做大面积底色——满屏深红在手机上过重。
  final Color brand;

  /// 强调色的浅底，用于角标背景。
  final Color brandMuted;

  /// 压在 [brandMuted] 之上的文字色。深色主题下不能直接用 [brand]，对比度不够。
  final Color brandOnMuted;

  final Color warning;

  static const light = RucColors(
    background: Color(0xFFF7F6F4),
    surface: Color(0xFFFFFFFF),
    surfaceMuted: Color(0xFFF0EEEB),
    border: Color(0xFFE4E0DB),
    textPrimary: Color(0xFF1C1917),
    textSecondary: Color(0xFF6B635C),
    textTertiary: Color(0xFF9C938B),
    brand: Color(0xFF8C1D24),
    brandMuted: Color(0xFFF6E9E9),
    brandOnMuted: Color(0xFF8C1D24),
    warning: Color(0xFFB4690E),
  );

  static const dark = RucColors(
    background: Color(0xFF141312),
    surface: Color(0xFF1D1B1A),
    surfaceMuted: Color(0xFF272423),
    border: Color(0xFF332F2D),
    textPrimary: Color(0xFFF0EDEA),
    textSecondary: Color(0xFFA69D95),
    textTertiary: Color(0xFF7A716A),
    // 人大红原色压在深底上读不出来，深色主题下提亮并降饱和。
    brand: Color(0xFFE0808A),
    brandMuted: Color(0xFF3A2124),
    brandOnMuted: Color(0xFFE9A3AA),
    warning: Color(0xFFDDA05A),
  );

  @override
  RucColors copyWith() => this;

  /// 不做插值：深浅两套之间没有中间状态，切换主题时整套换掉。
  @override
  RucColors lerp(ThemeExtension<RucColors>? other, double t) =>
      t < 0.5 ? this : (other as RucColors? ?? this);
}

// ---------------------------------------------------------------------------
// 字体
// ---------------------------------------------------------------------------

/// 按用途命名的字体样式，颜色已经取好。
///
/// 不用 Material 的 `titleMedium` / `bodySmall` 这类槽位名：那套命名对不上本
/// 应用的实际用途，每次使用都要在心里换算一遍。
@immutable
class RucTypography extends ThemeExtension<RucTypography> {
  const RucTypography({
    required this.pageTitle,
    required this.cardTitle,
    required this.rowTitle,
    required this.rowMeta,
    required this.body,
    required this.badge,
    required this.action,
  });

  final TextStyle pageTitle;
  final TextStyle cardTitle;
  final TextStyle rowTitle;
  final TextStyle rowMeta;
  final TextStyle body;
  final TextStyle badge;
  final TextStyle action;

  /// 行高比英文界面略松：中文字面方正、无升降部，同样的行距会显得更挤。
  static RucTypography of(RucColors c) => RucTypography(
        pageTitle: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w600,
            height: 1.25,
            color: c.textPrimary),
        cardTitle: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            height: 1.3,
            color: c.textPrimary),
        rowTitle: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w400,
            height: 1.45,
            color: c.textPrimary),
        rowMeta: TextStyle(fontSize: 12.5, height: 1.3, color: c.textTertiary),
        body: TextStyle(fontSize: 14.5, height: 1.55, color: c.textSecondary),
        badge: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            height: 1.2,
            letterSpacing: 0.2),
        action: TextStyle(
            fontSize: 13.5, fontWeight: FontWeight.w500, color: c.brand),
      );

  @override
  RucTypography copyWith() => this;

  @override
  RucTypography lerp(ThemeExtension<RucTypography>? other, double t) =>
      t < 0.5 ? this : (other as RucTypography? ?? this);
}

// ---------------------------------------------------------------------------

extension RucTheme on BuildContext {
  RucColors get colors => Theme.of(this).extension<RucColors>()!;
  RucTypography get type => Theme.of(this).extension<RucTypography>()!;
}
