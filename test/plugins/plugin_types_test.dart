// 开放给迷你应用的包装点与服务：生成的 miniapps/sdk/points.ts 与 Dart 一致，样例数据、
// 交给 JS 的编码都对得上 Dart 里写的形状。改了 Dart 那边：UPDATE_TYPES=1 跑这个测试重新生成。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart' show Brightness, Icons;
import 'package:rucgo/plugins/reminder_services.dart';
import 'package:rucgo/plugins/calendar_services.dart';
import 'package:rucgo/plugins/now_services.dart';
import 'package:rucgo/plugins/theme_services.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/calendar/calendar_plan.dart';
import 'package:rucgo/state/today_settings.dart';
import 'package:rucgo/ui/today/now_sources.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/plugins/hook_trial.dart' show actionSamples;
import 'package:rucgo/plugins/agenda_services.dart';
import 'package:rucgo/agent/campus/directory.dart';
import 'package:rucgo/agent/opening.dart';
import 'package:rucgo/agent/prompt.dart' show contextTag;
import 'package:rucgo/capabilities/general/schema.dart';
import 'package:rucgo/plugins/action_services.dart';
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/plugin_types.dart';
import 'package:rucgo/plugins/points.dart';
import 'package:rucgo/plugins/record_services.dart';
import 'package:rucgo/plugins/replaceable.dart';
import 'package:rucgo/plugins/data_services.dart';
import 'package:rucgo/plugins/js_plugin.dart' show JsCodec;
import 'package:rucgo/state/plugins.dart' show miniAppHookCodecs, pluginKernelProvider;
import 'package:rucgo/state/smartcard.dart' show DormPower;
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/portal/schedule.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';

import '../support/records.dart' as school;
import '../support/undergraduate_timetable.dart';

