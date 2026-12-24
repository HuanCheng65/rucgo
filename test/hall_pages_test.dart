import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/record_services.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/systems/hall/engine.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/hall/hall_repository.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/reserve/reserve_repository.dart';
import 'package:rucgo/ui/hall/reserve_pages.dart';
import 'package:rucgo/ui/hall/hall_applications_page.dart';
import 'package:rucgo/ui/hall/hall_apply_page.dart';
import 'package:rucgo/ui/hall/hall_matter_page.dart';
import 'package:rucgo/ui/hall/hall_messages_page.dart';
import 'package:rucgo/ui/hall/hall_page.dart';
import 'package:rucgo/ui/hall/hall_topic_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hall_engine.dart';
import 'support/hall_forms.dart';
import 'support/fills.dart';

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
  Future<List<HallMatterRef>> crowd(int type) async => switch (type) {
        1 => [(reserve: false, id: 545), (reserve: false, id: 377), (reserve: false, id: 660)],
        2 => [(reserve: false, id: 353)],
        _ => [],
      };

  @override
  Future<List<HallMatterRef>> topics() async => [(reserve: false, id: 629)];

  @override
  Future<List<HallTag>> tags() async => [
        const HallTag(id: 3, name: '生活服务', matters: [(reserve: false, id: 545)]),
        const HallTag(id: 1, name: 'IT服务', matters: [(reserve: false, id: 377), (reserve: false, id: 353)]),
      ];

  /// 首页的专题（629）指向专题 6；内容借用「证明类业务办理」的样本，它有两组。
  @override
  Future<HallTopic> topic(int id) async {
    if (id != 6) throw StateError('样本里没有专题 $id');
    return HallTopic.fromJson(reserveObject(asJsonObject(File('test/fixtures/hall_topic.json').readAsStringSync())));
  }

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

  /// 研讨室预约那张表，发起环节的权限；上传图片、数据源、其他申请人改成不可填，
  /// 其余能原生填。
  @override
  Future<HallLaunch> launch(HallFormMatter matter, {bool back = false, int? reserveId}) async {
    if (back) step--;
    launches++;
    if (synthetic case final Map<String, dynamic> definition) {
      return HallLaunch(
        entry: matter.entry, appId: matter.id, name: matter.name, submitText: '提交', successText: '', departId: 1,
        reserveId: reserveId,
        forms: [HallLaunchForm(form: parseHallForm(definition, const {}), prefill: syntheticPrefill())],
      );
    }
    final definition = reserveObject(asJsonObject(File('test/fixtures/hall_form_1565.json').readAsStringSync()));
    final plugins = jsonDecode(definition['plugins'] as String) as Map<String, dynamic>;
    // 数据源按预约号取，要从预约进来；单独发起时改成按申请人一栏的值取，也能测
    // 取数据源与回填。
    if (reserveId == null) {
      ((plugins['plugins'] as Map)['DataSource_83']['attr']['data'] as Map)['conditions'] = [
        {'key': 'id', 'type': 1, 'value': 'User_30', 'isTrigger': 0},
      ];
    }
    definition['plugins'] = jsonEncode(plugins);
    const auth = {
      'User_30': 'front_readonly', 'User_32': 'front_readonly', 'User_54': 'forbidden', 'User_73': 'front_readonly',
      'Alert_27': 'writable', 'Input_51': 'require', 'Input_78': 'front_readonly', 'Input_80': 'front_readonly',
      'Input_82': 'front_readonly', 'Radio_25': 'require', 'Ximage_23': 'forbidden', 'Calendar_56': 'forbidden',
      'Validate_84': 'writable', 'DataSource_83': 'readable', 'MultiInput_21': 'require', 'MultiInput_53': 'forbidden',
      'RepeatTable_65': 'readable', 'Input_69': 'front_readonly', 'Input_70': 'require', 'Input_71': 'require', 'Input_75': 'require',
    };
    return HallLaunch(
      entry: matter.entry,
      appId: matter.id,
      name: matter.name,
      submitText: '正式提交',
      successText: '发起成功',
      departId: 1,
      stepNames: steps,
      step: step,
      reserveId: reserveId,
      forms: [
        HallLaunchForm(
          form: parseHallForm(definition, auth),
          prefill: const {'User_30': '某某', 'User_32': '2026000000', 'User_73': '某学院', 'Input_78': '团体活动室-某公寓101', 'Input_80': '某社区', 'Input_82': '2026-12-01 12:00-13:00'},
        ),
      ],
    );
  }

  /// 研讨室预约表的数据源按预约号取回预约的资源；这里不论参数都给同一条。
  final dataSourceRequests = <DataSourceRequest>[];

  /// 为真时下一次取数据源失败，模拟网络断开。
  bool failNextDataSource = false;

  @override
  Future<Map<String, Object?>> dataSource(DataSourceRequest request, HallLaunch launch) async {
    dataSourceRequests.add(request);
    if (failNextDataSource) {
      failNextDataSource = false;
      throw const SocketException('网络不通');
    }
    return {
      'e': 0,
      'm': '操作成功',
      'd': {'list': {'name': '团体活动室-某公寓101', 'json_address': '某社区', 'time': '2026-12-01 12:00-13:00'}},
    };
  }

  /// 设了就发起这张合成的表（权限用定义自带的状态），不用研讨室那张。
  Map<String, dynamic>? synthetic;

  /// 合成那张表每次发起时的预填。
  Map<String, dynamic> Function() syntheticPrefill = () => const {};

  /// 设了，下一次提交按栏拒绝，错误是这个（服务端 10049 的 `d`）。
  Object? rejectNextSubmit;

  /// 设了就是分步骤的事项，[step] 是服务端记着的当前步。
  List<String> steps = const [];
  int step = 0;
  int launches = 0;
  bool backSubmitted = false;

  Map<int, Map<String, Object?>>? submitted;
  int? submittedReserveId;

  @override
  Future<HallSubmitOutcome> submit(HallLaunch launch, Map<int, Map<String, Object?>> formData,
      {bool back = false}) async {
    submittedReserveId = launch.reserveId;
    if (back) {
      backSubmitted = true;
      return HallSubmitOutcome.nextStep;
    }
    if (rejectNextSubmit case final Object details) {
      rejectNextSubmit = null;
      throw HallFieldErrors(details, '');
    }
    if (launch.step < steps.length - 1) {
      step++;
      return HallSubmitOutcome.nextStep;
    }
    submitted = formData;
    return HallSubmitOutcome.done;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('样本里没有 ${invocation.memberName}');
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

/// 预约大厅：一处空间（研讨室那份真实详情），当天两格可约；约了要填申请表。
class _Reserve implements ReserveRepository {
  final booked = <List<ReserveSlot>>[];

  Map<String, dynamic> _d(String name) =>
      reserveObject(asJsonObject(File('test/fixtures/$name.json').readAsStringSync()));

  @override
  Future<List<ReserveResource>> resources({required int hallId, required DateTime date}) async => [
        ReserveResource.fromJson({
          'id': 285, 'name': '团体活动室-立德公寓207', 'capacity': 12, 'duty_depart_name': '',
          'json_address': {'campus_name': '中关村校区', 'build_name': '东南社区', 'detailed_address': '立德公寓207'},
        }, hallId),
      ];

  @override
  Future<ReserveResourceDetail> resource(int id) async => ReserveResourceDetail.fromJson(_d('reserve_resource_285'));

  @override
  Future<Map<DateTime, List<ReserveSlot>>> availability(
      {required int resourceId, required DateTime from, required DateTime to}) async {
    // 样本里的格子换到今天（第一天）。
    final day = '${from.year}-${'${from.month}'.padLeft(2, '0')}-${'${from.day}'.padLeft(2, '0')}';
    final cells = (_d('reserve_slots_285')['592'] as List).cast<Map<String, dynamic>>();
    return {from: [for (final c in cells) ReserveSlot.fromJson({...c, 'date': day})]};
  }

  @override
  Future<ReserveBooked> book(int resourceId, List<ReserveSlot> slots) async {
    booked.add(slots);
    return const ReserveNeedsApplication(777);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('样本里没有 ${invocation.memberName}');
}

class _Matters extends Plugin {
  @override
  String get id => 'test.matters';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) =>
      scope.after(hallMattersData, (list, _) => [for (final m in list) if (m.name != '在学证明') m]);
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
      builder: fillsHost,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('办事大厅：我的申请、通知消息、专题、按人群推荐、搜索', (tester) async {
    await _show(tester, const HallPage(), hall: _Hall());
    expect(find.text('我的申请'), findsOneWidget);
    expect(find.text('6 条未读'), findsOneWidget);
    expect(find.text('专题服务'), findsOneWidget);
    expect(find.text('出国（境）业务办理'), findsOneWidget);
    expect(find.text('在学证明'), findsOneWidget);
    expect(find.text('电子签章验伪'), findsNothing);
    // 目录八项，停用的预约大厅不算。
    expect(find.text('7 项'), findsOneWidget);

    await tester.tap(find.text('教工服务'));
    await tester.pumpAndSettle();
    expect(find.text('电子签章验伪'), findsOneWidget);
    expect(find.text('在学证明'), findsNothing);
    await tester.tap(find.text('便民服务'));
    await tester.pumpAndSettle();
    expect(find.text('暂无事项'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '请假');
    await tester.pumpAndSettle();
    expect(find.text('学生教学活动请假'), findsOneWidget);
    expect(find.text('出国（境）业务办理'), findsNothing);

    // 停用的预约大厅（标识 3）不列，只剩指向它的那项链接事项。
    await tester.enterText(find.byType(TextField), '成长空间');
    await tester.pump();
    expect(find.text('中关村校区学生社区成长空间预约'), findsOneWidget);
  });

  testWidgets('应用从目录里去掉的事项，推荐里也不列', (tester) async {
    await _show(tester, const HallPage(), hall: _Hall());
    final container = ProviderScope.containerOf(tester.element(find.byType(HallPage)));
    await container.read(pluginKernelProvider).install(_Matters());
    await tester.pumpAndSettle();
    expect(find.text('在学证明'), findsNothing);
    expect(find.text('6 项'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('专题：点了直接进专题页，按组列；目录里有的原生打开，没有的走网页', (tester) async {
    await _show(tester, const HallPage(), hall: _Hall());
    await tester.tap(find.text('出国（境）业务办理'));
    await tester.pumpAndSettle();
    expect(find.text('毕业生证明类业务办理'), findsOneWidget);
    expect(find.text('学生证明类业务办理'), findsOneWidget);
    // 「毕业生学历学位证明」不在样本目录里，行尾是 ↗。
    final graduate = find.ancestor(of: find.text('毕业生学历学位证明'), matching: find.byType(InkWell));
    expect(find.descendant(of: graduate, matching: find.byIcon(Icons.north_east_rounded)), findsOneWidget);

    await tester.tap(find.text('在读证明'));
    await tester.pumpAndSettle();
    expect(find.text('在学证明'), findsOneWidget);
    expect(find.text('办事指南'), findsOneWidget);
  });

  testWidgets('全部事项：「全部」按访问量列全目录，选分类只列该类', (tester) async {
    await _show(tester, const HallAllMattersPage(), hall: _Hall());
    expect(find.text('电子签章验伪'), findsOneWidget);
    expect(find.text('学生教学活动请假'), findsOneWidget);
    await tester.tap(find.text('IT服务'));
    await tester.pumpAndSettle();
    expect(find.text('电子签章验伪'), findsOneWidget);
    expect(find.text('学生教学活动请假'), findsNothing);
  });

  testWidgets('指向预约大厅的链接事项在应用内预约', (tester) async {
    final space = (await _Hall().matters()).firstWhere((m) => m.id == 660);
    await _show(tester, HallMatterPage(matter: space), hall: _Hall());
    final apply = find.ancestor(of: find.text('前往办理'), matching: find.byType(RucButton));
    expect(find.descendant(of: apply, matching: find.byIcon(Icons.north_east_rounded)), findsNothing);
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

  /// 打开第一个表单事项的原生办理页，读完须知。
  /// [remount] 翻转时，办理页外面换一层不同类型的组件，整页被重新挂载（安卓返回
  /// 手势的过渡动画也会这样）。
  Future<void> openApply(
    WidgetTester tester,
    _Hall hall, {
    bool notices = true,
    HallEngineSources? sources,
    ValueNotifier<bool>? remount,
    HallHistory? history,
    Map<String, Object?> prefill = const {},
  }) async {
    final matter = (await hall.matters()).whereType<HallFormMatter>().first;
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        hallRepositoryProvider.overrideWithValue(hall),
        preferencesProvider.overrideWithValue(_Prefs()),
        hallHistoryProvider.overrideWithValue(history ?? MemoryHallHistory()),
        hallEngineSourcesProvider.overrideWith((ref) async => sources ?? testEngineSources()),
        hallEngineStarterProvider.overrideWithValue(LocalHallEngine.start),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => ValueListenableBuilder<bool>(
                valueListenable: remount ?? ValueNotifier(false),
                builder: (_, wrapped, _) => wrapped
                    ? Padding(padding: EdgeInsets.zero, child: HallApplyPage(matter: matter))
                    : HallApplyPage(matter: matter, prefill: prefill),
              ),
            )),
            child: const Text('go'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    if (!notices) return;

    // 须知：倒计时 10 秒，勾选后才能继续。
    expect(find.text('社区成长空间预约和使用须知'), findsOneWidget);
    expect(find.text('10 秒后可继续'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.tap(find.text('阅读空间预约须知（我已确认，单选）'));
    await tester.pump();
    await tester.tap(find.text('继续填写'));
    await tester.pumpAndSettle();
  }

  testWidgets('原生办理：读须知、必填拦下、填好提交', (tester) async {
    final hall = _Hall();
    final history = MemoryHallHistory();
    await openApply(tester, hall, history: history);

    expect(hall.dataSourceRequests.map((r) => r.key), ['DataSource_83']);
    expect(find.text('团体活动室-某公寓101'), findsOneWidget);
    await tester.tap(find.text('正式提交'));
    await tester.pumpAndSettle();
    expect(find.text('请填写申请人1手机号'), findsOneWidget);
    expect(hall.submitted, isNull);

    // 可填的输入框按顺序：手机号、活动内容。
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.enterText(find.byType(TextField).at(0), '13800000000');
    await tester.enterText(find.byType(TextField).at(1), '某社团 节目排练 共十人参加');
    await tester.ensureVisible(find.text('确认'));
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('正式提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交').last);
    await tester.pumpAndSettle();

    final data = hall.submitted![1565]!;
    expect(data['Input_51'], '13800000000');
    expect(data['MultiInput_21'], '某社团 节目排练 共十人参加');
    expect(data['Radio_25'], {'name': '确认', 'value': '1'});
    expect(data.containsKey('User_54'), isFalse);
    // 数据源控件这里是「只读」权限，不保存，所以不提交；它填进的各栏照样提交。
    expect(data.containsKey('DataSource_83'), isFalse);
    expect(data['Input_78'], '团体活动室-某公寓101');
    expect(find.text('发起成功'), findsOneWidget);
    // 交上去的这份记下来，助手代填时「往次填写」从这里取；系统带出的不记。
    final matter = (await hall.matters()).whereType<HallFormMatter>().first;
    final recorded = (await history.of(matter.id)).single;
    expect(recorded.fields, containsPair('申请人1手机号', '13800000000'));
    expect(recorded.fields.values, isNot(contains('团体活动室-某公寓101')));
  });

  testWidgets('迷你应用预填：读完须知后填上认得的栏，不认得的跳过，仍由用户提交', (tester) async {
    final hall = _Hall();
    await openApply(tester, hall, prefill: {
      '申请人1手机号': '13900000000',
      '没有这一栏': 'x',
    });
    expect(find.text('13900000000'), findsOneWidget);
    expect(hall.submitted, isNull);
  });

  test('预填的值换成栏目存的样子', () {
    HallFormField field(FieldKind kind, {bool multiple = false}) =>
        HallFormField(key: 'k', kind: kind, label: 'l', access: FieldAccess.editable, multiple: multiple);
    const two = [FieldOption('是', '1'), FieldOption('否', '0')];
    expect(prefillValue(field(FieldKind.text), const [], 12), '12');
    expect(prefillValue(field(FieldKind.number), const [], '三'), isNull);
    expect(prefillValue(field(FieldKind.radio), two, '是'), {'name': '是', 'value': '1'});
    expect(prefillValue(field(FieldKind.checkbox), two, ['是', '否']), hasLength(2));
    expect(prefillValue(field(FieldKind.radio), two, '也许'), isNull);
    expect(prefillValue(field(FieldKind.radio), const [FieldOption('本人承诺', '1')], '本人承诺'), isNull);
    expect(prefillValue(field(FieldKind.date), const [], '2026-12-23 14:30'), DateTime(2026, 12, 23, 14, 30).toUtc().toIso8601String());
    expect(prefillValue(field(FieldKind.files), const [], 'a'), isNull);
  });

  testWidgets('数据源没取成：说明原因，提交换成重新加载，取到后才能提交', (tester) async {
    final hall = _Hall()..failNextDataSource = true;
    await openApply(tester, hall);
    expect(find.textContaining('有内容未能加载'), findsOneWidget);
    expect(find.text('正式提交'), findsNothing);

    await tester.tap(find.text('重新加载'));
    await tester.pumpAndSettle();
    expect(hall.dataSourceRequests, hasLength(2));
    expect(find.textContaining('有内容未能加载'), findsNothing);
    expect(find.text('正式提交'), findsOneWidget);
  });

  testWidgets('分步骤：先进入下一步，最后一步才确认提交；可退回上一步', (tester) async {
    final hall = _Hall()..steps = const ['选择办理类型', '填写申请表'];
    await openApply(tester, hall);
    expect(find.text('下一步'), findsOneWidget);
    expect(find.text('上一步'), findsNothing);

    await tester.enterText(find.byType(TextField).at(0), '13800000000');
    await tester.enterText(find.byType(TextField).at(1), '某社团 节目排练 共十人参加');
    await tester.scrollUntilVisible(find.text('确认'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    // 第二步：重取了发起数据，读须知后到了最后一步，不弹确认框。
    expect(hall.launches, 2);
    expect(hall.submitted, isNull);
    await tester.pump(const Duration(seconds: 10));
    await tester.tap(find.text('阅读空间预约须知（我已确认，单选）'));
    await tester.pump();
    await tester.tap(find.text('继续填写'));
    await tester.pumpAndSettle();
    expect(find.text('正式提交'), findsOneWidget);
    expect(find.text('上一步'), findsOneWidget);

    await tester.tap(find.text('上一步'));
    await tester.pumpAndSettle();
    expect(hall.backSubmitted, isTrue);
    expect(hall.step, 0);
    expect(hall.launches, 3);
  });

  testWidgets('起止时间：开始改到结束之后，结束跟着改成开始那天；结束早于开始不收', (tester) async {
    final hall = _Hall()
      ..synthetic = syntheticForm([
        {'key': 'Calendar_1', 'type': 'dCalendar', 'label': '开始', 'init': null, 'data': dateSettings(bind: 'Calendar_2', bindType: 'start')},
        {'key': 'Calendar_2', 'type': 'dCalendar', 'label': '结束', 'init': null, 'data': dateSettings(bind: 'Calendar_1', bindType: 'end')},
      ]);
    await openApply(tester, hall, notices: false);
    await tester.tap(find.text('请选择').at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10'));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    final next = DateTime(DateTime.now().year, DateTime.now().month + 1);
    String day(int d) => '${next.year}-${'${next.month}'.padLeft(2, '0')}-${'$d'.padLeft(2, '0')}';
    expect(find.text(day(10)), findsOneWidget);

    await tester.tap(find.text('请选择'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();
    await tester.tap(find.text('20'));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    // 开始晚于结束：结束改成开始那天。
    expect(find.text(day(20)), findsNWidgets(2));
  });

  testWidgets('只读的重复表：不能增删行、只读列不能改，可写的列照样能勾并提交', (tester) async {
    // 545「课程信息」：表是 front_readonly，行由数据源带出；「课程信息勾选」列
    // writable，网页上能勾。
    final definition = courseTableForm();
    final hall = _Hall()
      ..synthetic = definition
      ..syntheticPrefill = () => {
            'RepeatTable_1': [
              {'Input_1': '1', 'Input_2': '高等数学', 'Checkbox_3': []},
            ],
          };
    await openApply(tester, hall, notices: false);

    expect(find.text('高等数学'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('添加一行'), findsNothing);
    expect(find.byIcon(Icons.remove_circle_outline_rounded), findsNothing);

    await tester.tap(find.byIcon(Icons.check_box_outline_blank_rounded));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_box_rounded), findsOneWidget);
    await tester.tap(find.text('提交').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交').last);
    await tester.pumpAndSettle();

    final rows = hall.submitted![1]!['RepeatTable_1'] as List;
    expect(rows.single['Input_2'], '高等数学');
    // 选项名按各处一样去掉首尾空白（网页存的是原样的两个空格）。
    expect(rows.single['Checkbox_3'], [
      {'name': '', 'value': '1'},
    ]);
  });

  testWidgets('流水号被别人先用了：换成新号，已填的不动，再提交就带新号', (tester) async {
    var serial = 20261129001;
    final hall = _Hall()
      ..synthetic = syntheticForm([
        {'key': 'Serial_1', 'type': 'dSerial', 'label': '流水号', 'init': '', 'data': {'formater': '{date.Y}{date.m}{date.d}{No}'}},
        {'key': 'Input_2', 'type': 'dInput', 'label': '事由', 'init': '', 'data': {'value': '0'}},
      ])
      ..syntheticPrefill = (() => {'Serial_1': '${serial++}'})
      ..rejectNextSubmit = {
        '1': [
          {'type': 'serial', 'key': 'Serial_1'},
        ],
      };
    await openApply(tester, hall, notices: false);
    expect(find.text('20261129001'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '寄送材料');
    await tester.tap(find.text('提交').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交').last);
    await tester.pumpAndSettle();
    expect(find.text('流水号已被其他申请占用，已更换为新流水号。'), findsOneWidget);
    expect(find.text('20261129002'), findsOneWidget);
    expect(find.text('寄送材料'), findsOneWidget);

    await tester.tap(find.text('提交').last);
    await tester.pumpAndSettle();
    expect(hall.submitted![1]!['Serial_1'], '20261129002');
    expect(hall.submitted![1]!['Input_2'], '寄送材料');
  });

  testWidgets('规则引擎起不来：说明原因，给网页办理的入口', (tester) async {
    final good = testEngineSources();
    final hall = _Hall()..synthetic = syntheticForm([{'key': 'Input_1', 'type': 'dInput', 'init': '', 'data': {'value': '0'}}]);
    await openApply(
      tester,
      hall,
      notices: false,
      sources: HallEngineSources(moment: good.moment, pinyin: good.pinyin, engine: 'function ('),
    );
    expect(find.text('前往网页办理'), findsOneWidget);
    expect(find.text('提交'), findsNothing);
  });

  testWidgets('读完须知后按返回键：直接离开，不再弹须知', (tester) async {
    final hall = _Hall();
    await openApply(tester, hall);
    await tester.enterText(find.byType(TextField).at(0), '13800000000');
    await tester.pump();
    // 按系统返回键：离开办理页，回到上一页，不再弹须知。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('社区成长空间预约和使用须知'), findsNothing);
    expect(find.text('go'), findsOneWidget);
  });

  testWidgets('须知标题行的「取消」：不同意就离开办理页', (tester) async {
    await openApply(tester, _Hall(), notices: false);
    expect(find.text('社区成长空间预约和使用须知'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('社区成长空间预约和使用须知'), findsNothing);
    expect(find.text('go'), findsOneWidget);
  });

  testWidgets('页面被重新挂载：须知不再弹，已填的还在', (tester) async {
    final hall = _Hall();
    final remount = ValueNotifier(false);
    await openApply(tester, hall, remount: remount);
    await tester.enterText(find.byType(TextField).at(0), '13800000000');
    await tester.pump();
    remount.value = true;
    await tester.pumpAndSettle();
    expect(find.text('社区成长空间预约和使用须知'), findsNothing);
    expect(find.text('13800000000'), findsOneWidget);
  });

  testWidgets('预约大厅：读须知、选时段、预约；要填申请表的带着预约号进申请表并提交', (tester) async {
    final hall = _Hall();
    final reserve = _Reserve();
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      retry: (_, _) => null,
      overrides: [
        hallRepositoryProvider.overrideWithValue(hall),
        reserveRepositoryProvider.overrideWithValue(reserve),
        preferencesProvider.overrideWithValue(_Prefs()),
        hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
        hallEngineSourcesProvider.overrideWith((ref) async => testEngineSources()),
        hallEngineStarterProvider.overrideWithValue(LocalHallEngine.start),
      ],
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: const ReserveHallPage(hallId: 3, title: '学生社区成长空间预约'),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('东南社区'), findsOneWidget);
    await tester.tap(find.text('团体活动室-立德公寓207'));
    await tester.pumpAndSettle();

    // 须知：读完才能约。
    expect(find.text('预约须知'), findsOneWidget);
    await tester.tap(find.text('我已阅读'));
    await tester.pumpAndSettle();

    // 约满的格子点了不选。
    await tester.tap(find.text('10:00–11:00'));
    await tester.tap(find.text('08:00–09:00'));
    await tester.tap(find.text('09:00–10:00'));
    await tester.pump();
    await tester.tap(find.text('预约 2 个时段'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预约').last);
    await tester.pumpAndSettle();
    expect([for (final s in reserve.booked.single) s.label], ['08:00-09:00', '09:00-10:00']);

    // 进了研讨室申请表；读完须知后，数据源按预约号取。
    await tester.pump(const Duration(seconds: 10));
    await tester.tap(find.text('阅读空间预约须知（我已确认，单选）'));
    await tester.pump();
    await tester.tap(find.text('继续填写'));
    await tester.pumpAndSettle();
    expect(hall.dataSourceRequests.single.formFields()['params[id]'], '777');
    await tester.enterText(find.byType(TextField).at(0), '13800000000');
    await tester.enterText(find.byType(TextField).at(1), '某社团 节目排练 共十人参加');
    await tester.scrollUntilVisible(find.text('确认'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('正式提交'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提交').last);
    await tester.pumpAndSettle();
    expect(hall.submittedReserveId, 777);
  });

  testWidgets('应用能往每条申请里放东西', (tester) async {
    await installFills(tester);
    await _show(tester, const HallApplicationsPage(), hall: _Hall());
    await expectFills(tester, 'applications');
  });
}
