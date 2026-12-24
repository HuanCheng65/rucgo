/// Remi Ally 那几页自己的颜色。
library;

import 'package:flutter/material.dart';

import '../../../../design/tokens.dart';

/// 浅色是米色底，深色是深蓝底，与别的设置页分得开。
final allyLight = RucColors.light.withSurfaces(
  background: const Color(0xFFF3E8D6),
  surface: const Color(0xFFFFFCF6),
  surfaceMuted: const Color(0xFFEBDDC6),
);
final allyDark = RucColors.dark.withSurfaces(
  background: const Color(0xFF1C1F31),
  surface: const Color(0xFF282C42),
  surfaceMuted: const Color(0xFF363B55),
);

/// 字标上手写的 Preview，深浅两套底色上各一个。
const allyAccentLight = Color(0xFFC2502F);
const allyAccentDark = Color(0xFFF0A183);