void main() {
  test('miniapps/sdk/points.ts 是从 Dart 生成的最新一版', () {
    final file = File('miniapps/sdk/points.ts');
    final want = pluginTypings();
    if (Platform.environment['UPDATE_TYPES'] != null) file.writeAsStringSync(want);
    expect(file.readAsStringSync(), want, reason: '改了包装点或服务：UPDATE_TYPES=1 flutter test $_self');
  });

  test('检查用的样例数据合包装点的形状', () {
    expect(wrapSamples.keys.toSet(), miniAppWrapPoints);
    for (final p in openWrapPoints) {
      for (final sample in wrapSamples[p.name]!) {
        if (p.type == null) {
          expect(sample, isNull);
        } else {
          expect(shapeError(resolveShape(p.type), sample, p.name), isNull);
        }
      }
    }
  });

  test('开放给应用代替的自带插件，与它们自己声明的一致', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final kernel = c.read(pluginKernelProvider);
    await kernel.ready();
    expect(
      {for (final p in kernel.inspect()) if (p.plugin.trust == Trust.builtin && p.plugin.replaceableBy == Trust.user) p.plugin.id},
      replaceablePlugins.keys.toSet(),
    );
  });

  test('对话开头的资料：身份地点那一段不交给应用，应用也动不了', () {
    const about = OpeningBlock(tag: contextTag, text: '本科生', facts: {});
    const memory = OpeningBlock(tag: 'memory', text: 'mem_1 自习', facts: {'mem_1': OpeningFact('记忆', '自习')});
    final sent = agentPromptOpeningJs.encodeResult([about, memory])! as List;
    expect(jsonEncode(sent), isNot(contains('本科生')));
    final back = agentPromptOpeningJs.decodeResult([...sent, {'tag': 'notes', 'text': '一'}], [about, memory]);
    expect([for (final b in back) b.tag], [contextTag, 'memory', 'notes']);
    expect(back[1], same(memory));
    expect(() => agentPromptOpeningJs.decodeResult([{'tag': contextTag, 'text': '老师'}], [about]), throwsFormatException);
  });

  test('试跑办理类用的假设内容合服务的形状，每一种都有', () {
    final samples = actionSamples();
    expect(samples.keys.toSet(), miniAppActionNames);
    for (final a in openActions) {
      final (args, result) = samples[a.name]!;
      expect(shapeError(resolveShape(a.args), args, '${a.name} 参数'), isNull);
      if (a.result != null) expect(shapeError(resolveShape(a.result), result, '${a.name} 结果'), isNull);
    }
  });

  test('交给 JS 的参数、结果合服务的形状；开放的服务都有编码', () {
    expect(miniAppHookCodecs.keys.toSet(), {...miniAppHookServices, ...miniAppActionNames});
    expect(actionServiceCodecs.keys.toSet(), miniAppActionNames);
    final input = PromptInput(
      directory: SiteDirectory(const []),
      now: DateTime(2026, 12, 14, 7),
      features: {'memory': '记忆'},
    );
    const term = Term(code: '2025-2026-1', name: '2025-2026学年秋季学期');
    final table = undergraduateFixtureTimetable();
    final day = DateTime(2025, 9, 9);
    const parts = PromptParts(system: [PromptSection('a', '一')], tools: [], turn: [PromptSection('t', '二')]);
    final encoded = {
      agentPromptSession.name: (agentPromptSessionJs.encodeArgs(input), agentPromptSessionJs.encodeResult(parts)),
      agentPromptOpening.name: (
        agentPromptOpeningJs.encodeArgs(input),
        agentPromptOpeningJs.encodeResult(const [OpeningBlock(tag: 'notes', text: '一', facts: {})]),
      ),
      agentPromptTurn.name: (agentPromptTurnJs.encodeArgs(input), agentPromptTurnJs.encodeResult(parts.turn)),
      timetableData.name: _coded(timetableDataJs, term, table),
      scheduleData.name: _coded(scheduleDataJs, (from: day, to: day), [
        ScheduleDay(day: day, events: [
          ScheduleEvent(
            title: '并行计算01班', location: '教一1302', note: '', category: '课表',
            categoryId: ScheduleEvent.courseCategory,
            from: DateTime(2025, 9, 9, 16), to: DateTime(2025, 9, 9, 17, 30),
          ),
        ]),
      ]),
      cardAccountData.name: _coded(
        cardAccountDataJs,
        null,
        CardAccount(balance: 1234, statusLabel: '正常', validUntil: day, lastTradeAt: day, serial: '1', holder: '张宇', kind: '学生'),
      ),
      cardTradesData.name: _coded(cardTradesDataJs, (day, TradeKind.all), [
        Trade(merchant: '食堂', kind: '消费', amount: -850, at: day, terminal: '1'),
      ]),
      dormPowerData.name: _coded(dormPowerDataJs, null, const DormPower(null, Electricity(kwh: 12.5, pricePerKwh: 0.5))),
      gradesData.name: _coded(gradesDataJs, null, const GraduateGrades([])),
      for (final MapEntry(:key, value: (args, value)) in school.records.entries)
        key: _record(recordServiceCodecs[key], args, value),
      agendaTodoList.name: (
        agendaTodoJs.encodeArgs(const []),
        [agendaTodoJs.encodeItem(AgendaTodo(id: 'personal:1', title: '交表', source: 'personal', due: TodoDue.day(day)))],
      ),
      agendaEventList.name: (
        agendaEventJs.encodeArgs((range: (from: day, to: day), events: const [])),
        [
          agendaEventJs.encodeItem(AgendaEvent(
              id: 'personal:2', title: '组会', source: 'personal', kind: EventKind.other, start: day, end: DateTime(2025, 9, 9, 1))),
        ],
      ),
      reminderList.name: _plain<ReminderBatch, List<Reminder>>(reminderListJs, (kind: ReminderKind.exams, items: const <Reminder>[]), [
        Reminder(id: 1, kind: ReminderKind.exams, at: day, title: '考试', body: '教一', target: const OpenExams()),
      ]),
      calendarEventList.name: _plain<CalendarBatch, List<PlannedEvent>>(calendarEventListJs, (scope: CalendarScope.courses, events: const <PlannedEvent>[]), [
        PlannedEvent(key: 'a', title: '课', location: null, notes: '', start: day.toUtc(), end: day.toUtc()),
      ]),
      appColors.name: _plain<Brightness, AppColors>(appColorsJs, Brightness.dark, baseColors(Brightness.dark)),
      todayNow.name: (
        todayNowJs.encodeArgs((day: day, items: const [])),
        [
          for (final kind in NowKind.values)
            {
              'id': 'a',
              ...todayNowJs.encodeItem(NowItem(
                key: 'a', kind: kind, icon: Icons.abc, label: '一', title: '二', at: day,
                open: (_, _) async {}, refresh: TileRefresh(const []),
              )),
            },
        ],
      ),
    };
    expect(encoded.keys.toSet(), miniAppHookServices);
    for (final s in openServices) {
      final (args, result) = encoded[s.name]!;
      expect(shapeError(resolveShape(s.args), args, '${s.name} 参数'), isNull);
      expect(shapeError(resolveShape(s.result), result, '${s.name} 结果'), isNull);
    }
  });
}

/// 服务的类型各不相同，按它自己的来。
(Object?, Object?) _record(dynamic codec, Object? args, Object value) =>
    (codec.encodeArgs(codec.method.request(args, value)), codec.encodeResult(value));

(Object?, Object?) _plain<A, R>(JsCodec<A, R> codec, A args, R result) =>
    (codec.encodeArgs(args), codec.encodeResult(result));

(Object?, Object?) _coded<A, T>(JsCodec<DataRequest<A, T>, T> codec, A args, T value) {
  final json = codec.encodeResult(value);
  // 原样交回就是原来那几个，没有丢东西。
  final back = codec.decodeResult(json, value);
  if (back case [ScheduleDay(events: [final e]), ...]) expect(e, same((value as List<ScheduleDay>).first.events.first));
  return (codec.encodeArgs(DataRequest(args, Future.value(value))), json);
}

const _self = 'test/plugins/plugin_types_test.dart';
