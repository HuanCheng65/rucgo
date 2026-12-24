/// 插件给设置加的整页：一行入口、点开的页、设置搜索里能搜到的各行。
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import '../../l10n/l10n.dart';
import '../../miniapp/manage/app_page.dart';
import '../../miniapp/manage/manage_parts.dart' show pushManage;
import '../../plugins/kernel.dart';
import '../../state/plugins.dart';
import 'settings_widgets.dart';

typedef Watch = T Function<T>(ProviderListenable<T> provider);

class PluginSettingsPage {
  const PluginSettingsPage({
    required this.id,
    required this.title,
    required this.value,
    required this.page,
    required this.rows,
  });

  final String id;
  final String Function(L10n l10n) title;

  /// 入口右边写的现在的取值；还没读出来为空。
  final String? Function(L10n l10n, Watch watch) value;
  final Widget Function() page;

  /// 这一页此刻显示的各行，设置搜索用。
  final List<String> Function(L10n l10n, Watch watch) rows;
}

/// Remi 设置「授权」一组里的页，由管授权的插件给。
const remiAuthorizationPages = ListMethod<void, PluginSettingsPage>(
  'remi.settings.authorize@1',
  id: _id,
  policy: ServicePolicy(userIntercept: InterceptMode.none),
);

final remiAuthorizationPagesProvider = Provider<List<PluginSettingsPage>>((ref) {
  final kernel = ref.watch(pluginKernelProvider);
  ref.watch(pluginGenerationProvider.select((_) => kernel.revision(remiAuthorizationPages)));
  return kernel.get(remiAuthorizationPages, null);
});

String _id(PluginSettingsPage p) => p.id;

/// 自带的 [pluginId] 被应用整个代替了时，它的设置换成这一行：写由谁提供，点了去那个应用的管理页。没被代替为空。
Widget? providedByApp(BuildContext context, WidgetRef ref, String pluginId, String title) =>
    switch (ref.watch(replacementsProvider)[pluginId]) {
      final app? => SettingsTile(
        title: title,
        value: L10n.of(context).settingsProvidedBy(app.name),
        onTap: () => pushManage(context, MiniAppManagePage(id: app.id)),
      ),
      null => null,
    };
