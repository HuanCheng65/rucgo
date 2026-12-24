/// App 现在用的两套主题。没有应用改颜色时就是 design/theme.dart 那两套。
///
/// 应用的函数启动后过一会儿才跑得完，改过的颜色存一份在设置里：下次打开第一帧就是对的，不会先闪一下原来的。
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/theme.dart';
import '../design/tokens.dart';
import '../plugins/theme_services.dart';
import 'dependencies.dart';
import 'plugins.dart';

const appColorsKey = 'app.colors';

typedef AppThemes = ({ThemeData light, ThemeData dark});

final appThemesProvider = NotifierProvider<AppThemesNotifier, AppThemes>(AppThemesNotifier.new, name: 'appThemes');

class AppThemesNotifier extends Notifier<AppThemes> {
  /// 每次都新造的话，主题扩展是新对象、[ThemeData] 判为不等，MaterialApp 就会在两份内容相同的主题之间放一遍
  /// 过渡动画，期间每一帧整棵树都要重建。
  static final _original = (light: rucTheme(Brightness.light), dark: rucTheme(Brightness.dark));

  var _shown = '';
  var _turn = 0;

  @override
  AppThemes build() {
    ref.watch(serviceRevisionProvider(appColors));
    final turn = ++_turn;
    final stored = ref.watch(preferencesProvider).getString(appColorsKey);
    Future.microtask(() => _compute(turn));
    return _themes(stored ?? '');
  }

  AppThemes _themes(String text) {
    if (text.isNotEmpty && text == _shown) return stateOrNull ?? _made(text);
    _shown = text;
    return _made(text);
  }

  AppThemes _made(String text) {
    if (text.isEmpty) return _original;
    final json = jsonDecode(text) as Map<String, dynamic>;
    ThemeData of(Brightness b, ThemeData original) {
      final m = json[b.name] as Map<String, dynamic>;
      final base = baseColors(b);
      final colors = (
        brand: colorOf(m['brand'], 'brand'),
        background: colorOf(m['background'], 'background'),
        surface: colorOf(m['surface'], 'surface'),
      );
      return colors == base ? original : rucTheme(b, colors: RucColors.of(b).tinted(colors));
    }

    return (light: of(Brightness.light, _original.light), dark: of(Brightness.dark, _original.dark));
  }

  Future<void> _compute(int turn) async {
    if (!ref.mounted) return;
    final kernel = ref.read(pluginKernelProvider);
    await pluginsSettled(kernel);
    final colors = {
      for (final b in Brightness.values) b: await kernel.call(appColors, b),
    };
    if (!ref.mounted || turn != _turn) return;
    final text = colors.entries.every((e) => e.value == baseColors(e.key))
        ? ''
        : jsonEncode({for (final e in colors.entries) e.key.name: appColorsJs.encodeResult(e.value)});
    if (text == _shown) return;
    state = _themes(text);
    final preferences = ref.read(preferencesProvider);
    await (text.isEmpty ? preferences.remove(appColorsKey) : preferences.setString(appColorsKey, text));
  }
}
