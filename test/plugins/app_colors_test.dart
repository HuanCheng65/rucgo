// 全 App 的颜色过插件：改了强调色与底色，跟着走的几样一起变，下次打开第一帧就是；停用回到原来的；字读不清的不收。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/theme_services.dart';
import 'package:rucgo/state/app_theme.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/plugins.dart';

import '../support/reminders.dart';

const _green = Color(0xFF1F6B3A);

class _Green extends Plugin {
  @override
  String get id => 'test.green';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) => scope.after(
    appColors,
    (c, b) => b == Brightness.dark ? c : (brand: _green, background: c.background, surface: c.surface),
  );
}

RucColors _of(ThemeData theme) => theme.extension<RucColors>()!;

void main() {
  test('改强调色：余额卡、角标跟着变，另一套不动；重开第一帧就是；停用回到原来的', () async {
    final prefs = MemoryPrefs();
    ProviderContainer open() {
      final c = ProviderContainer(overrides: [preferencesProvider.overrideWithValue(prefs)]);
      addTearDown(c.dispose);
      c.listen(appThemesProvider, (_, _) {});
      return c;
    }

    final c = open();
    final original = c.read(appThemesProvider);
    await pumpEventQueue();
    expect(c.read(appThemesProvider), same(original), reason: '没有应用改时一直是同一个，不白白重建');
    expect(prefs.values, isEmpty);

    await c.read(pluginKernelProvider).install(_Green());
    await pumpEventQueue();
    final changed = c.read(appThemesProvider);
    expect((_of(changed.light).brand, _of(changed.light).cardSurface), (_green, _green));
    expect(_of(changed.light).textPrimary, RucColors.light.textPrimary);
    expect(changed.dark, same(original.dark));

    final again = open();
    expect(_of(again.read(appThemesProvider).light).brand, _green);
    // 这次没装它：算完就回去。
    await pumpEventQueue();
    expect(again.read(appThemesProvider), same(original));
    expect(prefs.values, isEmpty);
  });

  test('字读不清的不收，说明是哪一对', () {
    final light = baseColors(Brightness.light);
    Object? refused(Map<String, Object?> change) {
      try {
        appColorsJs.decodeResult({...appColorsJs.encodeResult(light)! as Map<String, Object?>, ...change}, light);
        return null;
      } on FormatException catch (e) {
        return e.message;
      }
    }

    expect(refused({'brand': '#2F6FDE'}), isNull);
    expect(refused({'brand': '#FFD54F'}), contains('brand 与 surface'));
    expect(refused({'background': '#333333'}), contains('正文与 background'));
    expect(refused({'brand': 'red'}), contains('#RRGGBB'));
  });

  test('原来的两套自己就合要求', () {
    for (final b in Brightness.values) {
      final c = baseColors(b);
      final near = (brand: c.brand, background: c.background, surface: c.surface.withValues(blue: c.surface.b * 0.99));
      expect(() => appColorsJs.decodeResult(appColorsJs.encodeResult(near), c), returnsNormally);
    }
  });
}
