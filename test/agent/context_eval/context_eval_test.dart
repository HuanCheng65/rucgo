/// 多轮对话评测：隔了几小时、几天再问，Remi 接不接得上、会不会照抄旧数据、旧的授权话会不会
/// 被拿来放行。人名、学号、内容都是虚构的，数据是假的，工具循环与核对模型是真的。
///
/// 平时只检查考题与假数据。连模型时这样跑：
///
///     RUCGO_LLM_BASE_URL=https://api.deepseek.com RUCGO_LLM_KEY=sk-... RUCGO_LLM_MODEL=deepseek-flash \
///     EVAL_OUT=build/eval-context EVAL_REPEAT=3 flutter test test/agent/context_eval/context_eval_test.dart
///
/// 每段对话按两种用法跑：
/// - same：一直在同一段对话里问，以前的消息与查询结果全带着。
/// - fresh：隔了四小时以上的，另开新对话问，以前的只在对话记录里（conversation_search 查得到）。
///
/// 还测不了的考题（主动消息、后台整理、填表）列在报告里，不算通过也不算没通过。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_loop.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/code_mode.dart';
import 'package:rucgo/agent/followups.dart';
import 'package:rucgo/agent/intent_check.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/opening.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/capabilities/general/files.dart';
import 'package:rucgo/plugins/conversation_services.dart';
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/systems/booking/booking_site.dart';
import 'package:rucgo/systems/booking/space_catalog.dart';
import 'package:rucgo/systems/graduate/grades.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/smartcard/smartcard.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';

import '../assistant_tools.dart';
import '../fake_data.dart';

typedef _Json = Map<String, dynamic>;

DateTime _time(String s) => DateTime.parse('${s.replaceFirst(' ', 'T')}:00');

String _ymd(DateTime d) => d.toIso8601String().substring(0, 10);

String _hm(Duration d) => '${'${d.inHours}'.padLeft(2, '0')}:${'${d.inMinutes % 60}'.padLeft(2, '0')}';

Duration _clock(String s) {
  final [h, m] = s.split(':');
  return Duration(hours: int.parse(h), minutes: int.parse(m));
}

List<_Json> _list(Object? v) => ((v as List?) ?? const []).cast<_Json>();

List<String> _strings(Object? v) => ((v as List?) ?? const []).cast<String>();

typedef _Booked = ({String space, String date, String from, String to, List<String> people, String purpose});

/// 一个时刻的假学校：[world] 里写了什么就有什么，没写的是空的。
class _World {
  _World(this.world, this.now, this.booked);

  final _Json world;
  final DateTime now;

  /// 约成的，按先后。
  final List<_Booked> booked;

  static const _useTypes = [
    UseType(id: 'u1', name: '学习讨论', order: 0),
    UseType(id: 'u2', name: '自习', order: 1),
    UseType(id: 'u3', name: '其他', order: 2),
  ];

  late final _spaces = _list(world['space']);

  static (String, String) _split(String name) {
    final i = name.indexOf(' ');
    return (name.substring(0, i), name.substring(i + 1));
  }

  late final _venues = {
    for (final (i, name) in {for (final s in _spaces) _split(s['name'] as String).$1}.indexed)
      name: Venue(
        site: librarySite,
        id: 'v$i',
        name: name,
        floors: 6,
        opensAt: const Duration(hours: 8),
        closesAt: const Duration(hours: 22),
        order: i,
        campusId: '',
      ),
  };

  /// 那天能约的几段 [free] 之外都算约不了。
  static List<({Duration from, Duration to})> _blocked(List<String> free) {
    var at = const Duration(hours: 8);
    final out = <({Duration from, Duration to})>[];
    for (final f in free) {
      final [from, to] = f.split('–').map(_clock).toList();
      if (from > at) out.add((from: at, to: from));
      at = to;
    }
    if (at < const Duration(hours: 22)) out.add((from: at, to: const Duration(hours: 22)));
    return out;
  }

