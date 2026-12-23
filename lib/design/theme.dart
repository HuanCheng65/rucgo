import 'package:flutter/material.dart';

import 'page_transitions.dart';
import 'tokens.dart';

/// 把令牌接到 [ThemeData]。
///
/// Material 仍然在用——路由、涟漪、文本输入的编辑内核、无障碍语义都由它提供，
/// 自己重写这些没有收益。这里只做两件事：把 Material 自带的观感调到接近无存在
/// 感，以及把本应用的令牌挂进主题扩展供组件取用。[colors] 只给自成一套底色的几页（Remi Ally）。
ThemeData rucTheme(Brightness brightness, {RucColors? colors}) {
  final c = colors ?? (brightness == Brightness.dark ? RucColors.dark : RucColors.light);
  final t = RucTypography.of(c);

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    scaffoldBackgroundColor: c.background,
    colorScheme: ColorScheme.fromSeed(
      seedColor: c.brand,
      brightness: brightness,
    ).copyWith(surface: c.surface),
    extensions: [c, t],
    // 按下只给一层淡淡的压暗，不放涟漪：涟漪从手指处一圈圈扩开，是在演一个
    // 动画，而按下要的只是「点到了」。整个应用一种按下的样子，颜色深浅两套主题
    // 都成立（压在人大红、课程色的磁贴上也是加深一点）。
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: c.textPrimary.withValues(
      alpha: brightness == Brightness.dark ? 0.12 : 0.08,
    ),
    // 页面一律从右边推进来、退回右边，底下那页往左让出三分之一：东西从哪来、
    // 回到哪去，一眼就交代了。弹出的全屏页（付款码、扫码）从底下升起。返回手势
    // 跟手，见 [RucPageTransitionsBuilder]。
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: RucPageTransitionsBuilder(),
        TargetPlatform.iOS: RucPageTransitionsBuilder(),
      },
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.background,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: t.heading,
      iconTheme: IconThemeData(color: c.textPrimary),
    ),
    // 文本输入沿用 Material 的编辑内核（输入法组合、选区手柄、无障碍），
    // 装饰层由 [RucTextField] / [RucSearchField] 绘制。这里只统一光标与选区的
    // 着色——它们由内核绘制，不属于装饰层，换掉装饰也仍然生效。
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.brand,
      selectionColor: c.brand.withValues(alpha: 0.25),
      selectionHandleColor: c.brand,
    ),
    dividerTheme: DividerThemeData(color: c.border, thickness: 0.5, space: 0.5),
    // 日期、时间选择器用 Flutter 自带的，这里把它们对到对话框的规矩上：实色表面、
    // Radii.sheet 圆角、无阴影无着色；选中用黑底白字（与选中的格子、开关同一种），
    // 不让种子色的红色漏进来；按钮与对话框的两种键同色同形。遮罩与按钮文字不归主题
    // 管，由 showRucDatePicker / showRucTimePicker 传。
    datePickerTheme: _datePickerTheme(c, t),
    timePickerTheme: _timePickerTheme(c, t),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: rucShape(Radii.control),
      backgroundColor: c.textPrimary,
      // 与黑底主按钮、对话框的确认键同一对颜色：全应用的反色块只用这一种。
      contentTextStyle: t.rowTitle.copyWith(color: c.surface),
    ),
  );
}

/// 选择器上的两种键：确认是黑底白字，另一键浅灰底，与对话框的确认框一样。
///
/// 高度用 Material 的 40，不用对话框的 [actionHeight]：日历对话框的高度是定死的，
/// 按钮一加高，下缘就被裁掉。
ButtonStyle _pickerButton(RucColors c, RucTypography t, {required bool primary}) => TextButton.styleFrom(
      backgroundColor: primary ? c.textPrimary : c.surfaceMuted,
      foregroundColor: primary ? c.surface : c.textPrimary,
      textStyle: t.button,
      minimumSize: const Size(72, 40),
      padding: const EdgeInsets.symmetric(horizontal: Gap.l),
      shape: rucShape(Radii.inner),
    );

/// 按选中与否取前景、背景：选中黑底白字，不能选的淡下去。时间选择器的几项只收
/// [Color]，取的是它的 [WidgetStateColor]，所以这里给的就是这一种。
WidgetStateColor _selectedFg(RucColors c) => WidgetStateColor.resolveWith((states) {
      if (states.contains(WidgetState.selected)) return c.surface;
      if (states.contains(WidgetState.disabled)) return c.textTertiary;
      return c.textPrimary;
    });

