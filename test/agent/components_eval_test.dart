/// 组件组合评测：拿真实的问法问真实的模型，跑完整个工具循环，看回答里摆了哪些组件、
/// 引用了哪些编号。用例在 eval/components_cases.json，数据是下面固定的假数据，编号
/// 因此是确定的。
///
/// 要连模型服务，平时跳过。跑法（地址、Key、模型换成自己的）：
///
///     RUCGO_LLM_BASE_URL=https://api.deepseek.com RUCGO_LLM_KEY=sk-... \
///     RUCGO_LLM_MODEL=deepseek-flash flutter test test/agent/components_eval_test.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_loop.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/campus/session.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/followups.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/views.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/systems/portal/schedule.dart';

import 'fake_data.dart';
import 'assistant_tools.dart';

final _now = DateTime(2026, 11, 30, 10);
final _tomorrow = DateTime(2026, 12, 1);

final _venue = Venue(site: librarySite, id: 'v', name: '图书馆', floors: 4, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), order: 0, campusId: '');
final _type = RoomType(venue: _venue, id: 't', name: '研讨间', order: 0);

Room _room(String id, String name, DateTime day) => Room(
      type: _type,
      id: id,
      name: name,
      address: '二层',
      floor: '2',
      capacity: 6,
      policy: const BookPolicy(minDuration: Duration(minutes: 30), maxDuration: Duration(hours: 4), minUsers: 1, maxUsers: 6, openDays: 3),
      availability: DayAvailability(date: day, opensAt: const Duration(hours: 8), closesAt: const Duration(hours: 22), slice: const Duration(minutes: 30), blocked: const []),
    );

ScheduleEvent _course(String title, String place, DateTime day, int h, int m, int h2, int m2) => ScheduleEvent(
    title: title, location: place, note: '', category: '课表', categoryId: -2,
    from: day.add(Duration(hours: h, minutes: m)), to: day.add(Duration(hours: h2, minutes: m2)));

Notice _notice(int id, String title) => Notice(
    id: id, articleId: id + 1000, title: title, org: '教务处', publishedAt: DateTime(2026, 11, 28, 9), pinned: false, read: true, external: null);

/// 一个用例一份：预约记录会被约下的那一单改掉。明天 08:00 与 14:00 各一节课；已有的
/// 预约只有「我约了哪些」那一问用得到。
FakeData _data({required bool existing}) {
  // 上个月约过一次 B305、用途学习讨论：space_search 由此给出 last_purpose，约的时候
  // 不缺用途。过去的记录不会列进「明天」与能取消的预约里。
  final past = Reservation(site: librarySite, id: 'p0', roomName: 'B305', date: DateTime(2026, 11, 20), from: const Duration(hours: 14), to: const Duration(hours: 16), status: 0, statusText: '已预约', signText: '已签到', useTypeId: 'u1');
  var records = [
    past,
    if (existing)
      Reservation(site: librarySite, id: 'r0', roomName: 'B305', date: _tomorrow, from: const Duration(hours: 16), to: const Duration(hours: 18), status: 0, statusText: '已预约', signText: '未签到'),
  ];
  const useTypes = [UseType(id: 'u1', name: '学习讨论', order: 0), UseType(id: 'u2', name: '自习', order: 1)];
  return FakeData(
    level: () async => StudyLevel.undergraduate,
    onSchedule: (from, to) async => [
      if (!_tomorrow.isBefore(from) && !_tomorrow.isAfter(to))
        ScheduleDay(day: _tomorrow, events: [
          _course('高级计算机网络', '公教二 2203', _tomorrow, 8, 0, 9, 35),
          _course('网络与通信', '理工配楼 101', _tomorrow, 14, 0, 15, 35),
        ]),
    ],
    examList: () async => const [],
    reservationList: () async => records,
    orders: () async => const [],
    resources: () async => const [],
    catalog: () async => SpaceCatalog(campuses: [CampusGroup(name: '中关村校区', venues: [_venue])], failures: const {}),
    onRoomTypes: (_) async => [_type],
    onOpenDates: (_) async => [_tomorrow.subtract(const Duration(days: 1)), _tomorrow],
    onRooms: (_, d) async => [_room('r1', 'B305', d), _room('r2', 'B307', d)],
    onUseTypes: (_) async => useTypes,
    onExtraFields: (_) async => const [],
    onRoomForm: (_) async => (useTypes: useTypes, extraFields: const <ExtraField>[]),
    onBookRoom: (room, d, from, to, _, _, _) async {
      records = [...records, Reservation(site: librarySite, id: 'n${records.length}', roomName: room.name, date: d, from: from, to: to, status: 0, statusText: '已预约', signText: '')];
    },
    account: () async => CardAccount(balance: 8640, statusLabel: '正常', validUntil: DateTime(2030), lastTradeAt: null, serial: 's', holder: 'h', kind: 'k'),
    trades: () async => const [],
    power: () async => const DormPower(
      MyDorm(building: DormBuilding(name: '品园3楼', group: '1'), floor: '4', room: DormRoom(id: '3-412')),
      Electricity(kwh: 23.6, pricePerKwh: 0.5),
    ),
    onCampusFetch: (url) async => CampusResponse(
      url: url,
      status: 200,
      contentType: 'text/html',
      bytes: utf8.encode('<div class="searchInfoList"><ul></ul></div>'),
    ),
    onNotices: (q, rows) async => NoticePage(items: [
      _notice(1, '关于开展 2026–2027 学年研究生学业奖学金评定工作的通知'),
      _notice(2, '寒假学生离校安全提醒'),
    ], total: 2),
  );
}

