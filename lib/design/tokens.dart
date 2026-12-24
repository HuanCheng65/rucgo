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

/// 圆角只有这几档。
///
/// 规则：圆角不超过元素高度的四分之一左右。超过了，矮的元素两头就成了半圆，看上去
/// 与胶囊无异，同一档圆角在高矮不同的元素上就不再是同一种形状。胶囊（[pill]）只留
/// 给本来就该是胶囊的小筛选标签；纯图标的圆按钮用正圆。
///
/// 套在另一个圆角块里、贴着它边缘的块要同心：内圆角 = 外圆角 − 两者之间的距离
/// （[concentric]），否则内外两条弧不平行，夹缝一头宽一头窄。
///
/// 画法一律用 [rucShape]：连续曲率（G2）的圆角，直边到圆弧之间没有曲率突变。
abstract final class Radii {
  /// 磁贴、卡片、列表块。
  static const card = 20.0;

  /// 对话框与悬浮的底部面板：压在整页之上的一整块，比卡片大一档。
  static const sheet = 28.0;

  /// 按钮、输入框、可选中的格子、单独成块的矮行。
  static const control = 14.0;

  /// 卡片里再套的小块：图标底、键帽、日期格、课程块。
  static const inner = 8.0;

  /// 色块图例、角标这类十几像素的小记号。
  static const mark = 4.0;

  static const pill = 999.0;

  /// 长成多行的输入框（助手的输入条）：一行时是胶囊，长高以后改用它，免得高高的一块
  /// 还是两头圆。
  static const field = 22.0;

  /// 套在圆角为 [outer] 的块里、离它边缘 [inset] 的块该用的圆角。
  static double concentric(double outer, double inset) =>
      (outer - inset).clamp(mark, outer);
}

/// 连续曲率（G2）圆角，与 iOS 的 `.continuous` 圆角同一种曲线。
///
/// 普通圆角是直线接圆弧，接缝处曲率从零跳到 1/r，看起来边角「折」了一下；这里
/// 曲率是渐变的，角更柔和，同样的半径看起来也略小一些。
RoundedSuperellipseBorder rucShape(double radius) =>
    RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(radius));

/// 页面左右的留白。磁贴贴着它排，标题比它再往里缩一点（[Gap.xs]），视觉上才齐。
const pageInset = 20.0;

/// 主按钮的高度。窗口前单手点的东西，比 Material 默认的 40 厚得多。
const actionHeight = 56.0;

/// 悬浮件（底栏、底部面板）与屏幕边、安全区之间的距离。底部面板与底栏取同一个
/// 值，两者的下缘才落在同一条线上。
const floatGap = Gap.s;

/// 浮在底部的整条（底栏连同助手圆钮、助手的输入条）左右离屏幕边多远。比 [pageInset]
/// 窄一点：浮层压在内容上，往外放一些才显得是另一层。
const floatInset = Gap.l;

/// 宽屏（平板、分屏窗口）下页面正文的最大宽度，避免卡片与文字被拉成一条长线。
const maxContentWidth = 680.0;