WidgetStateColor _selectedBg(RucColors c, {Color idle = Colors.transparent}) =>
    WidgetStateColor.resolveWith((states) => states.contains(WidgetState.selected) ? c.textPrimary : idle);

WidgetStateProperty<Color?> _pressed(RucColors c) => WidgetStateProperty.resolveWith((states) =>
    states.contains(WidgetState.pressed) || states.contains(WidgetState.hovered) || states.contains(WidgetState.focused)
        ? c.textPrimary.withValues(alpha: 0.07)
        : null);

/// 改成手输时的输入框：与面板里的输入框一样浅灰底、无描边；正在输入的那一格描一圈
/// 黑边，与选中的日子同一种颜色，不用种子色。
InputDecorationThemeData _pickerInput(RucColors c, RucTypography t) {
  OutlineInputBorder edge([BorderSide side = BorderSide.none]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.control), borderSide: side);
  return InputDecorationThemeData(
    filled: true,
    fillColor: c.surfaceMuted,
    labelStyle: t.rowMeta,
    floatingLabelStyle: t.rowMeta,
    hintStyle: t.body.copyWith(color: c.textTertiary),
    errorStyle: t.rowMeta.copyWith(color: c.warning),
    border: edge(),
    enabledBorder: edge(),
    focusedBorder: edge(BorderSide(color: c.textPrimary, width: 1.5)),
    errorBorder: edge(BorderSide(color: c.warning)),
    focusedErrorBorder: edge(BorderSide(color: c.warning, width: 1.5)),
  );
}

DatePickerThemeData _datePickerTheme(RucColors c, RucTypography t) => DatePickerThemeData(
      backgroundColor: c.surface,
      elevation: 0,
      shadowColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shape: rucShape(Radii.sheet),
      headerBackgroundColor: c.surface,
      headerForegroundColor: c.textPrimary,
      headerHeadlineStyle: t.heading,
      headerHelpStyle: t.label,
      subHeaderForegroundColor: c.textSecondary,
      toggleButtonTextStyle: t.rowTitle,
      weekdayStyle: t.rowMeta,
      dayStyle: t.body,
      dayForegroundColor: _selectedFg(c),
      dayBackgroundColor: _selectedBg(c),
      dayOverlayColor: _pressed(c),
      todayForegroundColor: _selectedFg(c),
      todayBackgroundColor: _selectedBg(c),
      todayBorder: BorderSide(color: c.textPrimary),
      yearStyle: t.body,
      yearForegroundColor: _selectedFg(c),
      yearBackgroundColor: _selectedBg(c),
      yearOverlayColor: _pressed(c),
      dividerColor: c.border,
      inputDecorationTheme: _pickerInput(c, t),
      cancelButtonStyle: _pickerButton(c, t, primary: false),
      confirmButtonStyle: _pickerButton(c, t, primary: true),
    );

TimePickerThemeData _timePickerTheme(RucColors c, RucTypography t) => TimePickerThemeData(
      backgroundColor: c.surface,
      elevation: 0,
      shape: rucShape(Radii.sheet),
      helpTextStyle: t.label,
      entryModeIconColor: c.textSecondary,
      hourMinuteShape: rucShape(Radii.control),
      hourMinuteColor: _selectedBg(c, idle: c.surfaceMuted),
      hourMinuteTextColor: _selectedFg(c),
      hourMinuteTextStyle: t.figureXL,
      timeSelectorSeparatorColor: WidgetStatePropertyAll(c.textPrimary),
      timeSelectorSeparatorTextStyle: WidgetStatePropertyAll(t.figureXL),
      dayPeriodShape: rucShape(Radii.control),
      dayPeriodBorderSide: BorderSide(color: c.border),
      dayPeriodColor: _selectedBg(c),
      dayPeriodTextColor: _selectedFg(c),
      dayPeriodTextStyle: t.button,
      dialBackgroundColor: c.surfaceMuted,
      dialHandColor: c.textPrimary,
      dialTextColor: _selectedFg(c),
      dialTextStyle: t.body,
      inputDecorationTheme: _pickerInput(c, t),
      cancelButtonStyle: _pickerButton(c, t, primary: false),
      confirmButtonStyle: _pickerButton(c, t, primary: true),
    );
