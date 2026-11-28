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
  /// 磁贴与卡片。圆角大是这套样式的一半性格，另一半是粗字。
  static const card = 28.0;

  /// 磁贴里再套的小块（列表行图标底、筛选格）。
  static const inner = 12.0;

  static const pill = 999.0;
}

/// 页面左右的留白。磁贴贴着它排，标题比它再往里缩一点（[Gap.xs]），视觉上才齐。
const pageInset = 20.0;

/// 主按钮的高度。窗口前单手点的东西，比 Material 默认的 40 厚得多。
const actionHeight = 56.0;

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
    required this.positive,
    required this.cardSurface,
    required this.onCardSurface,
    required this.electricity,
    required this.onElectricity,
    required this.water,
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

  /// 入账金额（充值、补助）。只用在数字上，不做底色。
  final Color positive;

  /// 一卡通余额那块磁贴的底色。**每屏至多一块**，它标出「这是钱」。
  ///
  /// 不能直接用 [brand]：深色主题下 [brand] 提亮成了粉色，压白字读不清；这块磁
  /// 贴在两套主题里都是深红底白字。
  final Color cardSurface;
  final Color onCardSurface;

  /// 宿舍电量那块磁贴。
  final Color electricity;
  final Color onElectricity;

  /// 用水码的图标与数字。
  final Color water;

  /// 课表上给各门课分色的色板，见 [CoursePalette]。放在这里而不是让界面直接取
  /// [CoursePalette]，是为了让组件照旧「取到的就是当前主题那一套」，不必自己判断。
  final List<CourseTint> courses;

  /// 底色比磁贴深一档，磁贴靠这一档色差浮起来，不用阴影也不用描边。
  static const light = RucColors(
    background: Color(0xFFEEECE8),
    surface: Color(0xFFFFFFFF),
    surfaceMuted: Color(0xFFEEECE8),
    border: Color(0xFFE2DED9),
    textPrimary: Color(0xFF161413),
    textSecondary: Color(0xFF6F6862),
    // 压在白底上 4.7:1。原先那档更浅，十二三像素的附注读着吃力。
    textTertiary: Color(0xFF7A736D),
    brand: Color(0xFF8C1D24),
    brandMuted: Color(0xFFF6E9E9),
    brandOnMuted: Color(0xFF8C1D24),
    warning: Color(0xFFB4690E),
    positive: Color(0xFF2E7A4E),
    cardSurface: Color(0xFF8C1D24),
    onCardSurface: Color(0xFFFFFFFF),
    electricity: Color(0xFFF2DFC2),
    onElectricity: Color(0xFF3F2C08),
    water: Color(0xFF1F7C75),
    courses: CoursePalette.light,
  );

  static const dark = RucColors(
    background: Color(0xFF141312),
    surface: Color(0xFF1F1D1C),
    surfaceMuted: Color(0xFF2A2726),
    border: Color(0xFF34302E),
    textPrimary: Color(0xFFF2EFEC),
    textSecondary: Color(0xFFA9A098),
    textTertiary: Color(0xFF8C837C),
    // 人大红原色压在深底上读不出来，深色主题下提亮并降饱和。
    brand: Color(0xFFE0808A),
    brandMuted: Color(0xFF3A2124),
    brandOnMuted: Color(0xFFE9A3AA),
    warning: Color(0xFFDDA05A),
    positive: Color(0xFF7CCB98),
    cardSurface: Color(0xFF7A1A20),
    onCardSurface: Color(0xFFFFFFFF),
    electricity: Color(0xFF4A3A1F),
    onElectricity: Color(0xFFF2DFC2),
    water: Color(0xFF7AD8CF),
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
    required this.figureXL,
    required this.figureL,
    required this.figureM,
    required this.unit,
  });

  final TextStyle pageTitle;

  /// 金额、电量这类「就是为了看这个数」的数字。等宽、最粗、字距收紧。
  ///
  /// 三档分别给：余额卡上的主数字、磁贴上的数字、标题行右侧的合计。
  final TextStyle figureXL;
  final TextStyle figureL;
  final TextStyle figureM;

  /// 跟在数字后面的单位（kWh），比数字小一大截但同样粗，读起来是一个整体。
  final TextStyle unit;
  final TextStyle cardTitle;
  final TextStyle rowTitle;
  final TextStyle rowMeta;
  final TextStyle body;
  final TextStyle badge;
  final TextStyle action;

  /// 行高比英文界面略松：中文字面方正、无升降部，同样的行距会显得更挤。
  ///
  /// 主次靠字重拉开，不靠颜色：页面标题最粗，磁贴标题次之，正文常规。
  static RucTypography of(RucColors c) => RucTypography(
        pageTitle: TextStyle(
            fontSize: 32,
            fontWeight: FontWeight.w900,
            height: 1.2,
            letterSpacing: -0.5,
            color: c.textPrimary),
        cardTitle: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w700,
            height: 1.3,
            color: c.textPrimary),
        figureXL: _figure(56, -2, c.textPrimary),
        figureL: _figure(34, -1, c.textPrimary),
        figureM: _figure(20, 0, c.textPrimary),
        unit: TextStyle(
            fontSize: 16, fontWeight: FontWeight.w700, color: c.textPrimary),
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

  /// 数字字体是可变字重的 Manrope。**`fontWeight` 与 `fontVariations` 都要写**：
  /// 前者决定字体匹配，后者才真正把可变轴拨到 800；只写前者，有的平台会用 400 的
  /// 字形去合成粗体，笔画糊成一团。
  static TextStyle _figure(double size, double tracking, Color color) =>
      TextStyle(
        fontFamily: 'Manrope',
        fontSize: size,
        fontWeight: FontWeight.w800,
        fontVariations: const [FontVariation.weight(800)],
        height: 1,
        letterSpacing: tracking,
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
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
