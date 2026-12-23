/// App 开放的每一处现在由谁提供、被哪些应用改着，照内核里真装着的算。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../plugins/kernel.dart';
import '../../plugins/points.dart' show isPagePoint;
import '../../plugins/replaceable.dart';
import '../../state/plugins.dart';
import '../apps.dart';
import '../builder/app_look.dart' show changeNames;

/// 设置里「应用的改动」按这几类分。
enum PlaceArea {
  today('今天页', Icons.wb_sunny_outlined),
  agenda('日程与待办', Icons.calendar_today_outlined),
  services('服务页', Icons.grid_view_outlined),
  tabs('底栏', Icons.tab_outlined),
  remi('Remi', Icons.forum_outlined),
  reminders('提醒与系统日历', Icons.notifications_outlined),
  pages('页面与列表', Icons.web_asset_outlined),
  data('学校数据', Icons.storage_outlined),
  actions('办理', Icons.how_to_reg_outlined),
  look('颜色', Icons.palette_outlined);

  const PlaceArea(this.label, this.icon);

  final String label;
  final IconData icon;

  /// 一处的名字（插件编号、服务、包装点）归哪一类。
  static PlaceArea of(String name) => switch (name) {
    _ when _has(name, ['today.', 'page.today']) => today,
    _ when _has(name, ['agenda.', 'page.agenda', 'page.todos', 'data.schedule', 'data.timetable', 'data.calendar']) => agenda,
    _ when _has(name, ['services.', 'page.services']) => services,
    _ when _has(name, ['tabs.', 'shell.']) => tabs,
    _ when _has(name, ['remi.', 'agent.', 'page.remi']) => remi,
    _ when _has(name, ['reminders.', 'calendar.']) => reminders,
    _ when name.startsWith('data.') => data,
    _ when name.startsWith('action.') => actions,
    _ when name.startsWith('app.') => look,
    _ => pages,
  };

  static bool _has(String name, List<String> starts) => starts.any(name.startsWith);
}

/// 一个应用在一处做了什么。
enum PlaceUse {
  replaces('提供'),
  page('接管整个页面'),
  look('改动界面'),
  content('改动内容'),
  adds('加入内容'),
  acts('检查办理或获取结果');

  const PlaceUse(this.label);

  final String label;

  static PlaceUse of(String name, Registration by) => switch (by) {
    Registration.wrap => isPagePoint(name) ? page : look,
    _ when name.startsWith('action.') => acts,
    Registration.provide => adds,
    _ => content,
  };
}

/// 开放的一处。同一类里叫法一样的（日程页的课与别的日程）是一处。
class AppPlace {
  AppPlace(this.area, this.name, this.label);

  final PlaceArea area;
  final String name;

  /// 在自己那一类里的叫法，不再说是哪一类的。
  final String label;

  /// 哪些应用在这里做了什么，先生效的在前。空的是自带的原样。
  final apps = <MiniAppManifest, Set<PlaceUse>>{};

  bool get changed => apps.isNotEmpty;

  /// 换成了哪个应用的，空是自带的。
  MiniAppManifest? get provider => [for (final e in apps.entries) if (e.value.contains(PlaceUse.replaces)) e.key].lastOrNull;
}

/// 开放的全部地方。装删应用、开关、权限变了都会重算。
final appPlacesProvider = Provider<List<AppPlace>>((ref) {
  ref.watch(pluginGenerationProvider);
  final places = <(PlaceArea, String), AppPlace>{};
  AppPlace at(String id, String name, [String? label]) {
    final area = PlaceArea.of(id);
    return places.putIfAbsent((area, name), () => AppPlace(area, name, label ?? name));
  }

  void use(AppPlace place, MiniAppManifest app, PlaceUse use) => (place.apps[app] ??= {}).add(use);

  final replaced = ref.watch(replacementsProvider);
  for (final p in replaceablePlugins.values) {
    final place = at(p.id, p.name, p.label);
    if (replaced[p.id] case final app?) use(place, app, PlaceUse.replaces);
  }
  for (final MapEntry(key: id, value: name) in changeNames.entries) {
    at(id, name);
  }
  for (final p in ref.watch(pluginKernelProvider).inspect()) {
    if (p.state != PluginState.running) continue;
    final app = miniAppByCaller(p.plugin.id);
    if (app == null) continue;
    for (final MapEntry(key: by, value: names) in p.registered.entries) {
      for (final id in names) {
        if (changeNames[id] case final name?) use(at(id, name), app, PlaceUse.of(id, by));
      }
    }
  }
  return places.values.toList();
}, name: 'appPlaces');