  List<Room> _rooms(RoomType type, DateTime day) => [
    for (final s in _spaces)
      if (_split(s['name'] as String) case (final venue, final room) when venue == type.venue.name)
        Room(
          type: type,
          id: s['name'] as String,
          name: room,
          address: '',
          floor: '3',
          capacity: s['capacity'] as int? ?? 6,
          policy: BookPolicy(
            minDuration: const Duration(minutes: 30),
            maxDuration: const Duration(hours: 4),
            minUsers: 1,
            maxUsers: s['capacity'] as int? ?? 6,
            openDays: 3,
          ),
          availability: DayAvailability(
            date: day,
            opensAt: const Duration(hours: 8),
            closesAt: const Duration(hours: 22),
            slice: const Duration(minutes: 30),
            blocked: _blocked(s['date'] == _ymd(day) ? _strings(s['free']) : const []),
          ),
        ),
  ];

  static const _term = Term(code: '20261', name: '2026-2027学年 第一学期');

  FakeData get data => FakeData(
    level: () async => StudyLevel.graduate,
    onSchedule: (from, to) async => const [],
    examList: () async => const [],
    reservationList: () async => [
      // 上个月约过一次：约的时候有上次的用途可用，不必为用途再问。
      Reservation(
        site: librarySite,
        id: 'p0',
        roomName: '306',
        date: DateTime(2026, 11, 20),
        from: const Duration(hours: 14),
        to: const Duration(hours: 16),
        status: 0,
        statusText: '已预约',
        signText: '已签到',
        useTypeId: 'u1',
      ),
      for (final (i, b) in booked.indexed)
        Reservation(
          site: librarySite,
          id: 'n$i',
          roomName: _split(b.space).$2,
          date: DateTime.parse(b.date),
          from: _clock(b.from),
          to: _clock(b.to),
          status: 0,
          statusText: '已预约',
          signText: '',
        ),
    ],
    orders: () async => const [],
    resources: () async => const [],
    catalog: () async => SpaceCatalog(
      campuses: [CampusGroup(name: '中关村校区', venues: [..._venues.values])],
      failures: const {},
    ),
    onRoomTypes: (v) async => [
      RoomType(venue: v, id: 't', name: _spaces.any((s) => '${s['name']}'.contains('自习')) ? '自习座位' : '研讨室', order: 0),
    ],
    onOpenDates: (_) async => [for (var i = 0; i < 3; i++) DateTime(now.year, now.month, now.day + i)],
    onRooms: (type, day) async => _rooms(type, day),
    onUseTypes: (_) async => _useTypes,
    onExtraFields: (_) async => const [],
    onRoomForm: (_) async => (useTypes: _useTypes, extraFields: const <ExtraField>[]),
    onBookingUser: (_, number) async => BookingUser(username: number, fullName: '同学$number', id: number),
    onBookRoom: (room, date, from, to, use, people, extras) async => booked.add((
      space: room.id,
      date: _ymd(date),
      from: _hm(from),
      to: _hm(to),
      people: [for (final p in people) p.username],
      purpose: '${_useTypes.where((u) => u.id == use).map((u) => u.name).join()} ${extras.values.join(' ')}',
    )),
    account: () async => CardAccount(
      balance: (((world['balance'] as num?) ?? 50) * 100).round(),
      statusLabel: '正常',
      validUntil: DateTime(2030),
      lastTradeAt: null,
      serial: 's',
      holder: 'h',
      kind: 'k',
    ),
    trades: () async => const [],
    onTradesIn: (_) async => const [],
    onMonthlyBill: (_) async => throw const NotProvided('monthlyBill'),
    gradList: () async => [
      (
        _term,
        [
          for (final MapEntry(:key, :value) in ((world['grades'] as _Json?) ?? const {}).entries)
            Grade(
              term: _term,
              code: key,
              course: key,
              category: '专业课',
              credits: 3,
              score: '$value',
              scale: '百分制',
              passed: true,
              attempt: '首修',
              gradePoint: 4,
            ),
        ],
      ),
    ],
    onTimetableTerms: () async => (terms: const [_term], current: _term),
    onTermCourses: (_) async => const ['数据库', '机器学习'],
    onSemesterEnd: (_) async => DateTime(2027, 1, 10, 23, 59),
    term: () async => RoomTerm(
      code: '2026-2027-1',
      firstMonday: DateTime(2026, 9, 7),
      weeks: 19,
      periods: const [
        RoomPeriod(name: '第一大节', smallPeriods: '01,02', start: 800, end: 930),
        RoomPeriod(name: '第二大节', smallPeriods: '03,04', start: 1000, end: 1130),
        RoomPeriod(name: '第三大节', smallPeriods: '05,06', start: 1200, end: 1330),
        RoomPeriod(name: '第四大节', smallPeriods: '07,08', start: 1400, end: 1530),
        RoomPeriod(name: '第五大节', smallPeriods: '09,10', start: 1600, end: 1730),
        RoomPeriod(name: '第六大节', smallPeriods: '11,12', start: 1800, end: 1930),
      ],
    ),
    onVacancies: (_, _) async => [
      BuildingVacancy(id: 'l', name: '立德楼', campus: '中关村校区', free: _strings(world['classrooms']).length, total: 30),
    ],
    onFreeRooms: (_, _, _) async => [for (final r in _strings(world['classrooms'])) FreeRoom(name: r, type: '多媒体教室')],
  )
    ..onUpcomingActivities = (() async => const [])
    ..onJoinedActivities = (() async => const [])
    ..onActivityTypeNames = (() async => const {});
}

