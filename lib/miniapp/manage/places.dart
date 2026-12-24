/// 迷你应用改了 RUCGo 的哪些地方，按位置列。「应用的改动」与应用管理页用同一份说法。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../plugins/points.dart' show isPagePoint;
import '../../plugins/replaceable.dart';
import '../../plugins/switches.dart';
import '../../state/plugins.dart' show replacementsProvider;
import '../apps.dart';
import '../builder/app_look.dart' show alwaysActionLines, changeNames;
import '../user_apps.dart' show allMiniApps;
import 'manage_parts.dart' show miniAppManifestsProvider;

/// 改动在 App 的哪里，按这个顺序列。学业往后几类与服务页的分组一样。
enum PlaceArea {
  today('今天页'),
  agenda('日程'),
  services('服务页'),
  tabs('底栏'),
  reminders('提醒'),
  calendar('系统日历'),
  remi('Remi'),
  study('学业'),
  life('生活'),
  spaces('场地'),
  news('资讯'),
  affairs('事务'),
  finance('财务'),
  look('外观'),
  other('其他');

  const PlaceArea(this.label);

  final String label;

  static const _starts = {
    today: ['today.', 'page.today@'],
    agenda: ['agenda.', 'page.agenda@', 'page.todos@', 'data.schedule@', 'data.timetable@', 'data.calendar@'],
    services: ['services.', 'page.services@'],
    tabs: ['tabs.', 'shell.'],
    reminders: ['reminders.'],
    calendar: ['calendar.'],
    remi: ['remi.', 'agent.', 'page.remi@'],
    study: [
      'courses.', 'grades.', 'exams.', 'rooms.',
      'page.myCourses@', 'page.handin@', 'page.homework@', 'page.grades@', 'page.exams@', 'page.evaluation@',
      'page.courseSearch@', 'page.freeRooms@', 'page.creditProgress@', 'page.library@',
      'data.grades@', 'data.exams@', 'data.credits@', 'data.evaluations@', 'data.vacancies@', 'data.rooms.', 'data.courses@',
      'action.evaluation.',
    ],
    life: [
      'card.', 'repair.', 'canteen.',
      'page.card@', 'page.trades@', 'page.bill@', 'page.power@', 'page.repair@', 'page.canteen@', 'page.hospital@',
      'data.card.', 'data.repairs@', 'data.canteens@',
      'action.card.', 'action.repair.', 'action.hospital.',
    ],
    spaces: [
      'bookings.', 'spaces.', 'sports.',
      'page.booking@', 'page.sports@', 'page.reservations@', 'page.spaces.',
      'data.bookings@', 'data.spaces@', 'data.venues@',
      'action.space.',
    ],
    news: [
      'mail.', 'notices.', 'activities.', 'news.',
      'page.mail@', 'page.notices@', 'page.news@', 'page.activities@',
      'data.notices@', 'data.notice.', 'data.news@', 'data.activities', 'data.activity.',
      'action.activity.',
    ],
    affairs: [
      'hall.', 'visitor.',
      'page.hall', 'page.applications@', 'page.visitor@',
      'data.applications@', 'data.visitors@', 'data.hall.',
      'action.hall.', 'action.visitor.',
    ],
    finance: ['page.fees@', 'page.income@', 'data.fees@'],
    look: ['app.'],
  };

  /// 一处（自带插件的编号、服务、包装点）在哪里。
  static PlaceArea of(String id) => _starts.entries.where((e) => e.value.any(id.startsWith)).firstOrNull?.key ?? other;
}

/// 已经说了在哪里时的叫法。没列的照 [changeNames]。
const _names = {
  'agenda.lesson@1': '课程',
  'today.now@1': '「此刻」',
};

/// 一个应用改了哪些地方，每处一句话。[replaced] 给了就只说这些真代替着的。
Map<PlaceArea, List<String>> changesByArea(Map<String, Object?> manifest, {bool Function(String id)? replaced}) {
  final said = <PlaceArea, Map<String Function(String names), Set<String>>>{};
  void say(String id, String Function(String names) line, [String? name]) =>
      ((said[PlaceArea.of(id)] ??= {})[line] ??= {}).add(name ?? _names[id] ?? changeNames[id] ?? id);

  for (final id in declaredReplaces(manifest)) {
    if (replaced?.call(id) ?? true) say(id, _replaces, replaceablePlugins[id]?.label);
  }
  for (final id in (manifest['wraps'] as List<Object?>? ?? const []).whereType<String>()) {
    say(id, isPagePoint(id) ? _page : _look);
  }
  for (final h in (manifest['hooks'] as List<Object?>? ?? const []).whereType<Map<String, Object?>>()) {
    if ((h['kind'], h['name']) case (final String kind, final String id)) {
      say(id, switch (kind) {
        _ when id.startsWith('action.') => kind == 'after' ? _result : _check,
        'provide' => _adds,
        _ when id.startsWith('data.') => _data,
        _ => _changes,
      });
    }
  }
  final remi = [
    for (final line in alwaysActionLines(manifest)) '添加工具：$line',
    if (remiCardsOf(manifest).isNotEmpty) '在回答中显示卡片',
    for (final s in skillsOf(manifest)) '添加做法说明：${s.description.split('。').first}',
  ];
  return {
    for (final area in PlaceArea.values)
      if ([
        for (final MapEntry(key: line, value: names) in (said[area] ?? const {}).entries) line(names.join('、')),
        if (area == PlaceArea.remi) ...remi,
      ] case final lines when lines.isNotEmpty)
        area: lines,
  };
}

String _replaces(String names) => '代替$names';
String _page(String names) => '接管整个页面：$names';
String _look(String names) => '改动$names的显示';
String _data(String names) => '改动$names的数据';
String _changes(String names) => '改动$names';
String _adds(String names) => '在$names中加入内容';
String _check(String names) => '办理前检查，可阻止：$names';
String _result(String names) => '办理后获取结果：$names';

Iterable<String> declaredReplaces(Map<String, Object?> manifest) =>
    (manifest['replaces'] as List<Object?>? ?? const []).whereType<String>();

/// 启用着的应用现在改了哪些地方：每个位置有哪些应用，各做了什么。清单还没读好时是空的。
final appChangesProvider = Provider.autoDispose<Map<PlaceArea, Map<MiniAppManifest, List<String>>>>((ref) {
  PluginSwitches.changes.addListener(ref.invalidateSelf);
  ref.onDispose(() => PluginSwitches.changes.removeListener(ref.invalidateSelf));
  final manifests = ref.watch(miniAppManifestsProvider).value ?? const {};
  final on = [for (final app in allMiniApps) if (PluginSwitches.isOn(app.caller)) app];
  // 几个应用代替同一项时只有一个算数，问内核是哪个。
  final asked = <String, int>{};
  for (final app in on) {
    for (final id in declaredReplaces(manifests[app.caller] ?? const {}).toSet()) {
      asked[id] = (asked[id] ?? 0) + 1;
    }
  }
  final winners = asked.values.any((n) => n > 1) ? ref.watch(replacementsProvider) : const <String, MiniAppManifest>{};
  final out = <PlaceArea, Map<MiniAppManifest, List<String>>>{};
  for (final app in on) {
    final changes = changesByArea(
      manifests[app.caller] ?? const {},
      replaced: (id) => asked[id] == 1 || (winners[id]?.id ?? app.id) == app.id,
    );
    for (final MapEntry(key: area, value: lines) in changes.entries) {
      (out[area] ??= {})[app] = lines;
    }
  }
  return {for (final area in PlaceArea.values) area: ?out[area]};
}, name: 'appChanges');
