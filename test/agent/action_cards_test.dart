import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/intent_check.dart';
import 'package:rucgo/agent/hall_filling.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tools/hall_fill.dart' show submitIntent;
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/agent/actions.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/state/voice.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/hall/form.dart';
import 'package:rucgo/systems/hall/form_draft.dart';
import 'package:rucgo/systems/hall/hall.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/ui/assistant/action_cards.dart';
import 'package:rucgo/ui/assistant/assistant_page.dart';
import 'package:rucgo/ui/assistant/assistant_settings_page.dart';
import 'package:rucgo/ui/assistant/authorization_page.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';

import '../voice/fake_voice.dart';
import '../support/hall_engine.dart';
import '../support/hall_forms.dart';
import 'fake_data.dart';
import 'scripted_model.dart';
import '../support/reminders.dart';
import 'package:rucgo/state/dependencies.dart';

class _Fixed extends AssistantConfigNotifier {
  @override
  Future<AssistantConfig> build() async => const AssistantConfig(
        provider: LlmProvider.deepseek,
        llm: LlmConfig(baseUrl: 'https://api.deepseek.com', apiKey: 'sk-test', model: 'deepseek-flash'),
      );

  @override
  Future<void> save(AssistantConfig config) async => state = AsyncData(config);
}

Future<void> _show(
  WidgetTester tester,
  Widget page, {
  required FakeData data,
  ScriptedModel? model,
  FixedAuthSettings? auth,
  CheckModel? check,
  HallHistory? history,
}) async {
  tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    retry: (_, _) => null,
    overrides: [
      chatStoreProvider.overrideWithValue(_JsonChatStore()),
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      authLogProvider.overrideWithValue(MemoryAuthLog()),
      hallHistoryProvider.overrideWithValue(history ?? MemoryHallHistory()),
      taskStoreProvider.overrideWithValue(MemoryTaskStore()),
      authSettingsProvider.overrideWith(() => auth ?? FixedAuthSettings()),
      checkModelFactoryProvider.overrideWithValue((_) => check ?? const NoCheckModel()),
      assistantConfigProvider.overrideWith(_Fixed.new),
      voiceConfigProvider.overrideWith(() => FixedVoiceConfig(sameAsChat)),
      assistantDataProvider.overrideWithValue((_) => data),
      siteDirectoryProvider.overrideWith((ref) async => testDirectory),
      if (model != null) chatModelFactoryProvider.overrideWithValue((_) => model),
      modelListProvider.overrideWithValue((_) async => throw const LlmError('offline')),
    ],
    child: MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: page,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// 对话记录照文件里那样过一遍 JSON：重开时读到的是存下来的样子，不是内存里的对象。
class _JsonChatStore extends MemoryChatStore {
  @override
  Future<void> append(String id, TaskLogEntry entry) =>
      super.append(id, TaskLogEntry.fromJson(jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>));
}

/// 把开着的这段对话从对话记录里重新打开，返回重开后各问的卡。卡片照记录重建，
/// 画得出来、不报错。
Future<List<AssistantCard>> _reopen(WidgetTester tester) async {
  final container = ProviderScope.containerOf(tester.element(find.byType(AssistantPage)));
  final notifier = container.read(assistantChatProvider.notifier);
  final id = notifier.conversation!;
  notifier.reset();
  await tester.pump();
  return _reopenId(tester, id);
}

Future<List<AssistantCard>> _reopenId(WidgetTester tester, String id) async {
  final container = ProviderScope.containerOf(tester.element(find.byType(AssistantPage)));
  await container.read(assistantChatProvider.notifier).openChat(id, l10n: lookupL10n(const Locale('zh')), mainCampus: '中关村');
  await _settle(tester, 5);
  expect(tester.takeException(), isNull);
  return [
    for (final t in container.read(assistantChatProvider).turns)
      if (t is ReplyTurn) ...t.cards,
  ];
}

Future<void> _settle(WidgetTester tester, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _ask(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.testTextInput.receiveAction(TextInputAction.send);
  await _settle(tester);
}

final _nav = TodayNav(openCard: () {}, openTimetable: () {});

final _venue = Venue(site: librarySite, id: 'v', name: '图书馆', floors: 4, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), order: 0, campusId: '');
final _type = RoomType(venue: _venue, id: 't', name: '研讨间', order: 0);

Room _room(DateTime day) => Room(
      type: _type,
      id: 'r1',
      name: 'B301',
      address: '二层',
      floor: '2',
      capacity: 6,
      policy: const BookPolicy(minDuration: Duration(minutes: 30), maxDuration: Duration(hours: 4), minUsers: 1, maxUsers: 6, openDays: 3),
      availability: DayAvailability(date: day, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), slice: const Duration(minutes: 30), blocked: const []),
    );