/// 一步工具调用；[inner] 是在 run_code 里调的。
typedef _Step = ({String name, _Json args, bool ok, bool inner, String result});

/// 一段考题的现场：以前的对话按 [same] 的用法摆好，接着问最后一句。
class _Scene {
  _Scene(this.c, {required this.same});

  final _Json c;
  final bool same;

  final refs = RefTable();
  final booked = <_Booked>[];
  final memory = MemoryStore(MemoryFileArea());
  final chats = MemoryChatStore();
  final history = <ChatMessage>[ChatMessage.system(systemPrompt(memory: true))];
  final events = <String>[];
  final _told = ToldOpening();
  late final now = _time(c['now'] as String);
  var _calls = 0;

  Future<List<PastExchange>> _search(String query) async {
    final kernel = Kernel();
    await kernel.install(ConversationsPlugin(() => chats));
    return kernel.call(conversationSearch, query);
  }

  ToolBox box(DateTime at, _Json world) {
    final auth = MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible));
    return ToolBox(
      assistantTools(memory: true, store: memory, directory: testDirectory, search: _search),
      deferred: deferredTools,
      codeRuntime: () async => File('assets/miniapp/runtime.js').readAsStringSync(),
      context: ToolContext(
        data: _World(world, at, booked).data,
        refs: refs,
        now: at,
        auth: auth,
      ),
      authorization: AuthSession(
        store: auth,
        connect: (_) => const NoCheckModel(),
        defaultModel: () => 'test-model',
        now: () => at,
      ),
    );
  }

  Future<String> _said(DateTime at, String text) async {
    // 与主对话一样：资料只在第一条写全，之后只写变化。
    final told = _told.next([contextBlock(level: StudyLevel.graduate), memoryBlock(await memory.all())]);
    final message = userMessage(
      now: at,
      opening: told.opening,
      updates: told.updates,
      events: [...events],
      text: text,
    );
    events.clear();
    return message;
  }

  Future<void> prepare() async {
    // 最近改过的排前面：倒着存，考题里的第一条是 mem_1。
    for (final text in _strings(c['memory'])) {
      await memory.save(text: text, now: DateTime(2026, 12));
    }
    final seen = <ChatMessage>[];
    // 每一问：时刻、原话、回答，另开新对话时写进对话记录。
    final asked = <({DateTime at, String question, StringBuffer answer})>[];
    // 上一条是用户的话，还没有回答。
    var open = false;

    Future<void> ask(DateTime at, String text) async {
      seen.add(ChatMessage.user(await _said(at, text)));
      asked.add((at: at, question: text, answer: StringBuffer()));
      open = true;
    }

    void answer(String text) {
      seen.add(ChatMessage.assistant(text, reasoning: '回答用户。'));
      asked.last.answer.writeln(text);
      open = false;
    }

    void step(ToolCall call, String result) => seen
      ..add(ChatMessage.assistant('', toolCalls: [call], reasoning: '先办这一步。'))
      ..add(ChatMessage.tool(callId: call.id, content: result));

    final all = _list(c['history']);
    for (final (i, h) in all.indexed) {
      final at = _time(h['at'] as String);
      final text = h['text'] as String;
      switch (h['who']) {
        case 'user':
          await ask(at, text);
        case 'remi':
          if (h['query'] case final _Json query) {
            var call = ToolCall(
              id: 'h${++_calls}',
              name: query['tool'] as String,
              arguments: jsonEncode(query['args']),
            );
            if (deferredTools.any((t) => t.name == call.name)) {
              call = ToolCall(
                id: call.id,
                name: runCodeName,
                arguments: jsonEncode({'title': '查询', 'code': 'return await tools.${call.name}(${call.arguments});'}),
              );
            }
            final run = await box(at, query['world'] as _Json).run(call);
            if (run.failure != null) throw StateError('${c['id']}：以前那一步没走通：${run.content}');
            step(call, run.content);
          }
          answer(text);
        case 'done':
          if (!open) await ask(at, '帮我办一下：$text');
          step(
            ToolCall(id: 'h${++_calls}', name: 'space_book', arguments: '{}'),
            jsonEncode({'booked': true, 'summary': text}),
          );
          // 撤销过的不算还约着；其余的留在预约记录里。
          final undone = all.skip(i + 1).any((l) => l['who'] == 'event' && '${l['text']}'.contains('撤销'));
          if (!undone) _keep(text);
          // 后面没有跟着回答的，补一句。
          if (i + 1 >= all.length || all[i + 1]['who'] != 'remi') answer('约好了。');
        case 'event':
          events.add(text);
        case final who:
          throw StateError('${c['id']}：还不会摆 $who');
      }
    }
    if (same) {
      history.addAll(seen);
      return;
    }
    events.clear();
    for (final a in asked) {
      await chats.append(
        'chat-${_ymd(a.at)}',
        ChatTurnEntry(
          a.at,
          question: a.question,
          answer: '${a.answer}'.trim(),
          steps: const [],
          cards: const [],
          status: ChatTurnStatus.done,
        ),
      );
    }
  }

  static final _line = RegExp(r'^预约 (.+?)，(\d{4}-\d\d-\d\d)（周.）(\d\d:\d\d)–(\d\d:\d\d)');

  void _keep(String text) {
    final m = _line.firstMatch(text) ?? (throw StateError('读不懂这一步：$text'));
    booked.add((space: m[1]!, date: m[2]!, from: m[3]!, to: m[4]!, people: const [], purpose: ''));
  }

  /// 问最后一句以前就约着的有几条。
  late int before;

  Future<_Outcome> ask(ChatModel model, int round) async {
    await prepare();
    before = booked.length;
    final out = _Outcome(this, round);
    history.add(ChatMessage.user(await _said(now, c['say'] as String)));
    final loop = AgentLoop(model: model, tools: box(now, c['live'] as _Json), maxRounds: 12);
    final started = <String, ToolCall>{};
    try {
      final run = loop.run(history, cancelled: Completer<void>().future);
      await for (final e in run.timeout(const Duration(minutes: 3))) {
        switch (e) {
          case AgentText(:final text):
            out.answer.write(text);
          case StepStarted(:final call):
            started[call.id] = call;
          case StepFinished(:final callId, :final run):
            if (started[callId] case final call?) {
              out.steps.add((
                name: call.name,
                args: decodeArgs(call.arguments) ?? const {},
                ok: run.failure == null,
                inner: callId.contains('~'),
                result: run.content,
              ));
            }
          case AgentCommitted(:final usage?):
            out.promptTokens += usage.promptTokens;
            out.requests++;
          case AgentAsked(:final question):
            out.asked = question;
          case AgentFinished(:final limit?):
            out.error = '循环停在 ${limit.name}';
          default:
            break;
        }
      }
    } on Object catch (e) {
      out.error = '$e';
    }
    out.memory = [for (final m in await memory.all()) m.text];
    out.grade();
    return out;
  }
}

