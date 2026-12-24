/// 设置 › 迷你应用 › 应用的改动：按位置列出哪些应用改了哪里，点一行到那个应用的管理页。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../ui/settings/settings_widgets.dart';
import 'app_page.dart';
import 'manage_parts.dart';
import 'places.dart';

class AppPlacesPage extends ConsumerWidget {
  const AppPlacesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final changes = ref.watch(appChangesProvider);
    return ManagePage(
      title: '应用的改动',
      builder: (context, _) => [
        for (final (i, MapEntry(key: area, value: apps)) in changes.entries.indexed)
          SettingsGroup(
            first: i == 0,
            label: area.label,
            children: [
              for (final MapEntry(key: app, value: lines) in apps.entries)
                SettingsTile(
                  leading: manageIcon(app, 40),
                  title: app.name,
                  subtitle: lines.join('\n'),
                  onTap: () => pushManage(context, MiniAppManagePage(id: app.id)),
                ),
            ],
          ),
        if (changes.isEmpty)
          const Padding(padding: EdgeInsets.only(top: Gap.xxl), child: RucMessage(text: '没有应用改动 RUCGo')),
      ],
    );
  }
}
