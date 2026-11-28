import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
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
    // 按下只给一层淡淡的压暗，不放涟漪：涟漪从手指处一圈圈扩开，是在演一个
    // 动画，而按下要的只是「点到了」。整个应用一种按下的样子，颜色深浅两套主题
    // 都成立（压在人大红、课程色的磁贴上也是加深一点）。
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: c.textPrimary.withValues(alpha: 0.07),
    // 页面一律从右边推进来、退回右边，底下那页往左让出三分之一：东西从哪来、
    // 回到哪去，一眼就交代了。弹出的全屏页（付款码、扫码）从底下升起。
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: CupertinoPageTransitionsBuilder(),
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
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