/// 宽屏下悬浮底部面板与悬浮底栏的最大宽度。
const maxSheetWidth = 560.0;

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
    required this.scrim,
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
    required this.settings,
    required this.placeHues,
    required this.highlight,
    required this.available,
    required this.onAvailable,
  });

  /// 页面底色。
  final Color background;

  /// 卡片等抬起表面的底色。
  final Color surface;

  /// 表面之上再压一层的底色，用于角标、占位块。
  final Color surfaceMuted;

  /// 发丝级分隔线。
  final Color border;

  /// 对话框、底部面板底下压暗整页的那一层。浮层与页面靠它分开，浮层本身不加
  /// 阴影、不加描边。
  final Color scrim;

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

  /// 设置首页各类的方底颜色，见 [SettingsHues]。与 [courses] 同理放在这里。
  final SettingsHues settings;

  /// 常用地点可选的 8 档方底颜色，深浅两套均满足白字对比度不低于 3:1。
  final List<Color> placeHues;

  /// 文字底下的标记色：Remi 改过的几处、写信页里选中的那一句。正文色压在上面不低于 9:1。
  final Color highlight;

  /// 时间轴上可预约的那几段。绿的一块表示空着、能点；不用 [brand]，红色读作「已占」。
  /// 取自课程色板的 152° 一档，深色一套提亮，与 [surface] 拉开。
  final Color available;

  /// 压在 [available] 上的时刻，不低于 7:1。
  final Color onAvailable;

  /// 底色比磁贴深一档，磁贴靠这一档色差浮起来，不用阴影也不用描边。
  static const light = RucColors(
    background: Color(0xFFEEECE8),
    surface: Color(0xFFFFFFFF),
    // 比页面底色再深一档：落在白底上柔和区分，直接落在页面底色上（如状态图标底圆）
    // 也不会与底色融为一体。
    surfaceMuted: Color(0xFFE5E2DC),
    border: Color(0xFFE2DED9),
    // 正文色压 36%：压得住白底浮层与白底页面之间的那一档，又不至于黑成一片。
    scrim: Color(0x5C161413),
    textPrimary: Color(0xFF161413),
    // 与 textTertiary 拉开一档亮度，三级文字层次在浅色主题下分明。
    textSecondary: Color(0xFF5C5651),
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
    settings: SettingsHues.light,
    placeHues: [
      Color(0xFFC27C2C),
      Color(0xFF8C1D24),
      Color(0xFFD9622B),
      Color(0xFF2E7A4E),
      Color(0xFF1F8A8A),
      Color(0xFF2F6FDE),
      Color(0xFF6B4FB8),
      Color(0xFF6F6862),
    ],
    highlight: Color(0xFFE9E0C4),
    available: Color(0xFFC4DCCA),
    onAvailable: Color(0xFF1E432B),
  );

  static const dark = RucColors(
    background: Color(0xFF141312),
    surface: Color(0xFF1F1D1C),
    surfaceMuted: Color(0xFF2A2726),
    border: Color(0xFF34302E),
    // 深底上压暗要重得多，浮层的表面色与页面底色本来就只差一点。
    scrim: Color(0x8F000000),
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
    settings: SettingsHues.dark,
    placeHues: [
      Color(0xFFC8843A),
      Color(0xFFBE3B46),
      Color(0xFFE0703A),
      Color(0xFF2F8152),
      Color(0xFF2A9696),
      Color(0xFF4A82E6),
      Color(0xFF7D63C6),
      Color(0xFF7A746E),
    ],
    highlight: Color(0xFF4A4025),
    available: Color(0xFF2F4A38),
    onAvailable: Color(0xFFC3E1CB),
  );

  static RucColors of(Brightness brightness) => brightness == Brightness.dark ? dark : light;

  /// 换掉强调色、页面底色、卡片底色，跟着它们走的几样一起推出来，其余不动。
  RucColors tinted(({Color brand, Color background, Color surface}) colors) {
    final accent = colors.brand != brand;
    final ground = colors.background != background || colors.surface != surface;
    return RucColors(
      background: colors.background,
      surface: colors.surface,
      surfaceMuted: ground ? Color.alphaBlend(textPrimary.withValues(alpha: 0.09), colors.background) : surfaceMuted,
      border: ground ? Color.alphaBlend(textPrimary.withValues(alpha: 0.11), colors.surface) : border,
      scrim: scrim,
      textPrimary: textPrimary,
      textSecondary: textSecondary,
      textTertiary: textTertiary,
      brand: colors.brand,
      brandMuted: accent || ground ? Color.alphaBlend(colors.brand.withValues(alpha: 0.1), colors.surface) : brandMuted,
      brandOnMuted: accent ? colors.brand : brandOnMuted,
      warning: warning,
      positive: positive,
      cardSurface: accent ? _underWhite(colors.brand) : cardSurface,
      onCardSurface: onCardSurface,
      electricity: electricity,
      onElectricity: onElectricity,
      water: water,
      courses: courses,
      settings: settings,
      placeHues: placeHues,
      highlight: highlight,
      available: available,
      onAvailable: onAvailable,
    );
  }

  /// 压深到上面的白字不低于 4.5:1。
  static Color _underWhite(Color color) {
    var c = color;
    while (1.05 / (c.computeLuminance() + 0.05) < 4.5) {
      c = Color.alphaBlend(const Color(0x1A000000), c);
    }
    return c;
  }

  /// 反色：表面用正文色，字用表面色。深色主题下反出来是浅底。
  ///
  /// 两处使用：「今天」页磁贴／此刻卡进入「紧急」时整块切换；以及单页顶部的汇总
  /// 主角卡（成绩绩点、学分进度、第二课堂积分、办事待办），一屏至多一块。
  RucColors get inverse => RucColors(
        background: background,
        surface: textPrimary,
        surfaceMuted: Color.alphaBlend(surface.withValues(alpha: 0.14), textPrimary),
        border: Color.alphaBlend(surface.withValues(alpha: 0.2), textPrimary),
        scrim: scrim,
        textPrimary: surface,
        textSecondary: surface.withValues(alpha: 0.72),
        textTertiary: surface.withValues(alpha: 0.6),
        brand: surface,
        brandMuted: Color.alphaBlend(surface.withValues(alpha: 0.14), textPrimary),
        brandOnMuted: surface,
        warning: warning,
        positive: positive,
        cardSurface: textPrimary,
        onCardSurface: surface,
        electricity: electricity,
        onElectricity: onElectricity,
        water: water,
        courses: courses,
        settings: settings,
        placeHues: placeHues,
        highlight: highlight,
        available: available,
        onAvailable: onAvailable,
      );

  /// 只换页面底色与两层表面，别的不动。
  RucColors _on({required Color background, required Color surface, required Color surfaceMuted}) => RucColors(
        background: background,
        surface: surface,
        surfaceMuted: surfaceMuted,
        border: surfaceMuted,
        scrim: scrim,
        textPrimary: textPrimary,
        textSecondary: textSecondary,
        textTertiary: textTertiary,
        brand: brand,
        brandMuted: brandMuted,
        brandOnMuted: brandOnMuted,
        warning: warning,
        positive: positive,
        cardSurface: cardSurface,
        onCardSurface: onCardSurface,
        electricity: electricity,
        onElectricity: onElectricity,
        water: water,
        courses: courses,
        settings: settings,
        placeHues: placeHues,
        highlight: highlight,
        available: available,
        onAvailable: onAvailable,
      );

  /// Remi Ally 那几页：浅色是米色底，深色是深蓝底，与别的设置页分得开。
  static final allyLight = light._on(
    background: const Color(0xFFF3E8D6),
    surface: const Color(0xFFFFFCF6),
    surfaceMuted: const Color(0xFFEBDDC6),
  );
  static final allyDark = dark._on(
    background: const Color(0xFF1C1F31),
    surface: const Color(0xFF282C42),
    surfaceMuted: const Color(0xFF363B55),
  );

  /// 字标上手写的 Preview，深浅两套底色上各一个。
  static const allyAccentLight = Color(0xFFC2502F);
  static const allyAccentDark = Color(0xFFF0A183);

  @override
  RucColors copyWith() => this;

  /// 不做插值：深浅两套之间没有中间状态，切换主题时整套换掉。
  @override
  RucColors lerp(ThemeExtension<RucColors>? other, double t) =>
      t < 0.5 ? this : (other as RucColors? ?? this);
}

