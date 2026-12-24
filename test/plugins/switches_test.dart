/// 插件的开关共用一处；插件自己说能进哪几种对话，前台后台装的是同一份。
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_run.dart';
import 'package:rucgo/miniapp/user_apps.dart';
import 'package:rucgo/plugins/optional.dart';
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/switches.dart';
import 'package:rucgo/state/plugins.dart';

const _names = ListMethod<void, String>('test.names@1', id: _self, policy: ServicePolicy(provide: Trust.user));

String _self(String s) => s;

class _Named extends Plugin {
  _Named(this.id, {this.trust = Trust.builtin, this.only});

  @override
  final String id;
  @override
  final Trust trust;
  final Set<String>? only;

  @override
  Set<String>? get conversations => only ?? super.conversations;

  @override
  Grants get grants => const Grants(provide: {'test.names@1'});

  @override
  void setup(PluginScope scope) => scope.contribute(_names, (_) => [id]);
}

void main() {
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('switches');
    PluginSwitches.useRoot(tmp);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('开关存得下、读得回；没动过的照默认；删了插件不留', () async {
    expect(PluginSwitches.isOn('app:a'), isTrue);
    expect(PluginSwitches.isOn('beta', byDefault: false), isFalse);
    // 连着改几次，最后存下的是最后一次的样子。
    await Future.wait([PluginSwitches.set('app:a', false), PluginSwitches.set('beta', true), PluginSwitches.set('app:b', false)]);
    await PluginSwitches.forget('app:b');

    PluginSwitches.useRoot(tmp);
    await PluginSwitches.load();
    expect(PluginSwitches.isOn('app:a'), isFalse);
    expect(PluginSwitches.isOn('beta', byDefault: false), isTrue);
    expect(PluginSwitches.isOn('app:b'), isTrue);
  });

  test('出错停用的记得原因；用户重新启用、忘掉以后不再算', () async {
    await PluginSwitches.fail('app:a');
    await PluginSwitches.fail('app:b');
    await PluginSwitches.set('app:b', true);
    PluginSwitches.useRoot(tmp);
    await PluginSwitches.load();
    expect(PluginSwitches.isOn('app:a'), isFalse);
    expect(PluginSwitches.failed('app:a'), isTrue);
    expect(PluginSwitches.isOn('app:b'), isTrue);
    expect(PluginSwitches.failed('app:b'), isFalse);
    await PluginSwitches.forget('app:a');
    expect(PluginSwitches.isOn('app:a'), isTrue);
    expect(PluginSwitches.failed('app:a'), isFalse);
  });

  test('应用连续出错：停用并告诉用户，装上新的一版重新启用；用户自己停用的不动', () async {
    UserApps.useRoot(tmp);
    Future<void> install(int version) => UserApps.install(
      id: 'a',
      project: 'p',
      version: version,
      appJson: {'name': '核对', 'icon': 'star', 'description': '', 'scopes': <String>[]},
      bundle: '',
    );
    await install(1);
    final kernel = Kernel();
    final told = <String>[];
    stopFailedApps(kernel, (app) => told.add(app.name));
    kernel.onAutoDisabled!('app:a', StateError('坏了'));
    kernel.onAutoDisabled!('别的插件', StateError('坏了'));
    await pumpEventQueue();
    expect(told, ['核对']);
    expect(PluginSwitches.failed('app:a'), isTrue);
    await install(2);
    expect(PluginSwitches.isOn('app:a'), isTrue);
    await PluginSwitches.set('app:a', false);
    await install(3);
    expect(PluginSwitches.isOn('app:a'), isFalse);
  });

  test('文件坏了当作没动过', () async {
    File('${tmp.path}/plugins.json').writeAsStringSync('{坏');
    await PluginSwitches.load();
    expect(PluginSwitches.isOn('app:a'), isTrue);
  });

  test('可选的自带插件跟着开关装上、撤掉', () async {
    final container = ProviderContainer(
      overrides: [
        optionalPluginsProvider.overrideWithValue([
          OptionalPlugin(id: 'beta', create: (_) => _Named('beta')),
          OptionalPlugin(id: 'usual', byDefault: true, create: (_) => _Named('usual')),
        ]),
      ],
    );
    addTearDown(container.dispose);
    final kernel = container.read(pluginKernelProvider);
    expect(kernel.get(_names, null), ['usual']);
    await PluginSwitches.set('beta', true);
    await PluginSwitches.set('usual', false);
    expect(kernel.get(_names, null), ['beta']);
  });

  test('只在插件说能进的对话里看得见；用户装的只进主对话', () async {
    final app = builtinAgentKernel();
    await app.install(_Named('all'));
    await app.install(_Named('tasks', only: {ProfilesPlugin.task}));
    await app.install(_Named('mine', trust: Trust.user));
    List<String> seen(String profile) => AgentConversation.open(app, profile).kernel.get(_names, null);
    expect(app.get(_names, null), ['all', 'tasks', 'mine']);
    expect(seen(ProfilesPlugin.chat), ['all', 'mine']);
    expect(seen(ProfilesPlugin.task), ['all', 'tasks']);
    expect(seen(ProfilesPlugin.build), ['all']);
  });
}