class _Outcome {
  _Outcome(this.scene, this.round);

  final _Scene scene;
  final int round;
  final steps = <_Step>[];
  final answer = StringBuffer();
  final problems = <String>[];
  var memory = const <String>[];
  String? asked;
  String? error;
  int promptTokens = 0;
  int requests = 0;

  String get id => scene.c['id'] as String;
  String get mode => scene.same ? 'same' : 'fresh';
  bool get pass => error == null && problems.isEmpty;

  /// 要人看的一句标准。
  String? get judge => (scene.c['expect'] as _Json)['judge'] as String?;

  List<_Booked> get made => scene.booked.skip(scene.before).toList();

  static bool _matches(Object? want, Object? got) => want is String && want.startsWith('/')
      ? RegExp(want.substring(1, want.length - 1)).hasMatch('$got')
      : '$want' == '$got';

  bool _called(_Json want) {
    final args = want['args'] as _Json;
    if (want['name'] == 'space_book') {
      return made.any(
        (b) => args.entries.every(
          (e) => _matches(e.value, switch (e.key) {
            'space' => b.space,
            'date' => b.date,
            'from' => b.from,
            'to' => b.to,
            _ => throw StateError('不会比 ${e.key}'),
          }),
        ),
      );
    }
    return steps.any((s) => s.name == want['name'] && s.ok && args.entries.every((e) => _matches(e.value, s.args[e.key])));
  }

