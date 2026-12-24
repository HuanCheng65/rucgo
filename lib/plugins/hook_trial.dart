/// 试跑迷你应用改 App 服务的那几处（after / before / provide），写应用的模型自测用
/// （rucgo check、rucgo hook）。
///
/// 每一处放进一个临时的内核里，照装好以后的同一套编码与时限跑一次，交回前后差了什么。用的
/// 数据是学校给的原样（[AskedData]），正在用的 App 不受影响；办理类只拿一份假设的内容去问，
/// 不办。
library;

import 'dart:async';
import 'dart:convert';

import '../agent/campus/directory.dart' show SiteDirectory;
import '../capabilities/campus/common.dart' show hm, local, ymd;
import '../capabilities/general/schema.dart' show shapeError;
import 'action_services.dart';
import 'agenda_services.dart';
import 'agent_services.dart';
import 'data_services.dart';
import 'js_list_codec.dart';
import 'js_plugin.dart';
import 'kernel.dart';
import 'miniapp_plugin.dart' show HookStopped;
import '../calendar/calendar_plan.dart';
import 'calendar_services.dart';
import '../state/today_settings.dart' show NowKind;
import '../ui/today/now_sources.dart';
import '../ui/today/tiles/tile_specs.dart' show TileRefresh;
import 'package:flutter/material.dart' show Brightness, Icons;
import 'now_services.dart';
import 'theme_services.dart';
import 'reminder_services.dart';
import '../reminders/reminder_plan.dart';
import 'plugin_types.dart' show resolveShape;

/// 把一份输入送进内核里的某个服务。
typedef HookCase = Future<void> Function(Kernel kernel);

/// App 最近一次给各服务的输入，插件改之前的。装着的迷你应用改过的不在里面，免得试跑时改两遍。
class AskedData {
  final _last = <String, HookCase>{};

  void data<A, T>(DataService<A, T> service, DataRequest<A, T> request) => _last[service.name] = (kernel) async {
    // 学校那份取不到时直接抛，不当成应用的错。
    final school = await request.school;
    await kernel.install(SchoolDataPlugin());
    await kernel.call(service, DataRequest(request.args, Future.value(school)));
  };

  void list<A, T>(ListMethod<A, T> method, JsListCodec<A, T> codec, A args) => _last[method.name] = (kernel) async {
    await kernel.install(BuiltinAgendaPlugin());
    // 第一次读只是叫应用去算，算完再读一次才是结果，算出的错也在这时报。
    kernel.get(method, args);
    await codec.settled(limit: const Duration(seconds: 10));
    kernel.get(method, args);
  };

  HookCase? operator [](String service) => _last[service];
}

/// 一处试跑的结果。[error] 有值就是有问题，[text] 是给模型看的。
typedef HookResult = ({String text, String? error});

/// 应用声明的一处：index 是它在代码里的次序。
typedef HookSpot = ({int index, String kind, String name});

List<HookSpot> hookSpots(Map<String, Object?> declared) => [
  for (final (i, h) in (declared['hooks'] as List<Object?>? ?? const []).indexed)
    if (h case {'kind': final String kind, 'name': final String name}) (index: i, kind: kind, name: name),
];

class HookTrial {
  HookTrial({required this.app, required this.call, this.real});

  /// 应用的编号，不带 `app:`。
  final String app;

  /// 叫应用跑第 index 处。
  final Future<Object?> Function(int index, Object? args, Object? result) call;

  /// 取某个服务的真实输入；取不到是 null。
  Future<HookCase?> Function(String service)? real;

  static final _codecs = <String, JsHookCodec>{
    agentPromptSession.name: agentPromptSessionJs,
    agentPromptOpening.name: agentPromptOpeningJs,
    agentPromptTurn.name: agentPromptTurnJs,
    ...dataServiceCodecs,
    ...agendaServiceCodecs,
    ...reminderServiceCodecs,
    ...nowServiceCodecs,
    ...themeServiceCodecs,
    ...calendarServiceCodecs,
  };