// ---------------------------------------------------------------------------
// 设置分类色
// ---------------------------------------------------------------------------

/// 设置首页每一类的圆角方底颜色，上面压白色实心图标。
///
/// 一级页是用来找的：颜色比图标形状更快被认出来，iOS 设置也是这么做的。颜色只分
/// 类别、不表示状态，所以不与 [RucColors.brand]、[RucColors.warning] 这些语义色
/// 共用；校园卡借人大红，是因为卡面本来就是这个颜色。外观、存储空间、关于这几类
/// 没有可借的颜色，用灰。
///
/// 两条要求两套都满足：白色图标压在方底上不低于 3:1（非文字图形的下限），方底
/// 与所在分组的 [RucColors.surface] 之间也不低于 3:1，否则深色主题下灰色方底会
/// 融进分组。深色一套因此把人大红与几种灰提亮了一档。
@immutable
class SettingsHues {
  const SettingsHues({
    required this.reminders,
    required this.calendar,
    required this.widgets,
    required this.today,
    required this.card,
    required this.appearance,
    required this.language,
    required this.storage,
    required this.about,
    required this.location,
    required this.miniApps,
    required this.mail,
    required this.model,
  });

  final Color miniApps;
  final Color mail;
  final Color model;
  final Color reminders;
  final Color calendar;
  final Color widgets;
  final Color today;
  final Color card;
  final Color appearance;
  final Color language;
  final Color storage;
  final Color about;
  final Color location;

