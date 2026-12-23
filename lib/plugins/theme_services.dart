/// 全 App 的颜色：深浅两套各过一遍 [appColors]，应用能改强调色、页面底色、卡片底色，别的颜色照这三样推出来。
///
/// 字的颜色不开放。换上的颜色上面字读不清的不收：对比度在这里查，应用制作时试跑就会报。
library;

import 'dart:math' show max, min;

import 'package:flutter/material.dart';

import '../design/tokens.dart';
import 'agent_services.dart' show ServiceType;
import 'js_plugin.dart';
import 'kernel.dart';

typedef AppColors = ({Color brand, Color background, Color surface});

AppColors baseColors(Brightness brightness) {
  final c = brightness == Brightness.dark ? RucColors.dark : RucColors.light;
  return (brand: c.brand, background: c.background, surface: c.surface);
}

const appColors = Method<Brightness, AppColors>(
  'app.colors@1',
  policy: ServicePolicy(timeout: Duration(seconds: 3)),
);

class AppColorsPlugin extends Plugin {
  @override
  String get id => 'app.colors';

  @override
  Trust get trust => Trust.builtin;

  @override
  void setup(PluginScope scope) => scope.provide(appColors, baseColors);
}

String colorHex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

Color colorOf(Object? value, String name) {
  if (value is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
    throw FormatException('$name 要写成 #RRGGBB，收到的是 $value');
  }
  return Color(0xFF000000 | int.parse(value.substring(1), radix: 16));
}

double contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance(), b.computeLuminance());
  return (max(x, y) + 0.05) / (min(x, y) + 0.05);
}

/// 字压在这套颜色上读得清。
void _checkLegible(AppColors colors, Brightness brightness) {
  final c = brightness == Brightness.dark ? RucColors.dark : RucColors.light;
  void need(Color text, Color under, double least, String what) {
    final got = contrast(text, under);
    if (got >= least) return;
    throw FormatException('$what 的对比度是 ${got.toStringAsFixed(1)}，要不低于 $least；${brightness == Brightness.dark ? '深色' : '浅色'}主题下换一个');
  }

  need(c.textPrimary, colors.background, 7, '正文与 background');
  need(c.textPrimary, colors.surface, 7, '正文与 surface');
  need(c.textSecondary, colors.background, 4.5, '次要文字与 background');
  need(c.textSecondary, colors.surface, 4.5, '次要文字与 surface');
  need(colors.brand, colors.surface, 4.5, 'brand 与 surface');
}

final appColorsJs = JsCodec<Brightness, AppColors>(
  method: appColors,
  kept: true,
  encodeArgs: (b) => {'dark': b == Brightness.dark},
  decodeArgs: (_, original) => original,
  encodeResult: _encode,
  decodeResult: (json, inner) {
    final m = json! as Map;
    final colors = (
      brand: colorOf(m['brand'], 'brand'),
      background: colorOf(m['background'], 'background'),
      surface: colorOf(m['surface'], 'surface'),
    );
    if (colors == inner) return inner;
    // 深浅从正文是深是浅看：页面底色比正文亮的是浅色主题。
    final dark = inner.background.computeLuminance() < 0.2;
    _checkLegible(colors, dark ? Brightness.dark : Brightness.light);
    return colors;
  },
);

Map<String, Object?> _encode(AppColors c) => {
  'brand': colorHex(c.brand),
  'background': colorHex(c.background),
  'surface': colorHex(c.surface),
};

final themeServiceCodecs = <String, JsHookCodec>{appColors.name: appColorsJs};

const appColorsShape = {
  'brand': {'string': '强调色，#RRGGBB。余额卡、角标等照它推'},
  'background': {'string': '页面底色，#RRGGBB'},
  'surface': {'string': '卡片底色，#RRGGBB'},
};

final themeServiceTypes = [
  ServiceType(
    appColors.name,
    describe: '全 App 的颜色，深浅两套各来一次。字的颜色不能改，换上的底色上字要读得清：正文不低于 7:1，次要文字与强调色不低于 4.5:1。'
        '照 dark 分开写，不要两套用同一组颜色。',
    args: const {
      'dark': {'boolean': '是深色主题'},
    },
    result: const {'ref': 'AppColors'},
  ),
];
