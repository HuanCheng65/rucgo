// 只给可信插件登记的几份名单：退出清理、设置、后台刷新、通知去处。自带的一样不少，插件加的一起生效，停用就没了。
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/background/refresh.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/open_routes.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/local_wipe.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/ui/settings/settings_entries.dart';

import '../support/reminders.dart' show MemoryPrefs;

class _Mine extends Plugin {
  _Mine(this.wiped, {this.trust = Trust.builtin});

  final List<WipeAt> wiped;

  @override
  final Trust trust;

  @override
  Grants get grants => Grants(provide: {localWipes.name, refreshSteps.name, openRoutes.name});

  @override
  String get id => 'test.mine';

  @override
  void setup(PluginScope scope) {
    scope.contribute(localWipes, (_) => [
      LocalWipe('test.mine', const {WipeAt.signOut, WipeAt.switchIdentity}, (_) async => wiped.add(WipeAt.signOut)),
    ]);
    scope.contribute(refreshSteps, (_) => [RefreshStep('test.mine', batch: 9, run: (_) async {})], order: 99);
    scope.contribute(openRoutes, (_) => [RouteEntry('test.mine', (_, _) async {})]);
  }
}

void main() {
  test('插件加的与自带的一起生效，停用就没了；迷你应用登记不了', () async {
    final c = ProviderContainer(overrides: [preferencesProvider.overrideWithValue(MemoryPrefs())]);
    addTearDown(c.dispose);
    final kernel = c.read(pluginKernelProvider);
    await pluginsSettled(kernel);
    expect([for (final w in kernel.get(localWipes, null)) w.id], [for (final w in builtinWipes) w.id]);
    expect([for (final s in kernel.get(refreshSteps, null)) s.id], [for (final s in builtinRefreshSteps) s.id]);
    expect({for (final s in kernel.get(settingsCategories, null)) s.id}, {for (final s in builtinSettings) s.id});

    final wiped = <WipeAt>[];
    await kernel.install(_Mine(wiped));
    expect(kernel.get(refreshSteps, null).last.id, 'test.mine');
    expect(kernel.get(openRoutes, null).single.id, 'test.mine');
    // 只清自己这一项：别的要真的存储。
    final only = Kernel();
    await only.install(_Mine(wiped));
    await wipeLocal(c, only, WipeAt.cache);
    expect(wiped, isEmpty);
    await wipeLocal(c, only, WipeAt.signOut);
    expect(wiped, hasLength(1));

    await kernel.uninstall('test.mine');
    expect(kernel.get(openRoutes, null), isEmpty);
    expect(kernel.get(refreshSteps, null).length, builtinRefreshSteps.length);

    await expectLater(kernel.install(_Mine(wiped, trust: Trust.user)), throwsA(isA<PolicyError>()));
    expect(kernel.get(openRoutes, null), isEmpty);
  });
}