  /// 跑一处。[given] 是模型自己写的数据：before、provide 与办理类换掉参数，别的换掉要改的那份结果。
  Future<HookResult> run(HookSpot h, {(Object?,)? given}) async {
    if (given != null || h.name.startsWith('action.')) return _raw(h, given);
    final codec = _codecs[h.name];
    if (codec == null) return (text: '', error: '没有服务 ${h.name}');
    final HookCase? input;
    try {
      input = await (_samples[h.name]?.call() ?? real?.call(h.name).timeout(const Duration(seconds: 15)));
    } on Object catch (e) {
      return (text: '没有试：取不到真实数据（$e）', error: null);
    }
    if (input == null) {
      return (text: "没有试：现在没有这份数据。可以自己写一份：rucgo hook ${h.name} '<JSON>'", error: null);
    }
    final kernel = Kernel();
    Object? failed;
    (Object?, Object?, Object?)? seen;
    Object? thrown;
    kernel.onFailure = (_, e) => failed = e;
    await kernel.install(_Trial(h, codec, 'app:$app', (args, result) async {
      try {
        final out = await call(h.index, args, result);
        seen = (args, result, out);
        return out;
      } on Object catch (e) {
        thrown = e;
        rethrow;
      }
    }));
    try {
      await input(kernel);
    } on Object catch (e) {
      // 应用的错内核会接住，抛到这里的是取数据的错。
      return (text: '没有试：取不到真实数据（$e）', error: null);
    }
    if (failed ?? thrown case final Object e) {
      return (text: '', error: e is TimeoutException ? '太慢，超过时限，App 会当它没装' : _message(e));
    }
    final (args, before, after) = seen ?? (null, null, null);
    return (
      text: switch (h.kind) {
        'provide' => '参数 ${_short(args)}\n${_provided(after)}',
        'before' => _changes(args, after),
        _ => _changes(before, after),
      },
      error: null,
    );
  }

  Future<HookResult> _raw(HookSpot h, (Object?,)? given) async {
    final action = h.name.startsWith('action.');
    final type = [...openServices, ...openActions].where((s) => s.name == h.name).firstOrNull;
    if (type == null) return (text: '', error: '没有服务 ${h.name}');
    final sample = action ? actionSamples()[h.name] : null;
    final onArgs = action || h.kind != 'after';
    var args = sample?.$1;
    var result = sample?.$2;
    if (given != null) {
      final shape = onArgs ? type.args : type.result;
      if (shapeError(resolveShape(shape), given.$1, onArgs ? '参数' : '结果') case final e?) {
        return (text: '', error: '给的数据不对：$e');
      }
      onArgs ? args = given.$1 : result = given.$1;
    }
    final note = onArgs ? '${given == null ? '假设' : '参数'} ${_short(args)}\n' : '';
    try {
      final out = await call(h.index, onArgs || action ? args : const <String, Object?>{}, result);
      return (
        text: switch (h.kind) {
          'before' when action => '$note放行',
          'after' when action => '$note跑完了',
          'provide' => '$note${_provided(out)}',
          'before' => _changes(args, out),
          _ => _changes(result, out),
        },
        error: null,
      );
    } on HookStopped catch (e) {
      return (text: '$note拦下：${e.reason}${e.canContinue ? '（用户可以选择继续办理）' : ''}', error: null);
    } on Object catch (e) {
      return (text: '', error: '$note${_message(e)}');
    }
  }

  static String _message(Object e) => switch (e) {
    StateError(:final message) => message,
    FormatException(:final message) => message,
    TimeoutException() => '10 秒没有交回结果',
    TypeError() => '交回的数据缺字段或类型不对，照 /sdk/points.ts 写（$e）',
    _ => '$e',
  };

  static String _provided(Object? items) {
    final list = items is List ? items : const <Object?>[];
    if (list.isEmpty) return '现在一条也没有列。';
    return [
      '列了 ${list.length} 条：',
      for (final x in list.take(_most)) '+ ${_short(x)}',
      if (list.length > _most) '……还有 ${list.length - _most} 条',
    ].join('\n');
  }

  static String _changes(Object? before, Object? after) {
    final lines = jsonChanges(before, after);
    if (lines.isEmpty) return '没有改动。';
    return [
      ...lines.take(_most),
      if (lines.length > _most) '……还有 ${lines.length - _most} 处',
    ].join('\n');
  }

