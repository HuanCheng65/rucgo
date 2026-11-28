import 'package:flutter/material.dart';

import 'tokens.dart';

/// 把令牌接到 [ThemeData]。
///
/// Material 仍然在用——路由、涟漪、文本输入的编辑内核、无障碍语义都由它提供，
/// 自己重写这些没有收益。这里只做两件事：把 Material 自带的观感调到接近无存在
/// 感，以及把本应用的令牌挂进主题扩展供组件取用。
ThemeData rucTheme(Brightness brightness) {
  final c = brightness == Brightness.dark ? RucColors.dark : RucColors.light;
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
    appBarTheme: AppBarTheme(
      backgroundColor: c.background,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: t.heading,
      iconTheme: IconThemeData(color: c.textPrimary),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 62,
      // 去掉选中项背后的胶囊：选中靠实心图标与加粗的文字表示，再加一层色块会让
      // 底栏变成整个界面里最重的元素。也不用人大红——那个颜色留给钱。
      indicatorColor: Colors.transparent,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          size: 23,
          color: states.contains(WidgetState.selected)
              ? c.textPrimary
              : c.textTertiary,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) {
          final selected = states.contains(WidgetState.selected);
          return t.badge.copyWith(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected ? c.textPrimary : c.textTertiary,
          );
        },
      ),
    ),
    // 文本输入沿用 Material 的编辑内核（输入法组合、选区手柄、无障碍），
    // InputDecoration 那层装饰后续由自己的容器替换。这里只统一光标与选区的
    // 着色——它们由内核绘制，不属于装饰层，换掉装饰也仍然生效。
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: c.brand,
      selectionColor: c.brand.withValues(alpha: 0.25),
      selectionHandleColor: c.brand,
    ),
    dividerTheme: DividerThemeData(color: c.border, thickness: 0.5, space: 0.5),
    // 底部弹出面板一律在这里给形状，调用处不再各写一份。
    bottomSheetTheme: BottomSheetThemeData(
      shape: RoundedSuperellipseBorder(
        borderRadius:
            const BorderRadius.vertical(top: Radius.circular(Radii.card)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: rucShape(Radii.control),
      backgroundColor: c.textPrimary,
      contentTextStyle: t.rowTitle.copyWith(color: c.background),
    ),
  );
}