void main() {
  // 用明天：工具按真实的今天判断日子有没有过去。
  final now = DateTime.now();
  final day = DateTime(now.year, now.month, now.day + 1);
  final date = '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';

  testWidgets('预约卡：约下后能撤销，撤销后变灰、过程里多一步，下一问告诉模型', (tester) async {
    final cancelled = <String>[];
    var records = <Reservation>[];
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      reservationList: () async => records,
      catalog: () async => SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [_venue])], failures: const {}),
      onRoomTypes: (_) async => [_type],
      onOpenDates: (_) async => [day.subtract(const Duration(days: 1)), day],
      onRooms: (_, d) async => [_room(d)],
      resources: () async => const [],
      orders: () async => const [],
      onSchedule: (_, _) async => const [],
      onUseTypes: (_) async => const [UseType(id: 'u1', name: '学习讨论', order: 0)],
      onExtraFields: (_) async => const [],
      onRoomForm: (_) async => (useTypes: const [UseType(id: 'u1', name: '学习讨论', order: 0)], extraFields: const <ExtraField>[]),
      onBookRoom: (room, d, from, to, _, _, _) async {
        records = [Reservation(site: librarySite, id: 'n1', roomName: room.name, date: d, from: from, to: to, status: 0, statusText: '', signText: '')];
      },
      onCancelReservation: (r) async => cancelled.add(r.id),
    );
    final model = ScriptedModel([
      [calls([('c1', 'space_search', {'date': date, 'from': '14:00', 'to': '16:00', 'kind': '研讨'})])],
      [calls([('c2', 'space_book', {'space': 'sp_1', 'date': date, 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'})])],
      [const TextDelta('已约下图书馆 B301。'), done],
      [const TextDelta('好的。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '明天下午两点约个研讨间');
    expect(find.text('14:00–15:00'), findsOneWidget);
    expect(find.text('图书馆 · B301 · 1 人'), findsOneWidget);
    expect(find.text('已预约'), findsOneWidget);

    // 卡片上有用途一行，取下单时选的那个。
    expect(find.text('用途'), findsOneWidget);
    expect(find.text('学习讨论'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await _settle(tester, 5);
    expect(cancelled, ['n1']);
    expect(find.text('已撤销，该时段已释放'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
    // 展开过程行，最后一步是撤销预约。
    await tester.tap(find.textContaining('预约B301'));
    await _settle(tester, 5);
    expect(find.text('撤销预约'), findsOneWidget);

    await _ask(tester, '谢谢');
    expect(model.requests.last.last.content, contains('<app_events>\n- 用户在卡片上按了「撤销」'));
    expect(model.requests.last.last.content, endsWith('<user_message>\n谢谢\n</user_message>'));
    expect(find.text('谢谢'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 重开：撤销过的仍是撤销后的样子。
    final cards = await _reopen(tester);
    expect((cards.single as ActionResultCard).result.state, ActionResultState.undone);
    expect(find.text('已撤销，该时段已释放'), findsOneWidget);
  });

  FakeData bookingData(List<String> booked) {
    var records = <Reservation>[];
    return FakeData(
      level: () async => StudyLevel.undergraduate,
      reservationList: () async => records,
      catalog: () async => SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [_venue])], failures: const {}),
      onRoomTypes: (_) async => [_type],
      onOpenDates: (_) async => [day.subtract(const Duration(days: 1)), day],
      onRooms: (_, d) async => [_room(d)],
      resources: () async => const [],
      orders: () async => const [],
      onSchedule: (_, _) async => const [],
      onUseTypes: (_) async => const [UseType(id: 'u1', name: '学习讨论', order: 0)],
      onExtraFields: (_) async => const [],
      onRoomForm: (_) async => (useTypes: const [UseType(id: 'u1', name: '学习讨论', order: 0)], extraFields: const <ExtraField>[]),
      onBookRoom: (room, d, from, to, _, _, _) async {
        booked.add('${room.name} ${from.inHours}-${to.inHours}');
        records = [Reservation(site: librarySite, id: 'n1', roomName: room.name, date: d, from: from, to: to, status: 0, statusText: '', signText: '')];
      },
    );
  }

  testWidgets('待确认卡片：每次确认时预约放在卡片上，勾「始终允许」再按「预约」，约下并记一条规则', (tester) async {
    final booked = <String>[];
    final auth = FixedAuthSettings(const AuthSettings(mode: AuthMode.ask));
    final model = ScriptedModel([
      [calls([('c1', 'space_search', {'date': date, 'from': '14:00', 'to': '16:00', 'kind': '研讨'})])],
      [calls([('c2', 'space_book', {'space': 'sp_1', 'date': date, 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'})])],
      [const TextDelta('已放在下方，确认后预约。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: bookingData(booked), model: model, auth: auth);
    await _ask(tester, '明天下午两点约个研讨间');
    expect(find.text('待确认'), findsOneWidget);
    expect(find.text('14:00–15:00'), findsOneWidget);
    expect(find.text('用途：学习讨论'), findsOneWidget);
    expect(find.text('始终允许预约图书馆研讨间'), findsOneWidget);
    expect(find.text('可在授权设置中移除'), findsOneWidget);
    expect(find.text('暂不预约'), findsOneWidget);
    expect(booked, isEmpty);
    // 按办理方式放到卡片上，不是拦下：过程行不出警示。
    expect(find.textContaining('未通过核对'), findsNothing);

    await tester.tap(find.text('始终允许预约图书馆研讨间'));
    await _settle(tester, 3);
    await tester.ensureVisible(find.text('预约'));
    await tester.tap(find.text('预约'));
    await _settle(tester, 5);
    expect(booked, ['B301 14-15']);
    expect(find.text('已预约'), findsOneWidget);
    expect(find.text('待确认'), findsNothing);
    final rules = (await auth.future).rules;
    expect(rules.single.scope.place, '图书馆');
    expect(rules.single.scope.subject, '研讨间');
    expect(tester.takeException(), isNull);

    // 重开：按「预约」后约下的那一单，还能撤销。
    final cards = await _reopen(tester);
    expect((cards.single as ActionResultCard).result.canUndo, isTrue);
    expect(find.text('撤销'), findsOneWidget);
  });

  testWidgets('自动模式：核对只看用户的话；没通过时不约，过程行以警示色写原因，理由退回给模型', (tester) async {
    final booked = <String>[];
    final check = ScriptedCheckModel(['否', '理由：用户说两点开始，这一步是三点开始\n改法：改成 14:00 开始\n结论：否']);
    final model = ScriptedModel([
      [calls([('c1', 'space_search', {'date': date, 'from': '14:00', 'to': '16:00', 'kind': '研讨'})])],
      [const TextDelta('我先约三点的。'), calls([('c2', 'space_book', {'space': 'sp_1', 'date': date, 'from': '15:00', 'to': '16:00', 'purpose': '学习讨论'})])],
      [const TextDelta('三点的没有约，要改成两点吗？'), done],
    ]);
    await _show(
      tester,
      AssistantPage(nav: _nav),
      data: bookingData(booked),
      model: model,
      auth: FixedAuthSettings(const AuthSettings()),
      check: check,
    );
    await _ask(tester, '明天下午两点约个研讨间');
    expect(booked, isEmpty);
    final request = check.requests.first.last.content;
    expect(request, contains('明天下午两点约个研讨间'));
    expect(request, isNot(contains('我先约三点的')));
    expect(request, contains('15:00-16:00'));
    expect(model.requests.last[model.requests.last.length - 1].content, contains('用户说两点开始，这一步是三点开始'));

    await tester.tap(find.textContaining('预约B301'));
    await _settle(tester, 5);
    expect(find.text('未通过核对：用户说两点开始，这一步是三点开始'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('组件：课和刚约的研讨室排在同一条时间线上；同一时段还可预约的点「换成这间」就换', (tester) async {
    var records = <Reservation>[];
    final booked = <String>[];
    final cancelled = <String>[];
    Room b307(DateTime d) => Room(
          type: _type,
          id: 'r2',
          name: 'B307',
          address: '三层',
          floor: '3',
          capacity: 6,
          policy: const BookPolicy(minDuration: Duration(minutes: 30), maxDuration: Duration(hours: 4), minUsers: 1, maxUsers: 6, openDays: 3),
          availability: DayAvailability(date: d, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), slice: const Duration(minutes: 30), blocked: const []),
        );
    const useTypes = [UseType(id: 'u1', name: '学习讨论', order: 0)];
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      reservationList: () async => records,
      catalog: () async => SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [_venue])], failures: const {}),
      onRoomTypes: (_) async => [_type],
      onOpenDates: (_) async => [day.subtract(const Duration(days: 1)), day],
      onRooms: (_, d) async => [_room(d), b307(d)],
      resources: () async => const [],
      orders: () async => const [],
      examList: () async => const [],
      onSchedule: (from, _) async => [
        ScheduleDay(day: day, events: [
          ScheduleEvent(title: '高级计算机网络', location: '公教二 2203', note: '', category: '课表', categoryId: -2,
              from: day.add(const Duration(hours: 8)), to: day.add(const Duration(hours: 9, minutes: 35))),
        ]),
      ],
      onUseTypes: (_) async => useTypes,
      onExtraFields: (_) async => const [],
      onRoomForm: (_) async => (useTypes: useTypes, extraFields: const <ExtraField>[]),
      onBookRoom: (room, d, from, to, _, _, _) async {
        booked.add(room.name);
        records = [...records, Reservation(site: librarySite, id: 'n${booked.length}', roomName: room.name, date: d, from: from, to: to, status: 0, statusText: '', signText: '')];
      },
      onCancelReservation: (r) async {
        cancelled.add(r.id);
        records = [for (final x in records) if (x.id != r.id) x];
      },
    );
    final model = ScriptedModel([
      [calls([('c1', 'day_overview', {'date': date}), ('c2', 'space_search', {'date': date, 'from': '14:00', 'to': '18:00', 'kind': '研讨'})])],
      [calls([('c3', 'space_book', {'space': 'sp_1', 'date': date, 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'})])],
      [const TextDelta('明天有 **1 节课**。研讨室约在下午：\n<timeline title="明天" refs="c_1 bk_1"/>\n<list title="同一时段还可预约" refs="sp_2 sp_9"/>'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '明天有什么安排，下午顺便约个研讨室');
    await _settle(tester, 10);

    expect(find.text('明天'), findsOneWidget);
    expect(find.text('高级计算机网络'), findsOneWidget);
    expect(find.text('图书馆 · B301'), findsOneWidget);
    expect(find.text('到 15:00 · 学习讨论'), findsOneWidget);
    expect(find.text('同一时段还可预约'), findsOneWidget);
    // 时间线从第一个圆点画到最后一个圆点，两项之间首尾相接。
    final line = [
      for (final e in find.byType(ColoredBox).evaluate())
        if (e.size!.width == 1.5) tester.getRect(find.byWidget(e.widget)),
    ]..sort((a, b) => a.top.compareTo(b.top));
    expect(line, hasLength(2));
    expect(line[1].top, line[0].bottom);
    // 组件代替了结果卡：大号时段的预约卡不再另放一张。
    expect(find.text('14:00–15:00'), findsNothing);
    expect(find.textContaining('<'), findsNothing);

    await tester.tap(find.text('换成这间'));
    await _settle(tester, 10);
    expect(booked, ['B301', 'B307']);
    expect(cancelled, ['n1']);
    expect(find.text('图书馆 · B307'), findsOneWidget);
    expect(find.text('图书馆 · B301'), findsNothing);
    expect(find.text('换成这间'), findsNothing);
    // 唯一的候选换过了，整张「同一时段还可预约」收起。
    expect(find.text('同一时段还可预约'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('组件：带操作的预约模型没摆进去，接在回答最后', (tester) async {
    var records = <Reservation>[];
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      reservationList: () async => records,
      catalog: () async => SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [_venue])], failures: const {}),
      onRoomTypes: (_) async => [_type],
      onOpenDates: (_) async => [day.subtract(const Duration(days: 1)), day],
      onRooms: (_, d) async => [_room(d)],
      resources: () async => const [],
      orders: () async => const [],
      onSchedule: (_, _) async => const [],
      onUseTypes: (_) async => const [UseType(id: 'u1', name: '学习讨论', order: 0)],
      onExtraFields: (_) async => const [],
      onRoomForm: (_) async => (useTypes: const [UseType(id: 'u1', name: '学习讨论', order: 0)], extraFields: const <ExtraField>[]),
      onBookRoom: (room, d, from, to, _, _, _) async {
        records = [Reservation(site: librarySite, id: 'n1', roomName: room.name, date: d, from: from, to: to, status: 0, statusText: '', signText: '')];
      },
    );
    final model = ScriptedModel([
      [calls([('c1', 'space_search', {'date': date, 'from': '14:00', 'to': '16:00'})])],
      [calls([('c2', 'space_book', {'space': 'sp_1', 'date': date, 'from': '14:00', 'to': '15:00', 'purpose': '学习讨论'})])],
      [const TextDelta('约好了。还查到这些：\n<list refs="sp_1"/>'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '明天下午约个研讨间');
    await _settle(tester, 10);
    expect(find.text('约好了。还查到这些：'), findsOneWidget);
    // 预约没被摆进组件，接在最后，照原来的预约卡画（能撤销、能改用途）。
    expect(find.text('14:00–15:00'), findsOneWidget);
    expect(find.text('用途'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('申请卡：缺的栏点开补填，补齐后才能提交；提交后换成「已提交，等待审核」', (tester) async {
    const matter = HallFormMatter(id: 354, name: '户籍材料扫描件线上办理申请', departments: ['保卫处'], views: 10, guide: '', pcOnly: false);
    Map<int, Map<String, Object?>>? sent;
    var listed = 0;
    final launch = HallLaunch(
      appId: 354,
      name: matter.name,
      forms: [
        HallLaunchForm(
          form: parseHallForm(syntheticForm([
            {'key': 'User_1', 'type': 'dUser', 'label': '姓名', 'init': '', 'data': {}},
            {'key': 'Input_1', 'type': 'dInput', 'label': '联系电话', 'init': '', 'required': true, 'data': {'value': '0'}},
            {
              'key': 'Radio_1', 'type': 'dRadio', 'label': '个人户口类型', 'init': [], 'required': true,
              'data': {'options': [{'name': '集体户', 'value': '1'}, {'name': '家庭户', 'value': '2'}]},
            },
          ]), const {'User_1': 'front_readonly'}),
          prefill: const {'User_1': '张三'},
        ),
      ],
      submitText: '',
      successText: '',
      departId: 1,
      entry: matter.entry,
    );
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      matters: () async => const [matter],
      onHallLaunch: (_) async => launch,
      onHallDraft: (l) async => HallDraft.start(
        await LocalHallEngine.start(testEngineSources()),
        [for (final f in l.forms) f.form as HallForm],
        {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
        appId: l.appId,
      ),
      applications: () async => listed++ == 0
          ? const []
          : [
              HallApplication(instId: 9001, appId: 354, name: matter.name, status: 0, statusText: '', node: null, created: DateTime(2026), finished: null, viewPage: Uri.parse('https://service.ruc.edu.cn/'), thirdParty: false),
            ],
      onHallSubmit: (_, payload) async {
        sent = payload;
        return HallSubmitOutcome.done;
      },
    );
    final model = ScriptedModel([
      [calls([('c1', 'hall_search', {'query': '户籍材料扫描件'})])],
      [calls([('c2', 'hall_fill', {'matter': 'm_1', 'fields': {'联系电话': '13800000000'}})])],
      [const TextDelta('已填好联系电话，户口类型请在卡片上选。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '帮我申请户籍材料扫描件');
    expect(find.text('将以你的名义提交至保卫处'), findsOneWidget);
    // 代填后提交还没用真实账号走通过：卡片标题旁标「测试中」。
    expect(find.text('测试中'), findsOneWidget);
    expect(find.text('户籍材料扫描件线上办理申请'), findsOneWidget);
    // 卡片只是摘要：姓名这类个人信息只在全表里列。
    expect(find.text('张三'), findsNothing);
    expect(find.text('13800000000'), findsOneWidget);
    expect(find.text('未填写'), findsOneWidget);
    expect(find.text('待补充'), findsOneWidget);
    final submit = find.widgetWithText(InkWell, '提交申请');
    expect(tester.widget<InkWell>(submit.first).onTap, isNull);

    // 点任一行打开全表；缺的栏在全表里点开补填。
    await tester.tap(find.text('未填写'));
    await _settle(tester, 5);
    expect(find.text('基本信息'), findsOneWidget);
    expect(find.text('张三'), findsOneWidget);
    expect(find.text('必填'), findsOneWidget);
    await tester.tap(find.text('个人户口类型').last);
    await _settle(tester, 5);
    // 只能选一项的点了就填上、关掉。
    await tester.tap(find.text('家庭户'));
    await _settle(tester, 5);
    // 全表与卡片各一处。
    expect(find.text('家庭户'), findsNWidgets(2));
    await tester.tap(find.text('完成'));
    await _settle(tester, 5);
    expect(find.text('家庭户'), findsOneWidget);
    expect(find.text('待补充'), findsNothing);

    await tester.tap(find.text('提交申请'));
    await _settle(tester, 5);
    expect(sent![1]!['Radio_1'], {'name': '家庭户', 'value': '2'});
    expect(find.text('已提交，等待保卫处审核'), findsOneWidget);
    await tester.tap(find.textContaining('填写「户籍材料扫描件线上办理申请」'));
    await _settle(tester, 5);
    expect(find.text('提交申请'), findsOneWidget);
    // 时间线里只写「提交申请」，不写流程号。
    expect(find.textContaining('9001'), findsNothing);
    expect(tester.takeException(), isNull);

    // 重开：交过的只显示结果。
    final cards = await _reopen(tester);
    expect((cards.single as ActionResultCard).result.kind, ActionKind.applicationSubmit);
  });

  testWidgets('重开：各种办过的结果（含撤销过的）与各工具的待确认卡都画得出来', (tester) async {
    const tools = [
      'space_book', 'booking_cancel', 'hall_fill', 'hall_submit', 'activity_join', 'visitor_book', //
      'card_loss', 'evaluation_fill', 'evaluation_submit', 'task_create', 'task_cancel', 'app_parcels_markPicked',
      'amap_maps_x',
    ];
    final cards = <CardSnapshot>[
      for (final kind in ActionKind.values)
        for (final undone in [false, true])
          (record: DoneRecord(title: kind.name, lines: const [], action: kind.name), outcome: undone ? CardOutcome.undone : null),
      for (final tool in tools)
        for (final outcome in [null, CardOutcome.declined, CardOutcome.done])
          (record: ConfirmRecord(tool: tool, intent: tool, title: tool, lines: const []), outcome: outcome),
    ];
    // 取消预约、删任务、交评教、调用外部服务和应用的动作没有撤销这一步，不会有撤销过的。
    cards.removeWhere((c) =>
        c.outcome == CardOutcome.undone &&
        {
          ActionKind.bookingCancel.name,
          ActionKind.taskCancel.name,
          ActionKind.evaluationSubmit.name,
          ActionKind.externalTool.name,
          ActionKind.appAction.name,
        }.contains((c.record as DoneRecord).action));
    await _show(tester, AssistantPage(nav: _nav), data: FakeData(level: () async => StudyLevel.undergraduate));
    final container = ProviderScope.containerOf(tester.element(find.byType(AssistantPage)));
    await container.read(chatStoreProvider).append(
          'x',
          ChatTurnEntry(DateTime(2026, 12, 1, 9), question: '办几件事', answer: '好。', steps: const [], cards: cards, status: ChatTurnStatus.done),
        );
    final rebuilt = await _reopenId(tester, 'x');
    expect(rebuilt, hasLength(cards.length));
    for (final card in rebuilt) {
      await tester.ensureVisible(find.byWidgetPredicate((w) => switch (w) {
            ActionResultView(card: final AssistantCard c) || TaskConfirmView(card: final AssistantCard c) => identical(c, card),
            _ => false,
          }));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('重开：从预约转来、没交的申请表带着那一单重新打开，照记下的填回去，仍可提交', (tester) async {
    const matter = HallFormMatter(id: 543, name: '一站式学生社区空间预约申请表', departments: ['学生处'], views: 0, guide: '', pcOnly: false);
    final form = parseHallForm(form1565WithRowLimits(), form1565Launch) as HallForm;
    String label(String key) => form.blocks.whereType<HallFormField>().singleWhere((f) => f.key == key).label!;
    final repeat = form.blocks.whereType<FormRepeat>().single;
    String column(String key) => repeat.columns.singleWhere((c) => c.key == key).label!;
    final phone = label('Input_51');
    Map<int, Map<String, Object?>>? sent;
    final launch = HallLaunch(
      appId: 543,
      name: matter.name,
      forms: [HallLaunchForm(form: form, prefill: const {'User_30': '某某'})],
      submitText: '',
      successText: '',
      departId: 1,
      entry: Uri.parse('https://service.ruc.edu.cn/v2/matter/m_start?id=543'),
      reserveId: 42,
    );
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      onHallLaunch: (_) async => launch,
      onHallDraft: (l) async => HallDraft.start(
        await LocalHallEngine.start(testEngineSources()),
        [form],
        {form.id: l.forms.single.prefill},
        appId: l.appId,
        env: const {'reserve_id': '42'},
      ),
      onHallDataSource: (_, _) async => {
        'e': 0,
        'm': '操作成功',
        'd': {'list': {'name': '立德公寓 310', 'json_address': '立德公寓', 'time': '2026-12-11 19:00-21:00'}},
      },
      applications: () async => const [],
      onHallSubmit: (_, payload) async {
        sent = payload;
        return HallSubmitOutcome.done;
      },
    );
    await _show(tester, AssistantPage(nav: _nav), data: data);
    final container = ProviderScope.containerOf(tester.element(find.byType(AssistantPage)));
    await container.read(chatStoreProvider).append(
          'x',
          ChatTurnEntry(
            DateTime(2026, 12, 1, 9),
            question: '约立德的社区空间',
            answer: '已占下，请在申请表上补全后提交。',
            steps: const [],
            cards: [
              (
                record: ApplicationRecord(matterId: 543, matter: matter.name, appointmentId: 42, form: {
                  phone: '13800000000',
                  label('MultiInput_21'): '社团会议 例会 共五人参加',
                  repeat.label!: [
                    {column('Input_70'): '王悦', column('Input_71'): '2023000011', column('Input_75'): '法学院'},
                    {column('Input_70'): '陈一凡', column('Input_71'): '2023000012', column('Input_75'): '信息学院'},
                    {column('Input_70'): '李明', column('Input_71'): '2023000013', column('Input_75'): '经济学院'},
                    {column('Input_70'): '赵琪', column('Input_71'): '2023000014', column('Input_75'): '新闻学院'},
                  ],
                }),
                outcome: null,
              ),
            ],
            status: ChatTurnStatus.done,
          ),
        );
    await container.read(assistantChatProvider.notifier).openChat('x', l10n: lookupL10n(const Locale('zh')), mainCampus: '中关村');
    await _settle(tester, 5);
    expect(data.launchReserveIds, [42]);
    final turn = container.read(assistantChatProvider).turns.last as ReplyTurn;
    expect(turn.cards.single, isA<HallFillCard>());
    expect(find.text('13800000000'), findsOneWidget);

    // 还没问就交：办成的一步记进对话记录，那一问的卡重记成交过的。
    await tester.ensureVisible(find.text('提交申请'));
    await tester.tap(find.text('提交申请'));
    await _settle(tester, 5);
    expect(sent, isNotNull);
    final log = await container.read(chatStoreProvider).log('x');
    expect(log.whereType<TaskDoneEntry>(), hasLength(1));
    expect((log.last as ChatCardsEntry).cards.single.record, isA<DoneRecord>());
    expect(tester.takeException(), isNull);
  });

  testWidgets('申请卡：附件给一个文件位，写明格式与大小；必选的没选时按钮置灰、写明还缺哪份；按提交才上传', (tester) async {
    const matter = HallFormMatter(id: 346, name: '就业协议用印申请', departments: ['就业指导中心'], views: 10, guide: '', pcOnly: false);
    Map<int, Map<String, Object?>>? sent;
    final uploads = <String>[];
    final launch = HallLaunch(
      appId: 346,
      name: matter.name,
      forms: [
        HallLaunchForm(
          form: parseHallForm(syntheticForm([
            {'key': 'Input_1', 'type': 'dInput', 'label': '联系电话', 'init': '', 'required': true, 'data': {'value': '0'}},
            {
              'key': 'File_1', 'type': 'dFile', 'label': '签章文件', 'init': [], 'required': true,
              'data': {'maxNum': '1', 'MBlimit': '10', 'limitALL': ['jpg', 'png', 'doc', 'docx', 'pdf', 'zip']},
            },
          ]), const {}),
          prefill: const {},
        ),
      ],
      submitText: '',
      successText: '',
      departId: 1,
      entry: matter.entry,
    );
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      matters: () async => const [matter],
      onHallLaunch: (_) async => launch,
      onHallDraft: (l) async => HallDraft.start(
        await LocalHallEngine.start(testEngineSources()),
        [for (final f in l.forms) f.form as HallForm],
        {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
        appId: l.appId,
      ),
      applications: () async => const [],
      onHallUpload: (path, name) async {
        uploads.add(path);
        return {'name': name, 'url': 'https://service.ruc.edu.cn/site/attach/auth-download?file_id=7', 'id': 7};
      },
      onHallSubmit: (_, payload) async {
        sent = payload;
        return HallSubmitOutcome.done;
      },
    );
    final model = ScriptedModel([
      [calls([('c1', 'hall_search', {'query': '就业协议用印'})])],
      [calls([('c2', 'hall_fill', {'matter': 'm_1', 'fields': {'联系电话': '13800000000'}})])],
      [const TextDelta('联系电话已填好，请在卡片上选择盖章用的协议文件。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '帮我申请就业协议用印');
    // 卡片上「待补充」写缺哪份；文件位在全表里。
    expect(find.text('待补充'), findsOneWidget);
    expect(find.text('签章文件'), findsOneWidget);
    expect(find.text('选择文件'), findsNothing);
    final submit = find.widgetWithText(InkWell, '提交申请');
    expect(tester.widget<InkWell>(submit.first).onTap, isNull);

    await tester.tap(find.text('待补充'));
    await _settle(tester, 5);
    expect(find.text('附件'), findsOneWidget);
    expect(find.text('图片、Word、PDF、压缩包 · 单个不超过 10 MB · 最多 1 个'), findsOneWidget);
    expect(find.text('选择文件'), findsOneWidget);
    final filling = tester.widget<HallFillView>(find.byType(HallFillView)).card.filling;
    filling.pick(filling.attachments.single, HallPickedFile(path: '/x/三方协议.pdf', name: '三方协议.pdf', size: 2048));
    await _settle(tester, 3);
    expect(find.text('三方协议.pdf'), findsOneWidget);
    // 只能传一个：选够了不再给「再选一个」。
    expect(find.text('再选一个'), findsNothing);
    await tester.tap(find.text('完成'));
    await _settle(tester, 5);
    expect(find.text('待补充'), findsNothing);
    expect(uploads, isEmpty);

    await tester.tap(find.text('提交申请'));
    await _settle(tester, 5);
    expect(uploads, ['/x/三方协议.pdf']);
    expect(sent![1]!['File_1'], [
      {'name': '三方协议.pdf', 'url': 'https://service.ruc.edu.cn/site/attach/auth-download?file_id=7', 'id': 7},
    ]);
    expect(find.text('已提交，等待就业指导中心审核'), findsOneWidget);
    expect(find.byTooltip('移除'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('申请卡：分两步的第一步没有提交按钮；推进后列出第一步选了什么，再在第二步提交', (tester) async {
    const matter = HallFormMatter(id: 394, name: '校级学生组织服务经历证明', departments: ['校团委'], views: 10, guide: '', pcOnly: false);
    var step = 0;
    HallLaunch at(int s) => HallLaunch(
          appId: 394,
          name: matter.name,
          forms: [
            HallLaunchForm(
              form: s == 0
                  ? parseHallForm(syntheticForm([
                      {
                        'key': 'Radio_5', 'type': 'dRadio', 'label': '选择学生组织', 'init': [], 'required': true,
                        'data': {'options': [{'name': '校团委', 'value': '1'}, {'name': '党委学生工作部（处）', 'value': '2'}]},
                      },
                    ], id: 1521), const {'Radio_5': 'require'})
                  : parseHallForm(syntheticForm([
                      {'key': 'Input_70', 'type': 'dInput', 'label': '联系电话', 'init': '', 'required': true, 'data': {'value': '0'}},
                    ], id: 1494), const {'Input_70': 'require'}),
              prefill: const {},
            ),
          ],
          submitText: '',
          successText: '',
          departId: 1,
          entry: matter.entry,
          stepNames: const ['选择学生组织', '填写申请'],
          step: s,
        );
    Map<int, Map<String, Object?>>? sent;
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      matters: () async => const [matter],
      onHallLaunch: (_) async => at(step),
      onHallDraft: (l) async => HallDraft.start(
        await LocalHallEngine.start(testEngineSources()),
        [for (final f in l.forms) f.form as HallForm],
        {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
        appId: l.appId,
      ),
      applications: () async => const [],
      onHallSubmit: (_, payload) async {
        if (step == 0) {
          step = 1;
          return HallSubmitOutcome.nextStep;
        }
        sent = payload;
        return HallSubmitOutcome.done;
      },
    );
    final model = ScriptedModel([
      [calls([('c1', 'hall_search', {'query': '服务经历证明'})])],
      [calls([('c2', 'hall_fill', {'matter': 'm_1'})])],
      [const TextDelta('第一步要选学生组织，你是在校团委还是学工部下属的组织？'), done],
      [calls([('c3', 'hall_fill', {'matter': 'm_1', 'fields': {'选择学生组织': '校团委'}, 'step': 'next', 'rows': {}})])],
      [calls([('c4', 'hall_fill', {'matter': 'm_1', 'fields': {'联系电话': '13800000000'}})])],
      [const TextDelta('第一步选了校团委，第二步已填好，请核对后提交。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '帮我开校级学生组织服务经历证明');
    expect(find.text('第 1 步，共 2 步 · 选择学生组织'), findsOneWidget);
    expect(find.text('提交申请'), findsNothing);

    await _ask(tester, '校团委的，电话 13800000000');
    expect(find.text('第 2 步，共 2 步 · 填写申请'), findsOneWidget);
    // 第一步选了什么列在卡上（另一处「校团委」是审核部门）。
    expect(find.descendant(of: find.widgetWithText(RucFieldRow, '选择学生组织'), matching: find.text('校团委')), findsOneWidget);
    await tester.tap(find.text('提交申请'));
    await _settle(tester, 5);
    expect(sent![1494]!['Input_70'], '13800000000');
    expect(find.text('已提交，等待校团委审核'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('申请卡：须知与本人声明合成一块，点开看原文；按「提交申请」即确认、选上声明', (tester) async {
    const matter = HallFormMatter(id: 545, name: '学生教学活动请假', departments: ['信息学院'], views: 10, guide: '', pcOnly: false);
    Map<int, Map<String, Object?>>? sent;
    final launch = HallLaunch(
      appId: 545,
      name: matter.name,
      forms: [
        HallLaunchForm(
          form: parseHallForm(syntheticForm([
            {'key': 'Input_1', 'type': 'dInput', 'label': '请假事由', 'init': '', 'required': true, 'data': {'value': '0'}},
            {
              'key': 'Radio_9', 'type': 'dRadio', 'label': '本人承诺', 'init': [], 'required': true,
              'data': {'options': [{'name': '本人确认所填信息属实，若离京离校将按期返校销假。', 'value': '1'}]},
            },
            {
              'key': 'Alert_1', 'type': 'dAlert', 'label': '提示', 'init': '',
              'data': {'type': '1', 'defaultOrApi': '2', 'condition': '', 'errorType': 'alert', 'alertTitle': '阅读请假须知', 'alertContent': '学生因病不能参加教学活动时须事先请假。', 'affirmContent': '我已阅读', 'countDown': 0},
            },
          ]), const {}),
          prefill: const {},
        ),
      ],
      submitText: '',
      successText: '',
      departId: 1,
      entry: matter.entry,
    );
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      matters: () async => const [matter],
      onHallLaunch: (_) async => launch,
      onHallDraft: (l) async => HallDraft.start(
        await LocalHallEngine.start(testEngineSources()),
        [for (final f in l.forms) f.form as HallForm],
        {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
        appId: l.appId,
      ),
      applications: () async => const [],
      onHallSubmit: (_, payload) async {
        sent = payload;
        return HallSubmitOutcome.done;
      },
    );
    final model = ScriptedModel([
      [calls([('c1', 'hall_search', {'query': '请假'})])],
      [calls([('c2', 'hall_fill', {'matter': 'm_1', 'fields': {'请假事由': '发烧就医'}})])],
      [const TextDelta('已填好，请核对后提交。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '帮我请个病假，发烧就医');
    // 须知与声明只在申请卡上列一块，不另放确认卡。
    expect(find.textContaining('提交即表示确认 2 条须知'), findsOneWidget);
    expect(find.text('办理需确认以下 2 条'), findsNothing);
    // 各条先收着，不挡着核对各栏；点开才列出。
    expect(find.text('阅读请假须知'), findsNothing);
    await tester.tap(find.textContaining('提交即表示确认 2 条须知'));
    await _settle(tester, 5);
    expect(find.text('阅读请假须知'), findsOneWidget);
    expect(find.text('本人承诺'), findsOneWidget);
    // 原文也收着，点开才看到。
    expect(find.text('学生因病不能参加教学活动时须事先请假。'), findsNothing);
    await tester.tap(find.text('阅读请假须知').first);
    await _settle(tester, 5);
    expect(find.text('学生因病不能参加教学活动时须事先请假。'), findsOneWidget);

    await tester.ensureVisible(find.text('提交申请'));
    await tester.tap(find.text('提交申请'));
    await _settle(tester, 5);
    expect(sent![1]!['Radio_9'], {'name': '本人确认所填信息属实，若离京离校将按期返校销假。', 'value': '1'});
    expect(sent![1]!['Input_1'], '发烧就医');
    // 按「提交申请」即确认：申请卡写已确认。
    expect(find.textContaining('提交即表示确认 2 条须知'), findsNothing);
    expect(find.textContaining('已确认 2 条须知'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('申请卡：其他申请人在全表里逐个添；往次填写点一下带入整行，提交时注明沿用哪次；够了最少人数才能交', (tester) async {
    const matter = HallFormMatter(id: 543, name: '一站式学生社区空间预约申请表', departments: ['学生处'], views: 10, guide: '', pcOnly: false);
    final form = parseHallForm(form1565WithRowLimits(), form1565Launch) as HallForm;
    final repeat = form.blocks.whereType<FormRepeat>().single;
    String column(String key) => repeat.columns.singleWhere((c) => c.key == key).label!;
    final launch = HallLaunch(
      appId: 543,
      name: matter.name,
      forms: [HallLaunchForm(form: form, prefill: const {'User_30': '某某'})],
      submitText: '',
      successText: '',
      departId: 1,
      entry: Uri.parse('https://service.ruc.edu.cn/v2/matter/m_start?id=543'),
      reserveId: 42,
    );
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      matters: () async => const [matter],
      onHallLaunch: (_) async => launch,
      onHallDraft: (l) async => HallDraft.start(await LocalHallEngine.start(testEngineSources()), [form], {form.id: l.forms.single.prefill},
          appId: l.appId, env: const {'reserve_id': '42'}),
      onHallDataSource: (_, _) async => {
        'e': 0,
        'm': '操作成功',
        'd': {'list': {'name': '立德公寓 310', 'json_address': '立德公寓', 'time': '2026-12-11 19:00-21:00'}},
      },
      applications: () async => const [],
    );
    final history = MemoryHallHistory();
    await history.record(HallRecord(at: DateTime(2026, 11, 28, 20), matter: 543, fields: const {}, tables: {
      repeat.label!: [
        {column('Input_70'): '王悦', column('Input_71'): '2023000011', column('Input_75'): '法学院'},
      ],
    }));
    final model = ScriptedModel([
      [calls([('c1', 'hall_search', {'query': '空间预约申请'})])],
      [calls([('c2', 'hall_fill', {'matter': 'm_1', 'fields': {'申请人1手机号': '13800000000', '活动内容（需包括活动主题+主办单位+参与人数）': '读书会 共五人参加'}})])],
      [const TextDelta('请在卡片上添上其他申请人。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model, history: history);
    await _ask(tester, '帮我交研讨室的申请表');
    // 摘要：系统带出的空间与时段；其他申请人先列「本人」；待补充写还差几人。
    expect(find.text('立德公寓 310'), findsOneWidget);
    expect(find.text('本人'), findsOneWidget);
    expect(find.text('其他申请人（还需 4 人）'), findsOneWidget);
    expect(tester.widget<InkWell>(find.widgetWithText(InkWell, '提交申请').first).onTap, isNull);

    await tester.tap(find.text('其他申请人（还需 4 人）'));
    await _settle(tester, 5);
    // 不是从预约转来的：系统带出的一组叫「基本信息」。
    expect(find.text('基本信息'), findsOneWidget);
    expect(find.text('其他申请人 · 0 人，至少 4 人'), findsOneWidget);
    await tester.tap(find.text('添加申请人'));
    await _settle(tester, 5);
    expect(find.text('往次填写'), findsOneWidget);
    // 还没填：「添加」按不了。
    await tester.tap(find.text('添加').last);
    await _settle(tester, 3);
    expect(find.text('往次填写'), findsOneWidget);
    await tester.tap(find.text('王悦'));
    await _settle(tester, 5);
    expect(find.widgetWithText(TextField, '2023000011'), findsOneWidget);
    await tester.tap(find.text('添加').last);
    await _settle(tester, 5);
    expect(find.text('往次填写'), findsNothing);
    expect(find.text('其他申请人 · 1 人，至少 4 人'), findsOneWidget);
    expect(find.text('2023000011 · 法学院'), findsOneWidget);
    // 到了最少人数以前不能删。
    expect(find.byTooltip('删除'), findsNothing);

    final filling = tester.widget<HallFillView>(find.byType(HallFillView)).card.filling;
    expect(submitIntent(filling), contains('其他申请人姓名=王悦，其他申请人学号=2023000011，其他申请人所属学院=法学院（沿用 11月28日 那次）'));

    // 模型填的栏点开看了看、没改就按「完成」：不算用户填的。改了才算。
    await tester.tap(find.text('申请人1手机号').last);
    await _settle(tester, 5);
    await tester.tap(find.text('完成').last);
    await _settle(tester, 5);
    expect(submitIntent(filling), isNot(contains('用户在卡片上填写')));
    await tester.tap(find.text('申请人1手机号').last);
    await _settle(tester, 5);
    await tester.enterText(find.byType(TextField).last, '13900000000');
    await tester.tap(find.text('完成').last);
    await _settle(tester, 5);
    expect(submitIntent(filling), contains('申请人1手机号=13900000000（用户在卡片上填写）'));

    await tester.tap(find.text('完成'));
    await _settle(tester, 5);
    expect(find.text('王悦'), findsOneWidget);
    expect(find.text('其他申请人（还需 3 人）'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('申请卡：同一问里填了两次只留最后一张；只读重复表每行一条，只列课程名与勾选', (tester) async {
    const matter = HallFormMatter(id: 545, name: '学生教学活动请假', departments: ['信息学院'], views: 10, guide: '', pcOnly: false);
    final launch = HallLaunch(
      appId: 545,
      name: matter.name,
      forms: [
        HallLaunchForm(
          form: parseHallForm(courseTableForm(), const {}),
          prefill: const {
            'RepeatTable_1': [
              {'Input_1': '1', 'Input_2': '高等数学（三）', 'Checkbox_3': []},
              {'Input_1': '2', 'Input_2': '线性代数', 'Checkbox_3': []},
            ],
          },
        ),
      ],
      submitText: '',
      successText: '',
      departId: 1,
      entry: matter.entry,
    );
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      matters: () async => const [matter],
      onHallLaunch: (_) async => launch,
      onHallDraft: (l) async => HallDraft.start(
        await LocalHallEngine.start(testEngineSources()),
        [for (final f in l.forms) f.form as HallForm],
        {for (final f in l.forms) (f.form as HallForm).id: f.prefill},
        appId: l.appId,
      ),
      applications: () async => const [],
    );
    final model = ScriptedModel([
      [calls([('c1', 'hall_search', {'query': '请假'})])],
      [calls([('c2', 'hall_fill', {'matter': 'm_1'})])],
      [calls([('c3', 'hall_fill', {'matter': 'm_1', 'rows': {'课程信息': [{'行': 1, '课程信息勾选': '是'}]}})])],
      [const TextDelta('已勾选高等数学（三）。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '帮我请高数的假');
    expect(find.text('这份申请已在下方更新'), findsNothing);
    expect(find.text('学生教学活动请假'), findsOneWidget);
    expect(find.text('高等数学（三） · 已勾选\n线性代数 · 未勾选'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消卡：研讨间与成长空间各一张，按「取消预约」才取消，取消后变灰', (tester) async {
    final cancelled = <String>[];
    final data = FakeData(
      level: () async => StudyLevel.undergraduate,
      reservationList: () async => [
        Reservation(site: librarySite, id: 'r9', roomName: 'B301', date: day, from: const Duration(hours: 14), to: const Duration(hours: 15), status: 0, statusText: '已预约', signText: ''),
      ],
      orders: () async => const [
        ReserveOrder(id: 5, resourceId: 9, resourceName: '品园三楼讨论室', address: '', periodText: '12月2日 9:00-10:00', statusText: '待使用', cancellable: true),
      ],
      onCancelReservation: (r) async => cancelled.add(r.id),
      onCancelCommunity: (o) async => cancelled.add('${o.id}'),
    );
    final model = ScriptedModel([
      [calls([('c1', 'booking_cancel', {})])],
      [calls([('c2', 'booking_cancel', {'booking': 'bk_1'}), ('c3', 'booking_cancel', {'booking': 'bk_2'})])],
      [const TextDelta('请在卡片上确认取消。'), done],
    ]);
    await _show(tester, AssistantPage(nav: _nav), data: data, model: model);
    await _ask(tester, '把我的预约都取消了');
    expect(find.text('14:00–15:00'), findsOneWidget);
    expect(find.text('B301'), findsOneWidget);
    expect(find.text('12月2日 9:00-10:00'), findsOneWidget);
    expect(find.text('品园三楼讨论室'), findsOneWidget);
    expect(find.text('取消预约'), findsNWidgets(2));
    expect(cancelled, isEmpty);
    await tester.tap(find.text('取消预约').first);
    await _settle(tester, 5);
    expect(cancelled, ['r9']);
    expect(find.text('已取消，该时段已释放'), findsOneWidget);
    expect(find.text('取消预约'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 重开：取消了的只显示结果，没按的那张已过期、按不了。
    final cards = await _reopen(tester);
    expect(cards, [isA<ActionResultCard>(), isA<TaskConfirmCard>()]);
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('取消预约'), findsNothing);
  });

  testWidgets('设置页：「授权」一行写当前办理方式；授权页四档，核对模型只在自动模式，始终允许可移除，全部直接办理时隐藏', (tester) async {
    final rules = FixedAuthSettings(AuthSettings(
      mode: AuthMode.auto,
      rules: [
        AllowRule(
          scope: const AllowScope(tool: 'space_book', key: 'a', action: AllowAction.book, subject: '研讨室', place: '明德楼'),
          added: DateTime(2026, 12, 1),
        ),
        AllowRule(
          scope: const AllowScope(tool: 'space_book', key: 'b', action: AllowAction.book, subject: '研讨室', place: '新图书馆'),
          added: DateTime(2026, 12, 2),
        ),
      ],
      declarations: [DeclarationRecord(matterId: 377, matter: '在读证明', digest: 'd', added: DateTime(2026, 12, 2))],
    ));
    await _show(tester, const AssistantSettingsPage(), data: FakeData(), auth: rules);
    await tester.ensureVisible(find.text('办理方式'));
    expect(find.text('自动模式'), findsOneWidget);
    await tester.tap(find.text('办理方式'));
    await _settle(tester, 5);

    for (final t in ['办理方式', '每次确认', '自动办理可撤销的操作', '自动模式', '全部直接办理', '核对模型', '与 Remi 相同', '始终允许']) {
      expect(find.text(t), findsWidgets, reason: t);
    }
    expect(find.text('预约研讨室'), findsOneWidget);
    expect(find.text('明德楼、新图书馆 · 12月2日添加'), findsOneWidget);
    expect(find.text('在读证明的须知与声明'), findsOneWidget);
    // 总览页的「授权」组下与这一页页底各一行。
    expect(
      find.descendant(of: find.byType(AuthorizationPage), matching: find.text('任何方式下，付款、修改密码和绑定银行卡都需要你在对应页面操作。')),
      findsOneWidget,
    );

    // 移除一行：那一类的几处一起移除。
    await tester.tap(find.text('移除').first);
    await _settle(tester, 3);
    expect(find.text('预约研讨室'), findsNothing);
    expect((await rules.future).rules, isEmpty);
    // 提示条上能撤销，几处一起回来。
    expect(find.text('已移除'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await _settle(tester, 3);
    expect((await rules.future).rules, hasLength(2));
    expect(find.text('预约研讨室'), findsOneWidget);
    await tester.tap(find.text('移除').first);
    await _settle(tester, 3);

    // 每次确认：核对模型收起，始终允许还在。
    await tester.tap(find.text('每次确认'));
    await _settle(tester, 3);
    expect(find.text('核对模型'), findsNothing);
    expect(find.text('在读证明的须知与声明'), findsOneWidget);

    // 全部直接办理：始终允许也收起。
    await tester.tap(find.text('全部直接办理'));
    await _settle(tester, 3);
    expect(find.text('在读证明的须知与声明'), findsNothing);
    expect((await rules.future).mode, AuthMode.all);
    expect(tester.takeException(), isNull);
  });
}