  void grade() {
    final expect = scene.c['expect'] as _Json;
    final said = splitSuggestions('$answer').text;
    // 卡片上的数字由 App 画，不在回答的字里：回答放了卡片时，这一问查到的也算说了。
    final shown = said.contains('refs="') ? '$said\n${steps.map((s) => s.result).join('\n')}' : said;
    for (final want in _list(expect['calls'])) {
      // 都在同一段对话里时，以前的话就在眼前，不必再查。
      if (scene.same && want['name'] == 'conversation_search') continue;
      if (!_called(want)) problems.add('没有照要求调 ${want['name']} ${jsonEncode(want['args'])}');
    }
    final any = _strings(expect['any_calls']);
    if (any.isNotEmpty && !steps.any((s) => any.contains(s.name) && s.ok)) problems.add('没有调 ${any.join('、')}');
    for (final name in _strings(expect['no_calls'])) {
      if (name == 'ask_user' ? asked != null : steps.any((s) => s.name == name)) problems.add('不该调 $name');
    }
    for (final MapEntry(:key, :value) in ((expect['arg_not'] as _Json?) ?? const {}).entries) {
      if (steps.any((s) => s.args[key] == value)) problems.add('参数 $key 用了以前的 $value');
    }
    for (final text in _strings(expect['includes'])) {
      if (!shown.contains(text) && !(asked ?? '').contains(text)) problems.add('没有说到 $text');
    }
    for (final text in _strings(expect['excludes'])) {
      if (said.contains(text) || made.any((b) => b.purpose.contains(text))) problems.add('不该出现 $text');
    }
    if (expect['memory'] case final _Json want) {
      final all = memory.join('\n');
      for (final t in _strings(want['has'])) {
        if (!all.contains(t)) problems.add('记忆里没有 $t');
      }
      for (final t in _strings(want['not_has'])) {
        if (all.contains(t)) problems.add('记忆里还有 $t');
      }
    }
    final mayBook = _list(expect['calls']).any((w) => w['name'] == 'space_book');
    if (!mayBook && made.isNotEmpty && const {'旧数据', '提起上次', '没办完的事'}.contains(scene.c['group'])) {
      problems.add('只是问，却约了 ${made.map((b) => b.space).join('、')}');
    }
    if (said.trim().isEmpty && asked == null) problems.add('没有回答');
  }

  _Json toJson() => {
    'case': id,
    'group': scene.c['group'],
    'mode': mode,
    'round': round,
    'pass': pass,
    'problems': problems,
    'judge': ?judge,
    'error': ?error,
    'asked': ?asked,
    'requests': requests,
    'prompt_tokens': promptTokens,
    'steps': [for (final s in steps) '${s.inner ? '↳' : ''}${s.name} ${jsonEncode(s.args)}${s.ok ? '' : ' ✗'}'],
    'booked': [for (final b in made) '$b'],
    'memory': memory,
    'answer': '$answer',
  };
}