  /// 方底上的图标色，两套相同。
  static const glyph = Color(0xFFFFFFFF);

  static const light = SettingsHues(
    reminders: Color(0xFFC9742A),
    calendar: Color(0xFF3D6FB5),
    widgets: Color(0xFF5E5BC4),
    today: Color(0xFF2E7A4E),
    card: Color(0xFF8C1D24),
    appearance: Color(0xFF4D4A47),
    language: Color(0xFF2F7E9A),
    storage: Color(0xFF77706A),
    about: Color(0xFF77706A),
    location: Color(0xFF2F6FDE),
    miniApps: Color(0xFF1F8A8A),
    mail: Color(0xFFB4532A),
    model: Color(0xFF6B4FB8),
  );

  static const dark = SettingsHues(
    reminders: Color(0xFFC8732B),
    calendar: Color(0xFF4479C4),
    widgets: Color(0xFF6865D0),
    today: Color(0xFF2F8152),
    card: Color(0xFFBE3B46),
    appearance: Color(0xFF6E6A66),
    language: Color(0xFF2F86A3),
    storage: Color(0xFF7A746E),
    about: Color(0xFF7A746E),
    location: Color(0xFF4A82E6),
    miniApps: Color(0xFF2A9494),
    mail: Color(0xFFBF6038),
    model: Color(0xFF7D62C9),
  );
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
/// 1. **每一块与页面底色的明度差一致**——浅色主题下每块都是 1.23，深色主题下都是
///    1.60。差一点都不行：绿色对相对亮度的贡献是蓝色的十倍，凭眼睛挑颜色，同一张表
///    上绿的那门会淡到看不出是一块，蓝的那门却像被框了起来。
/// 2. **两两之间都分得开**——任意两档的色差（CIE76）不低于 3.2，而人眼刚能分辨
///    的阈值约是 2.3。彩度压到了 12.5（先前是 20）：满屏都是课的时候，二十种饱满的
///    粉彩铺成一块调色板，降饱和之后才安静下来；再往下压，相邻两档就分不开了。
///    **不能靠提亮来「变淡」**：比页面底色还亮的块与底色糊在一起，看不出是一块。
/// 3. **字压在自己那块底色上不低于 7:1**——表上的字只有十一像素，WCAG AA 的 4.5 在
///    这个尺寸上不够用。
abstract final class CoursePalette {
  static const light = [
    CourseTint(surface: Color(0xFFEFCED3), text: Color(0xFF5B2E37)), // 8°
    CourseTint(surface: Color(0xFFEFCECC), text: Color(0xFF5B2F2E)), // 26°
    CourseTint(surface: Color(0xFFEECFC6), text: Color(0xFF583125)), // 44°
    CourseTint(surface: Color(0xFFE9D1C1), text: Color(0xFF52351E)), // 62°
    CourseTint(surface: Color(0xFFE4D3BF), text: Color(0xFF4A381A)), // 80°
    CourseTint(surface: Color(0xFFDCD6BE), text: Color(0xFF413C1A)), // 98°
    CourseTint(surface: Color(0xFFD4D8C0), text: Color(0xFF373F1D)), // 116°
    CourseTint(surface: Color(0xFFCCDAC4), text: Color(0xFF2B4123)), // 134°
    CourseTint(surface: Color(0xFFC4DCCA), text: Color(0xFF1E432B)), // 152°
    CourseTint(surface: Color(0xFFBEDDD1), text: Color(0xFF0C4435)), // 170°
    CourseTint(surface: Color(0xFFBADDD8), text: Color(0xFF01433F)), // 188°
    CourseTint(surface: Color(0xFFB8DCE0), text: Color(0xFF004347)), // 206°
    CourseTint(surface: Color(0xFFBADBE6), text: Color(0xFF00424E)), // 224°
    CourseTint(surface: Color(0xFFBEDAEA), text: Color(0xFF034156)), // 242°
    CourseTint(surface: Color(0xFFC5D8ED), text: Color(0xFF123F5C)), // 260°
    CourseTint(surface: Color(0xFFCDD6ED), text: Color(0xFF283C5C)), // 278°
    CourseTint(surface: Color(0xFFD6D3EB), text: Color(0xFF393859)), // 296°
    CourseTint(surface: Color(0xFFDFD1E7), text: Color(0xFF473453)), // 314°
    CourseTint(surface: Color(0xFFE6CFE1), text: Color(0xFF51314B)), // 332°
    CourseTint(surface: Color(0xFFECCEDA), text: Color(0xFF582E42)), // 350°
  ];

