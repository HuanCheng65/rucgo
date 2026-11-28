import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/hall/hall_repository.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/ui/hall/hall_applications_page.dart';
import 'package:rucgo/ui/hall/hall_matter_page.dart';
import 'package:rucgo/ui/hall/hall_messages_page.dart';
import 'package:rucgo/ui/hall/hall_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 办事大厅几页用脱敏样本走一遍：画得出来、不溢出，看过的游标前移，点消息会
/// 标已读。

List<Map<String, dynamic>> _rows(String name, String key) =>
    (reserveObject(asJsonObject(File('test/fixtures/$name.json').readAsStringSync()))[key] as List)
        .cast<Map<String, dynamic>>();

class _Hall implements HallRepository {
  /// 每条申请的状态码，测试里改它来模拟审批推进。
  final status = <int, int>{};
  final marked = <int>[];

  @override
  Future<HallCounts> counts() async => const HallCounts(unreadMessages: 6, todo: 0);

  @override
  Future<List<HallMatter>> matters() async =>
      [for (final row in _rows('hall_apps', 'list')) HallMatter.fromJson(row)];

  @override
  Future<List<HallApplication>> applications({int page = 1, int pageSize = 20}) async => [
        for (final row in _rows('hall_inst_list', 'list'))
          HallApplication.fromJson({...row, 'status': status[row['inst_id']] ?? row['status']}),
      ];

  @override
  Future<List<HallLogEntry>> log(HallApplication application) async =>
      [for (final row in _rows('hall_log', 'lists')) HallLogEntry.fromJson(row)];

  @override
  Future<List<FilledHallForm>> applicationForms(HallApplication application) async {
    final deal = reserveObject(asJsonObject(File('test/fixtures/hall_deal_data.json').readAsStringSync()));
    final definition = reserveObject(asJsonObject(File('test/fixtures/hall_form_1565.json').readAsStringSync()));
    return [
      FilledHallForm(
        form: parseHallForm(definition, (deal['auth'] as Map)['1565'] as Map<String, dynamic>),
        values: (deal['data'] as Map)['1565'] as Map<String, dynamic>,
      ),
    ];
  }

  @override
  Future<HallMessagePage> messages({int page = 1, int pageSize = 20, bool unreadOnly = false}) async {
    final rows = _rows('hall_messages', 'data');
    return HallMessagePage(messages: [for (final row in rows) HallMessage.fromJson(row)], total: rows.length);
  }

  @override
  Future<void> markRead(HallMessage message) async => marked.add(message.id);
}

class _Prefs implements SharedPreferencesWithCache {
  final values = <String, Object>{};

  @override
  String? getString(String key) => values[key] as String?;

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('办事大厅不该用到 ${invocation.memberName}');
}

Future<void> _show(WidgetTester tester, Widget page, {required _Hall hall, _Prefs? prefs}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      hallRepositoryProvider.overrideWithValue(hall),
      preferencesProvider.overrideWithValue(prefs ?? _Prefs()),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('办事大厅：我的申请、通知消息、全部事项', (tester) async {
    await _show(tester, const HallPage(), hall: _Hall());
    expect(find.text('我的申请'), findsOneWidget);
    expect(find.text('6 条未读'), findsOneWidget);
    expect(find.text('在学证明'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '请假');
    await tester.pump();
    expect(find.text('学生教学活动请假'), findsOneWidget);
    expect(find.text('在学证明'), findsNothing);
  });

  testWidgets('事项页：指南原生排版，能办的给入口', (tester) async {
    final leave = (await _Hall().matters()).firstWhere((m) => m.name == '学生教学活动请假');
    await _show(tester, HallMatterPage(matter: leave), hall: _Hall());
    expect(find.text('办事指南'), findsOneWidget);
    expect(find.text('前往办理'), findsOneWidget);
  });

  testWidgets('我的申请：第一次只记起点；之后状态变了的带圆点，看过就前移', (tester) async {
    final hall = _Hall();
    final prefs = _Prefs();
    await _show(tester, const HallApplicationsPage(), hall: hall, prefs: prefs);
    expect(find.text('新生入学登记表-某学院-某某'), findsOneWidget);
    expect(prefs.values.keys, contains('watch.hall.seen'));
    final seen = prefs.values['watch.hall.seen'];

    // 有一条被退回去重办：状态从 2 变成 0。
    hall.status[90000001] = 0;
    await tester.pumpWidget(const SizedBox());
    await _show(tester, const HallApplicationsPage(), hall: hall, prefs: prefs);
    expect(prefs.values['watch.hall.seen'], isNot(seen));
  });

  testWidgets('申请详情：状态、时间与处理记录', (tester) async {
    final application = (await _Hall().applications()).first;
    await _show(tester, HallApplicationPage(application: application), hall: _Hall());
    expect(find.text('已完成'), findsWidgets);
    expect(find.text('发起者 · 提交'), findsOneWidget);
    expect(find.text('审批 · 同意'), findsOneWidget);
    expect(find.text('查看申请内容'), findsOneWidget);

    await tester.tap(find.text('查看申请内容'));
    await tester.pumpAndSettle();
    expect(find.text('团体活动室-某公寓101'), findsOneWidget);
    expect(find.text('第 2 行'), findsOneWidget);
    expect(find.text('同学乙'), findsOneWidget);
  });

  testWidgets('通知消息：点一条先标已读，说的是自己的申请就进原生详情', (tester) async {
    final hall = _Hall();
    await _show(tester, const HallMessagesPage(), hall: hall);
    await tester.tap(find.textContaining('业务，已完成').first);
    await tester.pumpAndSettle();
    expect(hall.marked, [1003]);
    expect(find.text('处理记录'), findsOneWidget);
  });

  test('看过的游标键都登记在设置存储的允许清单里', () {
    expect(hallWatchKeys, {'watch.hall.seen', 'watch.hall.notified'});
  });
}