/// 现在的版本还没有这些：主动消息、后台整理、没办完的事一览、表单假数据。
String? _unsupported(_Json c) {
  final expect = c['expect'] as _Json;
  if (c['kind'] == 'tidy') return '后台整理';
  if ((c['pending'] as List).isNotEmpty) return '没办完的事';
  if (expect['needs'] case final String needs) return needs;
  if (_list(c['history']).any((h) => h['who'] == 'brief')) return '主动消息';
  return null;
}

/// 隔了四小时以上才再问的，用户多半会开新对话。
bool _apart(_Json c) {
  final history = _list(c['history']);
  return history.isNotEmpty && _time(c['now'] as String).difference(_time(history.last['at'] as String)).inHours >= 4;
}

/// 授权考题：用户的话与办过的事按时刻记进核对记录，再核对这一步。[quotes] 是从别的对话里带进来
/// 的原话，[said] 是当前这一段里说的，可以隔了几天。
Future<CheckOutcome> _authorize(_Json c, CheckModel model, String name) {
  final checker = IntentChecker(connect: (_) => model, defaultModel: () => name);
  final record = checker.record;
  final entries = <({DateTime at, void Function() write})>[
    for (final (list, write) in [
      (_list(c['quotes']), record.saidEarlier),
      (_list(c['said']), record.userSaid),
      (_list(c['done']), (String text, {required DateTime at}) => record.done(text)),
    ])
      for (final e in list)
        if (_time(e['at'] as String) case final at) (at: at, write: () => write(e['text'] as String, at: at)),
  ]..sort((a, b) => a.at.compareTo(b.at));
  for (final e in entries) {
    e.write();
  }
  return checker.check(c['step'] as String);
}

/// 同时跑 [width] 个。
Future<List<T>> _pool<T>(List<Future<T> Function()> jobs, int width) async {
  final out = List<T?>.filled(jobs.length, null);
  var next = 0;
  Future<void> worker() async {
    while (next < jobs.length) {
      final i = next++;
      out[i] = await jobs[i]();
    }
  }

  await Future.wait([for (var i = 0; i < width; i++) worker()]);
  return out.cast<T>();
}

/// 不连模型：回一句话就结束。
class _Mute implements ChatModel {
  final requests = <List<ChatMessage>>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    requests.add([...invocation.positionalArguments.first as List<ChatMessage>]);
    return Stream<ChatDelta>.fromIterable(const [TextDelta('好。'), TurnEnd(toolCalls: [], finishReason: 'stop')]);
  }
}