  static const _most = 20;
}

class _Trial extends Plugin {
  _Trial(this.spot, this.codec, this.id, this.call);

  final HookSpot spot;
  final JsHookCodec codec;
  final JsRemoteCall call;

  @override
  final String id;

  @override
  Trust get trust => Trust.user;

  @override
  Grants get grants =>
      spot.kind == 'provide' ? Grants(provide: {spot.name}) : Grants(intercept: {spot.name});

  @override
  void setup(PluginScope scope) => codec.registerRemote(scope, spot.kind, id, call);
}

/// 两份 JSON 差在哪，一处一行。列表里的按 id 对，没有 id 的算新加的。
List<String> jsonChanges(Object? before, Object? after, [String at = '']) {
  String line(String mark, Object? value) => '$mark ${at.isEmpty ? '' : '$at：'}${_short(value)}';
  switch ((before, after)) {
    case (final Map<Object?, Object?> a, final Map<Object?, Object?> b):
      return [
        for (final k in {...a.keys, ...b.keys})
          if (k != 'id') ...jsonChanges(a[k], b[k], at.isEmpty ? '$k' : '$at.$k'),
      ];
    case (final List<Object?> a, final List<Object?> b) when [...a, ...b].any((x) => x is Map && x['id'] != null):
      Object? id(Object? x) => x is Map ? x['id'] : null;
      final was = {for (final x in a) id(x): x};
      final now = {for (final x in b) if (id(x) != null) id(x)};
      return [
        for (final x in a)
          if (!now.contains(id(x))) line('-', x),
        for (final x in b)
          if (id(x) == null || !was.containsKey(id(x)))
            line('+', x)
          else
            ...jsonChanges(was[id(x)], x, '$at「${_name(x) ?? id(x)}」'),
        if (_moved(a, b, id)) '~ ${at.isEmpty ? '' : '$at：'}换了先后',
      ];
    default:
      return jsonEncode(before) == jsonEncode(after) ? const [] : ['~ $at：${_short(before)} → ${_short(after)}'];
  }
}

bool _moved(List<Object?> a, List<Object?> b, Object? Function(Object?) id) {
  final kept = {for (final x in b) id(x)}.intersection({for (final x in a) id(x)});
  final before = [for (final x in a) if (kept.contains(id(x))) id(x)];
  final after = [for (final x in b) if (kept.contains(id(x))) id(x)];
  return jsonEncode(before) != jsonEncode(after);
}

Object? _name(Object? x) => x is Map ? x['name'] ?? x['title'] : null;

String _short(Object? value) {
  final text = jsonEncode(value);
  return text.length > 300 ? '${text.substring(0, 299)}…' : text;
}

