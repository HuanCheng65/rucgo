import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/activities.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/systems/activities/activities_repository.dart';
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/ui/activities/activities_page.dart';
import 'package:rucgo/ui/activities/activity_page.dart';
import 'package:rucgo/ui/activities/scores_page.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/fills.dart';
import 'support/sign_in.dart';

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
    this.pastRows,
  })
      : _detail = {..._fixture('xwzx_detail')['data'] as Map<String, dynamic>, ...detail};

  RegistrationState state;
  final String? phone;
  final Map<String, dynamic> _detail;
  final calls = <String>[];
  /// 交报名时登录过期一次。
  bool expired = false;
  final signIn = SignInDone();
  final List<Map<String, dynamic>>? joinedRows;
  final bool scoresFail;

  /// 一共只取得到这么多页，之后是空的；不给就每页都有。
  int? pages;

  /// 往期、搜索回的行；没给就用列表的样本。
  final List<Map<String, dynamic>>? pastRows;

  @override
  Future<List<ActivitySummary>> upcoming({DateTime? now}) async {
    calls.add('upcoming');
    return [for (final r in _rows('xwzx_search')) ActivitySummary.fromJson(r)];
  }

  @override
  Future<({int total, List<ActivitySummary> activities})> browse({int page = 1, String query = '', ActivityKind? kind}) async {
    calls.add('browse $page "$query" $kind');
    final rows = pages != null && page > pages! ? const <Map<String, dynamic>>[] : pastRows ?? _rows('xwzx_search');
    return (total: 40, activities: [for (final r in rows) ActivitySummary.fromJson(r)]);
  }

  @override
  Future<Map<ActivityKind, String>> typeNames() async => {
        for (final (level, file) in [(1, 'root'), (2, '95'), (3, '22')])
          for (final r in _rows('xwzx_types_$file')) ActivityKind(level, int.parse(r['tid'] as String)): r['typename'] as String,
      };

  @override
  Future<List<Campus>> campuses() async =>
      [for (final r in (_fixture('xwzx_campuses')['data'] as List).cast<Map<String, dynamic>>()) Campus.fromJson(r)];

  @override
  Future<ActivityDetail> detail(int id) async => ActivityDetail.fromJson(_detail);

  @override
  Future<ActivityType> activityType(int id) async {
    calls.add('type $id');
    return ActivityType.fromJson(_detail, id);
  }

  @override
  Future<RegistrationState> registration(int id) async => state;

  @override
  Future<String?> contactPhone() async => phone;

  @override
  Future<String> register(int id) async {
    if (expired) {
      expired = false;
      signIn.expect = true;
      throw SessionExpired(portalSystem, Uri(), Uri());
    }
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
  Future<List<ScoreRecord>> scoreRecords() async => scoresFail
      ? throw const FormatException('不是 JSON')
      : [for (final r in _rows('xwzx_score_records')) ScoreRecord.fromJson(r)];

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('测试没用到 ${invocation.memberName}');
}

class _Prefs implements SharedPreferencesWithCache {
  final values = <String, String>{};

  @override
  String? getString(String key) => values[key];

  @override
  Future<void> setString(String key, String value) async => values[key] = value;

  @override
  Future<void> remove(String key) async => values.remove(key);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('活动页不该用到 ${invocation.memberName}');
}

Future<void> _show(WidgetTester tester, Widget page, _Repo repo, {_Prefs? prefs}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      activitiesRepositoryProvider.overrideWithValue(repo),
      preferencesProvider.overrideWithValue(prefs ?? _Prefs()),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      builder: fillsHost,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      navigatorObservers: [repo.signIn],
      home: page,
    ),
  ));
  await tester.pumpAndSettle();
}

const _open = RegistrationState(action: RegistrationAction.register, label: '我要报名', note: '', registrationId: null);