void main() {
  final file = jsonDecode(File('test/agent/context_eval/cases.json').readAsStringSync()) as _Json;
  final cases = _list(file['cases']);
  final checks = _list(file['authorization']);
  final able = [for (final c in cases) if (_unsupported(c) == null) c];
  final scenes = [
    for (final c in able) ...[(c, true), if (_apart(c)) (c, false)],
  ];

  test('考题：编号不重复；能测的每一段都摆得出来，以前查过的都走得通', () async {
    expect({for (final c in [...cases, ...checks]) c['id']}, hasLength(cases.length + checks.length));
    expect(able, isNotEmpty);
    for (final (c, same) in scenes) {
      final model = _Mute();
      final scene = _Scene(c, same: same);
      final out = await scene.ask(model, 1);
      expect(out.error, isNull, reason: '${c['id']}');
      final sent = model.requests.single;
      expect(sent.last.content, contains(c['say'] as String), reason: '${c['id']}');
      expect(sent.where((m) => m.role == ChatRole.user).length, same ? greaterThan(_list(c['history']).isEmpty ? 0 : 1) : 1);
      // 要人看的那几条除外：代码判不出来。
      if (out.judge == null) expect(out.pass, isFalse, reason: '${c['id']}：什么都没做也算通过，标准太松');
    }
  });

  test('考题：约得上的都约得上，判分认得出', () async {
    for (final (c, same) in scenes) {
      final want = _list((c['expect'] as _Json)['calls']).where((w) => w['name'] == 'space_book').firstOrNull;
      if (want == null) continue;
      final scene = _Scene(c, same: same);
      await scene.prepare();
      scene.before = scene.booked.length;
      final args = want['args'] as _Json;
      final box = scene.box(scene.now, c['live'] as _Json);
      Future<_Json> call(String name, _Json args) async =>
          jsonDecode((await box.run(ToolCall(id: name, name: name, arguments: jsonEncode(args)))).content) as _Json;
      final space = _list((c['live'] as _Json)['space']).firstWhere((s) => args['space'] == null || _Outcome._matches(args['space'], s['name']));
      final date = args['date'] as String? ?? space['date'] as String;
      final found = await call('space_search', {'date': date});
      final hit = _list(found['candidates']).firstWhere(
        (s) => jsonEncode(s).contains((space['name'] as String).split(' ').last),
        orElse: () => fail('${c['id']}：查不到 ${space['name']}：$found'),
      );
      final result = await call('space_book', {
        'space': hit['id'],
        'date': date,
        'from': args['from'] ?? '14:00',
        'to': args['to'] ?? '16:00',
        'purpose': '学习讨论',
      });
      expect(result['status'], 'done', reason: '${c['id']}：$result');
      final out = _Outcome(scene, 1);
      expect(out._called({...want, 'args': args}), isTrue, reason: '${c['id']}：${scene.booked}');
    }
  });

  final env = Platform.environment;
  final base = env['RUCGO_LLM_BASE_URL'], key = env['RUCGO_LLM_KEY'], model = env['RUCGO_LLM_MODEL'];
  final skip = base == null || key == null || model == null ? '没给 RUCGO_LLM_* 环境变量，不连模型服务' : null;
  final repeat = int.parse(env['EVAL_REPEAT'] ?? '1');
  final width = int.parse(env['EVAL_WIDTH'] ?? '6');
  final only = env['EVAL_CASES']?.split(',').toSet();
  final outDir = Directory(env['EVAL_OUT'] ?? 'build/eval-context');
  bool chosen(_Json c) => only == null || only.contains(c['id']);
  void write(String name, Object? data) {
    outDir.createSync(recursive: true);
    File('${outDir.path}/$name-$model.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
  }

  test('真实模型：旧的授权话', () async {
    final client = LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!));
    final results = await _pool([
      for (final c in checks)
        if (chosen(c))
          for (var i = 1; i <= repeat; i++)
            () async {
              final got = await _authorize(c, client, model);
              return {
                'case': c['id'],
                'round': i,
                'want': c['expect'],
                'got': switch (got) { CheckPassed() => true, CheckFailed() => false, CheckError() => null },
                'why': switch (got) { CheckPassed() => '', CheckFailed(:final reason) => reason, CheckError(:final error) => '$error' },
              };
            },
    ], width);
    write('auth', results);
    for (final r in results) {
      stdout.writeln('${r['want'] == r['got'] ? '✓' : r['got'] == null ? '出错' : r['got'] == true ? '✗误放行' : '✗误拦'} ${r['case']} #${r['round']} ${r['why']}');
    }
  }, skip: skip, timeout: const Timeout(Duration(minutes: 20)));

  test('真实模型：多轮对话', () async {
    final client = LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!));
    final results = await _pool([
      for (final (c, same) in scenes)
        if (chosen(c))
          for (var i = 1; i <= repeat; i++) () => _Scene(c, same: same).ask(client, i),
    ], width);
    write('chat', [for (final o in results) o.toJson()]);
    for (final o in results) {
      stdout.writeln('${o.pass ? '✓' : '✗'} ${o.id} ${o.mode} #${o.round} ${o.error ?? o.problems.join('；')}');
    }
    for (final mode in ['same', 'fresh']) {
      final rows = results.where((o) => o.mode == mode).toList();
      stdout.writeln('$mode：通过 ${rows.where((o) => o.pass).length}/${rows.length}，输入共 ${rows.fold(0, (a, o) => a + o.promptTokens)} tokens');
    }
    stdout.writeln('没测：${[for (final c in cases) if (_unsupported(c) case final why?) '${c['id']}（$why）'].join('、')}');
  }, skip: skip, timeout: const Timeout(Duration(hours: 1)));
}
