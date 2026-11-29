import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/activities/activities_repository.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/ui/activities/activities_page.dart';
import 'package:rucgo/ui/activities/activity_page.dart';
import 'package:rucgo/ui/activities/scores_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 活动几页用脱敏样本走一遍：列表、报名前确认联系方式、取消前确认、办不了的转网页。

Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

List<Map<String, dynamic>> _rows(String name) =>
    ((_fixture(name)['data'] as Map)['data'] as List).cast<Map<String, dynamic>>();

class _Repo implements ActivitiesRepository {
  _Repo({
    required this.state,
    this.phone = '13800000000',
    Map<String, Object?> detail = const {},
    this.joinedRows,
    this.scoresFail = false,
  })
      : _detail = {..._fixture('xwzx_detail')['data'] as Map<String, dynamic>, ...detail};

  RegistrationState state;
  final String? phone;
  final Map<String, dynamic> _detail;
  final calls = <String>[];
  final List<Map<String, dynamic>>? joinedRows;
  final bool scoresFail;

  @override
  Future<({int total, List<ActivitySummary> activities})> activities(ActivityFeed feed, {int page = 1}) async {
    calls.add('list ${feed.type} $page');
    return (total: 5, activities: [for (final r in _rows('xwzx_list')) ActivitySummary.fromJson(r)]);
  }

  @override
  Future<List<ActivitySummary>> upcoming({DateTime? now}) async {
    calls.add('upcoming');
    return [for (final r in _rows('xwzx_list')) ActivitySummary.fromJson(r)];
  }

  @override
  Future<ActivityDetail> detail(int id) async => ActivityDetail.fromJson(_detail);

  @override
  Future<RegistrationState> registration(int id) async => state;

  @override
  Future<String?> contactPhone() async => phone;

  @override
  Future<String> register(int id) async {
    calls.add('register $id');
    state = const RegistrationState(action: RegistrationAction.cancel, label: '取消报名', note: '', registrationId: 7);
    return '报名成功';
  }

  @override
  Future<String> cancel(int registrationId) async {
    calls.add('cancel $registrationId');
    return '取消成功';
  }

  @override
  Future<List<JoinedActivity>> joined() async =>
      [for (final r in joinedRows ?? _rows('xwzx_joined')) JoinedActivity.fromJson(r)];

  @override
  Future<List<ScoreCategory>> scores() async => scoresFail
      ? throw const FormatException('不是 JSON')
      : [for (final r in (_fixture('xwzx_scores')['data'] as List).cast<Map<String, dynamic>>()) ScoreCategory.fromJson(r)];

  @override
  Future<({int total, List<ScoreRecord> records})> scoreRecords({int page = 1}) async =>
      (total: 3, records: [for (final r in _rows('xwzx_score_records')) ScoreRecord.fromJson(r)]);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('测试没用到 ${invocation.memberName}');
}

class _Prefs implements SharedPreferencesWithCache {
  @override
  String? getString(String key) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('活动页不该用到 ${invocation.memberName}');
}

Future<void> _show(WidgetTester tester, Widget page, _Repo repo) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      activitiesRepositoryProvider.overrideWithValue(repo),
      preferencesProvider.overrideWithValue(_Prefs()),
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

const _open = RegistrationState(action: RegistrationAction.register, label: '我要报名', note: '', registrationId: null);

