/// 设置 › 迷你应用 › 应用的改动：App 的每一处由谁提供、被哪些应用改着。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../ui/settings/settings_widgets.dart';
import '../apps.dart';
import 'app_page.dart';
import 'manage_parts.dart';
import 'places.dart';

class AppPlacesPage extends ConsumerWidget {
  const AppPlacesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final places = ref.watch(appPlacesProvider);
    final changed = [for (final p in places) if (p.changed) p];
    return ManagePage(
      title: '应用的改动',
      builder: (context, _) => [
        if (changed.isNotEmpty)
          SettingsGroup(first: true, label: '已改动', children: [
              for (final p in changed) _PlaceRow(p, title: p.name, area: changed.any((o) => o != p && o.name == p.name)),
            ]),
        SettingsGroup(
          first: changed.isEmpty,
          label: '可改动的部分',
          children: [
            for (final area in PlaceArea.values)
              PermissionRow(
                icon: area.icon,
                title: area.label,
                value: '${places.where((p) => p.area == area).length} 处',
                onTap: () => pushManage(context, _AreaPage(area)),
              ),
          ],
        ),
      ],
    );
  }
}

class _AreaPage extends ConsumerWidget {
  const _AreaPage(this.area);

  final PlaceArea area;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final places = [for (final p in ref.watch(appPlacesProvider)) if (p.area == area) p];
    return ManagePage(
      title: area.label,
      builder: (context, _) => [
        for (final (i, (label, rows)) in [
          ('已改动', [for (final p in places) if (p.changed) p]),
          ('自带', [for (final p in places) if (!p.changed) p]),
        ].where((g) => g.$2.isNotEmpty).indexed)
          SettingsGroup(first: i == 0, label: label, children: [for (final p in rows) _PlaceRow(p)]),
      ],
    );
  }
}

/// 一处：叫什么，现在由谁提供、被谁改着。点开是那个应用；不止一个应用就先列出来。
class _PlaceRow extends StatelessWidget {
  const _PlaceRow(this.place, {this.title, this.area = false});

  final AppPlace place;

  /// 默认用 [AppPlace.label]。
  final String? title;

  /// 两类里叫法一样的（列表里的成绩、学校数据里的成绩）放在一起时，右边写是哪一类。
  final bool area;

  @override
  Widget build(BuildContext context) {
    final apps = place.apps.entries.toList();
    return SettingsTile(
      title: title ?? place.label,
      subtitle: apps.isEmpty ? null : [for (final e in apps) placeText(e.key, e.value)].join('\n'),
      value: area ? place.area.label : null,
      onTap: switch (apps) {
        [] => null,
        [final only] => () => _openApp(context, only.key),
        _ => () => pushManage(context, _PlacePage(place.area, place.name)),
      },
    );
  }
}

String useText(Set<PlaceUse> uses) => [for (final u in PlaceUse.values) if (uses.contains(u)) u.label].join('、');

/// 一个应用在一处做了什么，一行说完。
String placeText(MiniAppManifest app, Set<PlaceUse> uses) {
  final rest = uses.difference({PlaceUse.replaces});
  return [
    if (uses.contains(PlaceUse.replaces)) '由「${app.name}」提供',
    if (rest.isNotEmpty) '「${app.name}」${useText(rest)}',
  ].join('，');
}

void _openApp(BuildContext context, MiniAppManifest app) => pushManage(context, MiniAppManagePage(id: app.id));

/// 几个应用都改着的一处，照生效的先后列。
class _PlacePage extends ConsumerWidget {
  const _PlacePage(this.area, this.name);

  final PlaceArea area;
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final place = ref.watch(appPlacesProvider).where((p) => p.area == area && p.name == name).firstOrNull;
    final provider = place?.provider;
    return ManagePage(
      title: name,
      builder: (context, _) => [
        SettingsGroup(
          first: true,
          children: [
            SettingsTile(
              title: '提供者',
              value: provider?.name,
              // 自带的点了没有去处，只写字。
              trailing: provider == null
                  ? Text('RUCGo 自带', style: context.type.rowMeta.copyWith(color: context.colors.textSecondary))
                  : null,
              onTap: provider == null ? null : () => _openApp(context, provider),
            ),
          ],
        ),
        if (place != null && place.changed)
          SettingsGroup(
            label: '改动，依次生效',
            children: [
              for (final MapEntry(key: app, value: uses) in place.apps.entries)
                SettingsTile(
                  leading: manageIcon(app, 40),
                  title: app.name,
                  subtitle: useText(uses),
                  onTap: () => _openApp(context, app),
                ),
            ],
          )
        else
          const Padding(padding: EdgeInsets.only(top: Gap.xl), child: RucMessage(text: '没有应用改动这里')),
      ],
    );
  }
}