void main() {
  /// 列表上的活动名（标题前可能挂着角标，整行是富文本）。
  Finder named(String name) => find.textContaining(name, findRichText: true);

  testWidgets('活动：形势与政策讲座、研讨各自的积分；类别胶囊带条数，点一下就筛', (tester) async {
    final repo = _Repo(state: _open);
    await _show(tester, const ActivitiesPage(), repo);
    // 样本里讲座一条、研讨两条，各 5 分。
    expect(find.text('形势与政策讲座'), findsOneWidget);
    expect(find.text('5 分', findRichText: true), findsOneWidget);
    expect(find.text('10 分', findRichText: true), findsOneWidget);
    // 形势与政策的两类排在最前；只列眼下有活动的类别。
    expect(find.text('全部 6'), findsOneWidget);
    expect(find.text('形势与政策讲座 2'), findsOneWidget);
    expect(find.text('形势与政策研讨 2'), findsOneWidget);
    // 胶囊排得比屏幕宽，后面的在屏幕外。
    expect(find.text('“进学蓄德”读书活动 1', skipOffstage: false), findsOneWidget);
    expect(find.text('学业辅导类 1', skipOffstage: false), findsNothing);

    await tester.tap(find.text('形势与政策讲座 2'));
    await tester.pumpAndSettle();
    expect(named('数学时间'), findsOneWidget);
    expect(named('尼采《查拉图斯特拉如是说》'), findsOneWidget);
    expect(named('科普启航'), findsNothing);
  });

  testWidgets('筛选：按校区筛时没填校区的留着；校区记住，其余不记', (tester) async {
    final prefs = _Prefs();
    await _show(tester, const ActivitiesPage(), _Repo(state: _open), prefs: prefs);
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('校区'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('通州校区'));
    await tester.pumpAndSettle();
    expect(find.text('通州校区'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(named('《先锋·人大组歌》'), findsOneWidget);
    // 立德楼那场没填校区，留着。
    expect(named('尼采《查拉图斯特拉如是说》'), findsOneWidget);
    expect(named('数学时间'), findsNothing);
    expect(find.text('全部 2'), findsOneWidget);
    expect(prefs.values['activities.campus'], 'tz');
  });

  testWidgets('筛选：只看名额未满的、只看有积分的', (tester) async {
    await _show(tester, const ActivitiesPage(), _Repo(state: _open));
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('只看名额未满的'));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    // 名额已满、不用报名、报名已结束的不在了。
    expect(named('《先锋·人大组歌》'), findsNothing);
    expect(named('践行光盘行动'), findsNothing);
    expect(find.text('全部 2'), findsOneWidget);
  });

  testWidgets('卡片标名额与参与分：没满、已满分得开；不给分的、结束了的不标', (tester) async {
    final now = DateTime.now();
    ActivityCard card(DateTime begin, Seats seats, int? points) => ActivityCard(
          id: 1,
          name: '讲座',
          begin: begin,
          end: begin.add(const Duration(hours: 2)),
          location: '',
          poster: null,
          now: now,
          seats: seats,
          points: points,
        );
    final next = now.add(const Duration(days: 1));
    await _show(tester, Scaffold(body: card(next, Seats.left, 5)), _Repo(state: _open));
    expect(find.text('名额未满'), findsOneWidget);
    expect(find.text('+5 分'), findsOneWidget);
    await _show(tester, Scaffold(body: card(next, Seats.full, null)), _Repo(state: _open));
    expect(find.text('名额已满'), findsOneWidget);
    expect(find.textContaining('分'), findsNothing);
    await _show(tester, Scaffold(body: card(now.subtract(const Duration(days: 1)), Seats.left, 5)), _Repo(state: _open));
    expect(find.text('名额未满'), findsNothing);
  });

  testWidgets('详情：参与分排在名额前；不给分的不列', (tester) async {
    await _show(tester, const ActivityPage(id: 49650, name: '读书会'), _Repo(state: _open));
    expect(find.text('+5'), findsOneWidget);
    expect(find.text('参与分'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await _show(tester, const ActivityPage(id: 49650, name: '读书会'), _Repo(state: _open, detail: {'partakescore': 0}));
    expect(find.text('参与分'), findsNothing);
    expect(find.text('45'), findsOneWidget);
  });

  testWidgets('含已结束：往期接在后面，按选中的类别向学校取', (tester) async {
    final old = {..._rows('xwzx_search').first, 'aid': 1, 'aname': '往年的研讨', 'begintime': '2020-05-01 14:00:00', 'endtime': '2020-05-01 16:00:00'};
    final repo = _Repo(state: _open, pastRows: [old]);
    await _show(tester, const ActivitiesPage(), repo);
    await tester.tap(find.text('形势与政策研讨 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示已结束的'));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      named('往年的研讨'),
      300,
      scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
    );
    expect(find.text('已结束'), findsOneWidget);
    expect(repo.calls, contains('browse 1 "" ActivityKind(3, 24)'));
    expect(find.text('2020年'), findsOneWidget);
  });

  testWidgets('积分没取到：两块磁贴都写明加载失败，不留白', (tester) async {
    await _show(tester, const ActivitiesPage(), _Repo(state: _open, scoresFail: true));
    expect(find.text('加载失败'), findsNWidgets(2));
  });

  testWidgets('搜索：按名称搜，含往期', (tester) async {
    final repo = _Repo(state: _open);
    await _show(tester, const ActivitiesPage(), repo);
    await tester.tap(find.byTooltip('搜索活动'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '读书会');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(repo.calls, contains('browse 1 "读书会" null'));
    expect(find.text('共 40 个活动'), findsOneWidget);
  });

  testWidgets('搜索：总数比实际条数多，取到空页就停，不反复请求', (tester) async {
    final repo = _Repo(state: _open)..pages = 2;
    await _show(tester, const ActivitiesPage(), repo);
    await tester.tap(find.byTooltip('搜索活动'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '读书会');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    for (var i = 0; i < 6; i++) {
      await tester.drag(find.byType(CustomScrollView).last, const Offset(0, -3000));
      await tester.pumpAndSettle();
    }
    expect([for (final c in repo.calls) if (c.contains('读书会')) c],
        ['browse 1 "读书会" null', 'browse 2 "读书会" null', 'browse 3 "读书会" null']);
    expect(find.text('加载更多'), findsNothing);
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
    // 大卡上带着还没去的一共几场：已经结束的不算。
    expect(find.textContaining('共 2 场'), findsOneWidget);
    expect(find.text('${later['aname']}'), findsNothing);

    // 顶栏进「我参与的」：没结束的在前，参加过的在后。
    await tester.tap(find.byTooltip('我参加的'));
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

  testWidgets('积分：总分、按类别分项（形势与政策分讲座、研讨）、逐条记录', (tester) async {
    await _show(tester, const ScoresPage(), _Repo(state: _open));
    expect(find.text('15 分', findRichText: true), findsOneWidget);
    expect(find.text('形势与政策研讨'), findsOneWidget);
    expect(find.text('参加 2 场'), findsOneWidget);
    expect(find.text('形势与政策讲座'), findsOneWidget);
    expect(find.textContaining('形势与政策研讨 · 参与分'), findsNWidgets(2));
    expect(find.text('+5'), findsNWidgets(3));
  });

  testWidgets('积分：不在「我参与的」里的活动，查详情归类', (tester) async {
    final repo = _Repo(state: _open, joinedRows: [_rows('xwzx_joined').first]);
    await _show(tester, const ScoresPage(), repo);
    // 另两条记录的活动查了详情里的类别，样本详情是读书活动。
    expect(repo.calls, containsAll(['type 90002', 'type 90004']));
    expect(find.text('“进学蓄德”读书活动'), findsOneWidget);
  });

  testWidgets('应用能往活动卡里放东西', (tester) async {
    await installFills(tester);
    await _show(tester, const ActivitiesPage(), _Repo(state: _open));
    await expectFills(tester, 'activities');
  });

  testWidgets('确认报名后登录过期：登录回来接着报，不再问一遍', (tester) async {
    final repo = _Repo(state: _open)..expired = true;
    await _show(tester, const ActivityPage(id: 49650, name: '读书会'), repo);
    await tester.tap(find.text('我要报名'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我要报名').last);
    await tester.pumpAndSettle();
    expect(repo.signIn.count, 1);
    expect(repo.calls.where((c) => c == 'register 49650'), hasLength(1));
    expect(find.text('取消报名'), findsOneWidget);
  });

  testWidgets('筛得一个不剩时就地重置', (tester) async {
    final repo = _Repo(state: _open);
    final campus = (await repo.campuses()).first.code;
    final here = {for (final a in await repo.upcoming()) a.type.kind};
    final empty = (await repo.typeNames()).keys.firstWhere((kind) => !here.contains(kind));
    final prefs = _Prefs()..values[activityCampusKey] = campus;
    await _show(tester, const ActivitiesPage(), repo, prefs: prefs);
    final container = ProviderScope.containerOf(tester.element(find.byType(ActivitiesPage)));
    await container
        .read(activityFilterProvider.notifier)
        .set(ActivityFilter(kind: empty, campus: campus));
    await tester.pumpAndSettle();
    expect(find.text('没有符合条件的活动'), findsOneWidget);
    await tester.ensureVisible(find.text('清除筛选'));
    await tester.tap(find.text('清除筛选'));
    await tester.pumpAndSettle();
    expect(find.text('没有符合条件的活动'), findsNothing);
    expect(prefs.values, isNot(contains(activityCampusKey)));
  });
}