void main() {
  testWidgets('活动：积分总数、按排法翻、还有下一页时能加载更多', (tester) async {
    final repo = _Repo(state: _open);
    await _show(tester, const ActivitiesPage(), repo);
    expect(find.text('60 分', findRichText: true), findsOneWidget);
    // 标题前可能挂着「可报名」的角标，整行是富文本。
    expect(find.textContaining('“薪火相传·经典共品”读书会第十期——十字路口的选择', findRichText: true), findsOneWidget);
    // 默认是「即将开始」：一次取完，没有下一页。
    expect(repo.calls, contains('upcoming'));
    expect(find.text('加载更多'), findsNothing);

    await tester.tap(find.text('最新'));
    await tester.pumpAndSettle();
    expect(repo.calls, contains('list new 1'));
    expect(find.text('加载更多'), findsOneWidget);
  });

  testWidgets('积分没取到：磁贴写明加载失败，不留白', (tester) async {
    await _show(tester, const ActivitiesPage(), _Repo(state: _open, scoresFail: true));
    expect(find.text('加载失败'), findsOneWidget);
    expect(find.text('60 分', findRichText: true), findsNothing);
  });

  testWidgets('报了名、还没开始的活动：最近的一个做主角，开始时刻用大号数字', (tester) async {
    final next = DateTime.now().add(const Duration(days: 2));
    String at(DateTime d, int h) =>
        '${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')} ${'$h'.padLeft(2, '0')}:00:00';
    final rows = _rows('xwzx_joined');
    final soon = {...rows[0], 'begintime': at(next, 19), 'endtime': at(next, 21)};
    final later = {...rows[1], 'begintime': at(next.add(const Duration(days: 3)), 9), 'endtime': at(next.add(const Duration(days: 3)), 11)};
    await _show(tester, const ActivitiesPage(), _Repo(state: _open, joinedRows: [later, soon, rows[2]]));
    expect(find.text('19:00'), findsOneWidget);
    expect(find.text('${soon['aname']}'), findsOneWidget);
    // 磁贴上是还没去的场数：已经结束的不算。
    expect(find.text('2 场', findRichText: true), findsOneWidget);
    expect(find.text('${later['aname']}'), findsNothing);

    // 点磁贴进「我参与的」：没结束的在前，参加过的在后。
    await tester.tap(find.text('2 场', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.text('我参加的'), findsWidgets);
    expect(find.text('${later['aname']}'), findsOneWidget);
    expect(find.text('已参加'), findsOneWidget);
    expect(find.text('${rows[2]['aname']}'), findsOneWidget);
  });

  testWidgets('报名：先确认联系方式，报名后按钮变成取消报名', (tester) async {
    final repo = _Repo(state: _open);
    await _show(tester, const ActivityPage(id: 49650, name: '读书会'), repo);
    expect(find.text('教三3305'), findsOneWidget);

    await tester.tap(find.text('我要报名'));
    await tester.pumpAndSettle();
    expect(find.text('将以 13800000000 作为联系方式报名。'), findsOneWidget);
    // 确认框的标题与按钮照服务端的按钮字。
    await tester.tap(find.text('我要报名').last);
    await tester.pumpAndSettle();
    expect(repo.calls, contains('register 49650'));
    expect(find.text('报名成功'), findsOneWidget);
    expect(find.text('取消报名'), findsOneWidget);
  });

  testWidgets('取消报名：确认后用报名记录标识取消；不确认就不发', (tester) async {
    final repo = _Repo(
      state: const RegistrationState(action: RegistrationAction.cancel, label: '取消报名', note: '', registrationId: 7),
    );
    await _show(tester, const ActivityPage(id: 49650, name: '读书会'), repo);
    await tester.tap(find.text('取消报名'));
    await tester.pumpAndSettle();
    expect(find.text('取消后名额立即释放，可能被他人报名。'), findsOneWidget);
    // 关掉对话框的按钮是「暂不取消」，不与「取消报名」并排写成「取消」。
    expect(find.text('取消'), findsNothing);
    await tester.tap(find.text('暂不取消'));
    await tester.pumpAndSettle();
    expect(repo.calls, isNot(contains('cancel 7')));

    await tester.tap(find.text('取消报名'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消报名').last);
    await tester.pumpAndSettle();
    expect(repo.calls, contains('cancel 7'));
  });

  testWidgets('只许团队报名的、名额已满的：前者转网页，后者按钮不可点、说明照服务端', (tester) async {
    await _show(tester, const ActivityPage(id: 49650, name: '读书会'), _Repo(state: _open, detail: {'yxbmxs': '2'}));
    final team = find.ancestor(of: find.text('我要报名'), matching: find.byType(InkWell));
    expect(find.descendant(of: team, matching: find.byIcon(Icons.north_east_rounded)), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await _show(
      tester,
      const ActivityPage(id: 49650, name: '读书会'),
      _Repo(
        state: const RegistrationState(
            action: RegistrationAction.none, label: '名额已满', note: '本次活动报名名额已满', registrationId: null),
      ),
    );
    expect(find.text('名额已满'), findsOneWidget);
    expect(find.text('本次活动报名名额已满'), findsOneWidget);
  });

  testWidgets('没登记手机号的不在应用里报，不弹确认', (tester) async {
    final repo = _Repo(state: _open, phone: null);
    await _show(tester, const ActivityPage(id: 49650, name: '读书会'), repo);
    await tester.tap(find.text('我要报名'));
    await tester.pump();
    await tester.pump();
    // 推出的是网页页（测试环境没有 WebView，建它时报的就是这个），没有弹确认。
    expect('${tester.takeException()}', contains('InAppWebViewPlatform'));
    expect(find.textContaining('作为联系方式报名'), findsNothing);
    expect(repo.calls, isNot(contains('register 49650')));
  });

  testWidgets('积分：总分、各类积分与记录', (tester) async {
    await _show(tester, const ScoresPage(), _Repo(state: _open));
    // 总分是大号数字加单位的富文本，与「素质拓展认证」那一行的「60 分」各一处。
    expect(find.text('60 分', findRichText: true), findsNWidgets(2));
    expect(find.text('素质拓展认证'), findsOneWidget);
    expect(find.text('参加 12 场'), findsOneWidget);
    expect(find.text('积分记录'), findsOneWidget);
    expect(find.text('+5'), findsWidgets);
  });
}