  static const dark = [
    CourseTint(surface: Color(0xFF4B3337), text: Color(0xFFFAD0D6)), // 8°
    CourseTint(surface: Color(0xFF4B3332), text: Color(0xFFFAD0CD)), // 26°
    CourseTint(surface: Color(0xFF4A342D), text: Color(0xFFF8D2C5)), // 44°
    CourseTint(surface: Color(0xFF473629), text: Color(0xFFF3D4C0)), // 62°
    CourseTint(surface: Color(0xFF423727), text: Color(0xFFEBD7BC)), // 80°
    CourseTint(surface: Color(0xFF3D3927), text: Color(0xFFE2DABC)), // 98°
    CourseTint(surface: Color(0xFF373B29), text: Color(0xFFD8DDBE)), // 116°
    CourseTint(surface: Color(0xFF313C2C), text: Color(0xFFCDDFC4)), // 134°
    CourseTint(surface: Color(0xFF2B3D30), text: Color(0xFFC3E1CB)), // 152°
    CourseTint(surface: Color(0xFF253E36), text: Color(0xFFBBE3D4)), // 170°
    CourseTint(surface: Color(0xFF213E3B), text: Color(0xFFB5E3DE)), // 188°
    CourseTint(surface: Color(0xFF1E3E41), text: Color(0xFFB3E3E7)), // 206°
    CourseTint(surface: Color(0xFF1F3D45), text: Color(0xFFB5E1EE)), // 224°
    CourseTint(surface: Color(0xFF233C49), text: Color(0xFFBBDFF4)), // 242°
    CourseTint(surface: Color(0xFF2A3B4B), text: Color(0xFFC4DDF7)), // 260°
    CourseTint(surface: Color(0xFF31394B), text: Color(0xFFCFDAF8)), // 278°
    CourseTint(surface: Color(0xFF393749), text: Color(0xFFDAD7F5)), // 296°
    CourseTint(surface: Color(0xFF403546), text: Color(0xFFE5D4F0)), // 314°
    CourseTint(surface: Color(0xFF453442), text: Color(0xFFEFD1E8)), // 332°
    CourseTint(surface: Color(0xFF49333C), text: Color(0xFFF6D0E0)), // 350°
  ];

  static const count = 20;
}

// ---------------------------------------------------------------------------
// 字体
// ---------------------------------------------------------------------------

/// 按角色命名的字体样式，颜色已经取好。这是整个应用的排版系统，界面代码只取这
/// 里的角色，**不在调用处改字重**；改字号也只限数字那几档，见各角色的说明。
///
/// **层级靠字号与颜色拉开，字重只做两件事**：标出这一屏最要紧的那一个（页面标题、
/// 主数字，700），标出能点的东西（按钮、选中项，600）。其余一律 500 以下。先前
/// 凡是想显眼的地方都给了 700 以上，结果每样东西都在喊，反而分不出主次。
///
/// 规则：
/// - 一屏至多两处 700：页面标题，加一个主数字。
/// - 中文最重到 700，不用 800、900——黑体在那两档笔画糊在一起。
/// - 磁贴、分区的名字用 [label]：小一号、次一级的颜色、500。它们说的是「这块是
///   什么」，不是内容本身。
///
/// 不用 Material 的 `titleMedium` / `bodySmall` 这类槽位名：那套命名对不上本
/// 应用的实际用途，每次使用都要在心里换算一遍。
@immutable
class RucTypography extends ThemeExtension<RucTypography> {
  const RucTypography({
    required this.pageTitle,
    required this.heading,
    required this.barTitle,
    required this.label,
    required this.rowTitle,
    required this.body,
    required this.rowMeta,
    required this.button,
    required this.action,
    required this.badge,
    required this.cellTitle,
    required this.cellMeta,
    required this.figureXL,
    required this.figureL,
    required this.figureM,
    required this.figureS,
    required this.unit,
  });

