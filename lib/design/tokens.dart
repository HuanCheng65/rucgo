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
    required this.courses,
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

  /// 课表上给各门课分色的色板，见 [CoursePalette]。放在这里而不是让界面直接取
  /// [CoursePalette]，是为了让组件照旧「取到的就是当前主题那一套」，不必自己判断。
  final List<CourseTint> courses;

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
    courses: CoursePalette.light,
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
    courses: CoursePalette.dark,
  );

  @override
  RucColors copyWith() => this;

  /// 不做插值：深浅两套之间没有中间状态，切换主题时整套换掉。
  @override
  RucColors lerp(ThemeExtension<RucColors>? other, double t) =>
      t < 0.5 ? this : (other as RucColors? ?? this);
}

// ---------------------------------------------------------------------------
// 课程色板
// ---------------------------------------------------------------------------

/// 一门课在表上的底色与字色。
class CourseTint {
  const CourseTint({required this.surface, required this.text});

  final Color surface;
  final Color text;
}

/// 课表上给各门课分色用的色板。
///
/// **一学期之内绝不重复**是硬要求（本科一学期十几门课很常见），所以留了二十档，
/// 比任何一学期真会选的门数都多出一截。分到哪一档由 [CourseTints] 决定并存在磁盘上。
///
/// 二十个色相等距铺开，**明度与彩度全部相同，只有色相在变**。色值是算出来的，不是
/// 挑出来的，为的是三条同时成立：
///
/// 1. **每一块与页面底色的明度差一致**——浅色主题下每块都是 1.33，深色主题下都是
///    1.60。差一点都不行：绿色对相对亮度的贡献是蓝色的十倍，凭眼睛挑颜色，同一张表
///    上绿的那门会淡到看不出是一块，蓝的那门却像被框了起来。
/// 2. **两两之间都分得开**——任意两档的色差（CIEDE2000）不低于 3.9，而人眼刚能分辨
///    的阈值约是 2.3。彩度取的是「二十个色相都够得着」的那个值：只要有一个色相被顶
///    到色域边界，那一档就会比别的艳，一眼看去就不是一套的。
/// 3. **字压在自己那块底色上不低于 7:1**——表上的字只有十一像素，WCAG AA 的 4.5 在
///    这个尺寸上不够用。
abstract final class CoursePalette {
  static const light = [
    CourseTint(surface: Color(0xFFFECAD3), text: Color(0xFF6C293A)), // 8°
    CourseTint(surface: Color(0xFFFFCBC7), text: Color(0xFF6C2B2C)), // 26°
    CourseTint(surface: Color(0xFFFCCDBE), text: Color(0xFF693221)), // 44°
    CourseTint(surface: Color(0xFFF5D0B6), text: Color(0xFF5F3614)), // 62°
    CourseTint(surface: Color(0xFFECD4B2), text: Color(0xFF543C0C)), // 80°
    CourseTint(surface: Color(0xFFE1D7B2), text: Color(0xFF47410A)), // 98°
    CourseTint(surface: Color(0xFFD4DBB5), text: Color(0xFF384510)), // 116°
    CourseTint(surface: Color(0xFFC7DEBB), text: Color(0xFF26481B)), // 134°
    CourseTint(surface: Color(0xFFBAE0C5), text: Color(0xFF0B4A28)), // 152°
    CourseTint(surface: Color(0xFFB0E2D0), text: Color(0xFF004938)), // 170°
    CourseTint(surface: Color(0xFFA8E2DC), text: Color(0xFF014844)), // 188°
    CourseTint(surface: Color(0xFFA5E2E7), text: Color(0xFF03474C)), // 206°
    CourseTint(surface: Color(0xFFA7E0F1), text: Color(0xFF044654)), // 224°
    CourseTint(surface: Color(0xFFAEDEF8), text: Color(0xFF03455C)), // 242°
    CourseTint(surface: Color(0xFFBADBFC), text: Color(0xFF01466A)), // 260°
    CourseTint(surface: Color(0xFFC8D7FC), text: Color(0xFF194070)), // 278°
    CourseTint(surface: Color(0xFFD7D3F9), text: Color(0xFF3B3B6C)), // 296°
    CourseTint(surface: Color(0xFFE5CFF2), text: Color(0xFF503463)), // 314°
    CourseTint(surface: Color(0xFFF1CCE9), text: Color(0xFF5F2E57)), // 332°
    CourseTint(surface: Color(0xFFFACADE), text: Color(0xFF682A49)), // 350°
  ];

  static const dark = [
    CourseTint(surface: Color(0xFF532E36), text: Color(0xFFFFB6C3)), // 8°
    CourseTint(surface: Color(0xFF532F2E), text: Color(0xFFFFBBB7)), // 26°
    CourseTint(surface: Color(0xFF513127), text: Color(0xFFFEBDA8)), // 44°
    CourseTint(surface: Color(0xFF4C3422), text: Color(0xFFF5C29D)), // 62°
    CourseTint(surface: Color(0xFF46371E), text: Color(0xFFE8C797)), // 80°
    CourseTint(surface: Color(0xFF3E391E), text: Color(0xFFD6CA94)), // 98°
    CourseTint(surface: Color(0xFF363C20), text: Color(0xFFC7D19B)), // 116°
    CourseTint(surface: Color(0xFF2D3E25), text: Color(0xFFB4D6A4)), // 134°
    CourseTint(surface: Color(0xFF233F2C), text: Color(0xFFA2D9B2)), // 152°
    CourseTint(surface: Color(0xFF174034), text: Color(0xFF91DBC2)), // 170°
    CourseTint(surface: Color(0xFF0B403C), text: Color(0xFF83DBD2)), // 188°
    CourseTint(surface: Color(0xFF004044), text: Color(0xFF7AD8E0)), // 206°
    CourseTint(surface: Color(0xFF013F4B), text: Color(0xFF7CD6EE)), // 224°
    CourseTint(surface: Color(0xFF0D3E51), text: Color(0xFF8BD5FB)), // 242°
    CourseTint(surface: Color(0xFF1D3C53), text: Color(0xFFA0D1FF)), // 260°
    CourseTint(surface: Color(0xFF2B3954), text: Color(0xFFB6CCFF)), // 278°
    CourseTint(surface: Color(0xFF383651), text: Color(0xFFCBC6FC)), // 296°
    CourseTint(surface: Color(0xFF43334D), text: Color(0xFFE0C1F3)), // 314°
    CourseTint(surface: Color(0xFF4B3146), text: Color(0xFFF0BCE6)), // 332°
    CourseTint(surface: Color(0xFF502F3E), text: Color(0xFFFCB9D6)), // 350°
  ];

  static const count = 20;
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