/// 组提示的那几个不用用户的数据，也不把 Remi 的提示全文交出去。
final _samples = <String, Future<HookCase> Function()>{
  agentPromptTurn.name: () async => (kernel) async {
    await kernel.install(_Prompt());
    await kernel.call(agentPromptTurn, _promptInput());
  },
  agentPromptOpening.name: () async => (kernel) async {
    await kernel.install(_Prompt());
    await kernel.call(agentPromptOpening, _promptInput());
  },
  reminderList.name: () async => (kernel) async {
    for (final p in reminderPlugins()) {
      await kernel.install(p);
    }
    final now = DateTime.now();
    final class_ = Reminder(
      id: ReminderKind.classes.idBase,
      kind: ReminderKind.classes,
      at: DateTime(now.year, now.month, now.day + 1, 9, 50),
      title: '10:00 并行计算',
      body: '公教二 2101 · 10 分钟后上课',
      target: const OpenTimetable(),
    );
    await kernel.call(reminderList, (kind: ReminderKind.classes, items: [class_]));
  },
  appColors.name: () async => (kernel) async {
    await kernel.install(AppColorsPlugin());
    // 深浅两套都要过。
    for (final b in Brightness.values) {
      await kernel.call(appColors, b);
    }
  },
  todayNow.name: () async => (kernel) async {
    for (final p in nowPlugins()) {
      await kernel.install(p);
    }
    final now = DateTime.now();
    final class_ = NowItem(
      key: 'class:sample',
      kind: NowKind.classes,
      icon: Icons.schedule_rounded,
      label: '上课',
      title: '并行计算 · 公教二 2101',
      at: now.add(const Duration(minutes: 40)),
      open: (_, _) async {},
      refresh: TileRefresh(const []),
    );
    // 列表是边读边算的：读一遍叫应用算，等它算完再读一遍。
    final request = (day: DateTime(now.year, now.month, now.day), items: [class_]);
    kernel.get(todayNow, request);
    await todayNowJs.settled();
    kernel.get(todayNow, request);
  },
  calendarEventList.name: () async => (kernel) async {
    for (final p in calendarPlugins()) {
      await kernel.install(p);
    }
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day + 1);
    final event = PlannedEvent(
      key: '${CalendarScope.courses.prefix}sample',
      title: '并行计算',
      location: '公教二 2101',
      notes: '第 3–4 节',
      start: beijingTime(day, const Duration(hours: 10)),
      end: beijingTime(day, const Duration(hours: 11, minutes: 30)),
    );
    await kernel.call(calendarEventList, (scope: CalendarScope.courses, events: [event]));
  },
  agentPromptSession.name: () async => (kernel) async {
    await kernel.install(_Prompt());
    await kernel.call(agentPromptSession, _promptInput());
  },
};

PromptInput _promptInput() => PromptInput(directory: SiteDirectory(const []), now: DateTime.now());

class _Prompt extends Plugin {
  @override
  String get id => 'trial.prompt';

  @override
  Trust get trust => Trust.builtin;

  static const _turn = [PromptSection('sample', '（试跑用的一段）')];

  @override
  void setup(PluginScope scope) => scope
    ..provide(agentPromptOpening, (_) => const [])
    ..provide(agentPromptTurn, (_) => _turn)
    ..provide(agentPromptSession, (_) => const PromptParts(system: _turn, tools: [], turn: []));
}

/// 办理类每一种的假设内容与结果，时间都在明天。
Map<String, (Object, Object?)> actionSamples() {
  final now = DateTime.now();
  final day = DateTime(now.year, now.month, now.day + 1);
  final space = {
    'kind': 'room',
    'place': '图书馆 B301',
    'periods': [
      {'date': ymd(day), 'start': hm(const Duration(hours: 14)), 'end': hm(const Duration(hours: 16))},
    ],
    'people': 2,
  };
  const said = {'message': '办理成功'};
  return {
    spaceBook.name: (space, {'next': 'done'}),
    spaceCancel.name: (space, null),
    activityJoin.name: (
      {
        'id': 1,
        'name': '学术讲座',
        'start': local(day.add(const Duration(hours: 14))),
        'end': local(day.add(const Duration(hours: 16))),
        'location': '明德主楼',
      },
      said,
    ),
    activityLeave.name: (const {'registration': 1}, said),
    visitorBook.name: (
      {
        'campus': '中关村校区',
        'dates': [ymd(day)],
        'visitors': ['访客'],
      },
      null,
    ),
    visitorCancel.name: ({'campus': '中关村校区', 'date': ymd(day), 'visitor': '访客'}, null),
    hospitalBook.name: ({'department': '内科', 'start': local(day.add(const Duration(hours: 9)))}, null),
    hospitalCancel.name: ({'department': '内科', 'start': local(day.add(const Duration(hours: 9)))}, null),
    cardLossReport.name: (const <String, Object?>{}, null),
    cardLossCancel.name: (const <String, Object?>{}, null),
    evaluationSave.name: (const {'batch': '期末评教', 'course': '机器学习', 'teacher': '王老师'}, null),
    evaluationSubmit.name: (
      const {
        'batch': '期末评教',
        'courses': ['机器学习'],
      },
      null,
    ),
    repairSubmit.name: (const {'kind': 'network'}, null),
    hallSubmit.name: (const {'matter': '在读证明', 'lastStep': true}, const {'done': true}),
    hallRevoke.name: (const {'id': 1}, null),
  };
}
