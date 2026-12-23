/// 开发者模式 › 插件：内核里装着的全部插件，自带的与迷你应用的一起列，现在什么状态、登记了什么。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../plugins/kernel.dart';
import '../../state/plugins.dart';
import 'settings_widgets.dart';

class PluginsPage extends ConsumerWidget {
  const PluginsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(pluginGenerationProvider);
    final groups = <String, List<PluginStatus>>{};
    for (final p in ref.watch(pluginKernelProvider).inspect()) {
      (groups[_group(p.plugin)] ??= []).add(p);
    }
    return Scaffold(
      body: RucPage(
        title: '插件',
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          for (final (i, MapEntry(key: label, value: plugins)) in groups.entries.indexed)
            SettingsGroup(
              first: i == 0,
              label: '$label　${plugins.length}',
              children: [
                for (final p in plugins)
                  SettingsTile(
                    title: p.plugin.id,
                    value: p.state == PluginState.running ? null : _stateText(p),
                    valueColor: p.state == PluginState.failed ? context.colors.warning : null,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(builder: (_) => _PluginPage(p.plugin.id)),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  /// 同一批的编号前面一样：services.x、remi.tools.x、app:x。
  static String _group(Plugin plugin) {
    final id = plugin.id;
    if (id.contains(':')) return id.split(':').first;
    final parts = id.split('.');
    return parts.length > 2 ? parts.take(2).join('.') : parts.first;
  }
}

String _stateText(PluginStatus p) => switch (p.state) {
  PluginState.running => '运行中',
  PluginState.starting => '启动中',
  PluginState.waiting => '等待依赖',
  PluginState.failed => '启动失败',
  PluginState.replaced => '已被代替',
};

class _PluginPage extends ConsumerWidget {
  const _PluginPage(this.id);

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(pluginGenerationProvider);
    final p = ref.watch(pluginKernelProvider).inspect().where((p) => p.plugin.id == id).firstOrNull;
    return Scaffold(
      body: RucPage(
        title: id,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          if (p == null)
            const RucMessage(text: '已停用')
          else ...[
            SettingsGroup(
              first: true,
              children: [
                _Fact('状态', _stateText(p)),
                if (p.replacedBy case final by?) _Fact('代替它的', by),
                if (p.plugin.replaces.isNotEmpty) _Fact('它代替的', p.plugin.replaces.join('\n')),
                _Fact('可以代替它的', p.plugin.replaceableBy == Trust.user ? '全部插件' : '自带插件'),
              ],
            ),
            for (final MapEntry(key: by, value: names) in p.registered.entries)
              if (names.isNotEmpty)
                SettingsGroup(
                  label: switch (by) {
                    Registration.provide => '提供',
                    Registration.intercept => '拦截',
                    Registration.wrap => '改动界面',
                    Registration.on => '监听',
                  },
                  children: [for (final n in names) SettingsTile(title: n)],
                ),
          ],
        ],
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.title, this.text);

  final String title;
  final String text;

  @override
  Widget build(BuildContext context) => SettingsTile(title: title, subtitle: text);
}