Future<String> _runtime() => File('assets/miniapp/runtime.js').readAsString();

void main() {
  final env = Platform.environment;
  final base = env['RUCGO_LLM_BASE_URL'], key = env['RUCGO_LLM_KEY'], model = env['RUCGO_LLM_MODEL'];
  final skip = base == null || key == null || model == null ? '没给 RUCGO_LLM_* 环境变量，不连模型服务' : null;
  final cases = (jsonDecode(File('test/agent/eval/components_cases.json').readAsStringSync())['cases'] as List).cast<Map<String, dynamic>>();

  // 不连模型：假数据本身走得通（约得上、编号与用例里写的一样），用例失败时才能怪到
  // 组件上。
  test('假数据：查明天、找研讨间、约下，编号与用例一致', () async {
    final context = ToolContext(
      data: _data(existing: false),
      refs: RefTable(),
      now: _now,
      auth: MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible)),
    );
    final box = ToolBox(
      assistantTools(memory: false, directory: testDirectory),
      deferred: deferredTools(),
      codeRuntime: _runtime,
      context: context, authorization: testAuthSession(context.auth));
    Future<Map<String, dynamic>> call(String name, Map<String, Object?> args) async =>
        jsonDecode((await box.run(ToolCall(id: name, name: name, arguments: jsonEncode(args)))).content) as Map<String, dynamic>;
    final day = await call('day_overview', {'date': '2026-12-01'});
    expect(day['view'], '<timeline title="12月1日 周二" refs="c_1 c_2"/>');
    final search = await call('space_search', {'date': '2026-12-01', 'from': '14:00', 'to': '18:00', 'kind': '研讨'});
    final first = (search['candidates'] as List).first as Map<String, dynamic>;
    expect(first['id'], 'sp_1');
    expect(first['last_purpose'], '学习讨论');
    final booked = await call('space_book', {'space': 'sp_1', 'date': '2026-12-01', 'from': '16:00', 'to': '18:00', 'purpose': '学习讨论'});
    expect(booked['status'], 'done');
    expect(booked['id'], 'bk_1');
    expect(booked['view'], contains('<list title="同一时段还可预约" refs="sp_2"/>'));
    final card = await call('card_overview', {});
    expect(card['view'], '<compare refs="bal_1 pw_1"/>');
    final notices = await call('campus_search', {'query': '离校'});
    expect(notices['view'], '<list refs="n_1 n_2"/>');
  });

  test('假数据：我约了哪些，已有的那条是 bk_1', () async {
    final context = ToolContext(
      data: _data(existing: true),
      refs: RefTable(),
      now: _now,
      auth: MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible)),
    );
    final box = ToolBox(
      assistantTools(memory: false, directory: testDirectory),
      deferred: deferredTools(),
      codeRuntime: _runtime,
      context: context, authorization: testAuthSession(context.auth));
    final out = jsonDecode((await box.run(ToolCall(id: 'c', name: 'booking_cancel', arguments: '{}'))).content) as Map<String, dynamic>;
    expect(out['view'], '<list refs="bk_1"/>');
  });

  for (final c in cases) {
    final say = c['say'] as String;
    test('「$say」', () async {
      final client = LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!));
      final context = ToolContext(
        data: _data(existing: say.contains('约了')),
        refs: RefTable(),
        now: _now,
        auth: MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible)),
      );
      final box = ToolBox(
      assistantTools(memory: false, directory: testDirectory),
      deferred: deferredTools(),
      codeRuntime: _runtime,
      context: context, authorization: testAuthSession(context.auth));
      final loop = AgentLoop(model: client, tools: box);
      final history = [
        ChatMessage.system(systemPrompt(memory: false, features: const {'booking': '空间预约'})),
        ChatMessage.user(userMessage(now: _now, opening: [contextBlock(level: StudyLevel.undergraduate)], text: say)),
      ];
      final text = StringBuffer();
      await for (final e in loop.run(history, cancelled: Completer<void>().future)) {
        if (e is AgentText) text.write(e.text);
      }
      final answer = splitSuggestions(text.toString()).text;
      final tags = [for (final s in splitAnswer(answer)) if (s is TagSegment) s.tag];
      final shown = {for (final t in tags) ...t.refs};
      final reason = '回答：\n$answer';
      for (final want in (c['expect'] as List).cast<Map<String, dynamic>>()) {
        final layouts = (want['layouts'] as List).cast<String>();
        final refs = (want['refs'] as List).cast<String>();
        final matched = tags.where((t) => layouts.contains(t.layout.name) && refs.every(t.refs.contains)).toList();
        expect(matched, isNotEmpty, reason: '要一个 ${layouts.join('/')} 含 ${refs.join(' ')}。$reason');
        for (final id in (want['absent'] as List? ?? const []).cast<String>()) {
          expect(shown, isNot(contains(id)), reason: '不该出现 $id。$reason');
        }
      }
    }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));
  }
}