  /// 页面名。每页一个，28／700。
  final TextStyle pageTitle;

  /// 一块里的主角文字，20／600：面板与对话框的标题、下一节课的课名、「选择宿舍」
  /// 这类占位提示。
  final TextStyle heading;

  /// 顶栏收起后的小标题，17／600。页面标题滚上去以后由它接着说「这是哪一页」。
  final TextStyle barTitle;

  /// 磁贴名、分区名、分组名，14／500，次一级的颜色。压在有色磁贴上时改颜色即可。
  final TextStyle label;

  /// 列表一行的主文字，15／500。
  final TextStyle rowTitle;

  /// 正文与说明，15／400，次一级的颜色。
  final TextStyle body;

  /// 时间、地点、部门这类附注，13／400，次一级的颜色。
  final TextStyle rowMeta;

  /// 按钮、筛选项、「全部流水」这类能点的字，15／600。
  final TextStyle button;

  /// 卡片标题行右侧的文字链接，14／600，人大红。
  final TextStyle action;

  /// 小角标，11／500。
  final TextStyle badge;

  /// 课表格子里的课名，12.5／500。一列只有六十几像素，正文那一档放不下两个字以上。
  /// 颜色跟着课程色板走，这里只给默认的主色。
  final TextStyle cellTitle;

  /// 课表格子里的教室、表头的日期与校历备注，11／400，次一级的颜色。
  final TextStyle cellMeta;

  /// 「就是为了看这个数」的数字：Manrope、等宽、700。四档依次给：主数字（余额、
  /// 电量）、磁贴与码上的数字、合计、列表里的金额。只有这四档可以在调用处改字号，
  /// 而且只为放进某个定死的格子。
  final TextStyle figureXL;
  final TextStyle figureL;
  final TextStyle figureM;
  final TextStyle figureS;

  /// 跟在数字后面的单位（kWh），15／600。
  final TextStyle unit;

  /// 行高比英文界面略松：中文字面方正、无升降部，同样的行距会显得更挤。
  static RucTypography of(RucColors c) => RucTypography(
        pageTitle: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            height: 1.2,
            letterSpacing: -0.3,
            color: c.textPrimary),
        heading: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            height: 1.3,
            color: c.textPrimary),
        barTitle: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            height: 1.3,
            color: c.textPrimary),
        label: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            height: 1.3,
            color: c.textSecondary),
        rowTitle: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            height: 1.45,
            color: c.textPrimary),
        body: TextStyle(fontSize: 15, height: 1.55, color: c.textSecondary),
        rowMeta: TextStyle(fontSize: 13, height: 1.3, color: c.textSecondary),
        button: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            height: 1.2,
            color: c.textPrimary),
        action: TextStyle(
            fontSize: 14, fontWeight: FontWeight.w600, color: c.brand),
        badge: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            height: 1.2,
            letterSpacing: 0.2),
        cellTitle: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w500,
            height: 1.25,
            color: c.textPrimary),
        cellMeta: TextStyle(fontSize: 11, height: 1.2, color: c.textSecondary),
        figureXL: _figure(56, -2, c.textPrimary),
        figureL: _figure(34, -1, c.textPrimary),
        figureM: _figure(20, 0, c.textPrimary),
        figureS: _figure(15, 0, c.textPrimary),
        unit: TextStyle(
            fontSize: 15, fontWeight: FontWeight.w600, color: c.textPrimary),
      );

  /// 数字字体是可变字重的 Manrope。**`fontWeight` 与 `fontVariations` 都要写**：
  /// 前者决定字体匹配，后者才真正把可变轴拨到 700；只写前者，有的平台会用 400 的
  /// 字形去合成粗体，笔画糊成一团。
  static TextStyle _figure(double size, double tracking, Color color) =>
      TextStyle(
        fontFamily: 'Manrope',
        fontSize: size,
        fontWeight: FontWeight.w700,
        fontVariations: const [FontVariation.weight(700)],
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
