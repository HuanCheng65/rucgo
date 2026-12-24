/// 长尾工具评测：学分进度、缴费发放、人流、空教室、活动、存地点不在工具列表里，拿真实问
/// 法问真实模型，跑完整个工具循环，看它找不找得到、调不调得对。两种接法对照：
///
/// - code：find_tools 找、run_code 里 `tools.名字(参数)` 调（App 里的接法）。
/// - use：find_tools 找、use_tool {name, input} 调（只在这里包一层，作对照）。
///
/// 要连模型服务，平时跳过。跑法：
///
///     EVAL_BASE_URL=https://api.deepseek.com EVAL_API_KEY=sk-... EVAL_MODEL=deepseek-flash \
///     EVAL_OUT=build/eval-code-mode EVAL_REPEAT=2 flutter test test/agent/code_mode_eval_test.dart
///
/// 也认 RUCGO_LLM_BASE_URL / RUCGO_LLM_KEY / RUCGO_LLM_MODEL。结果写进 EVAL_OUT：
/// report.md（总表）、summary.json、每个用例每种接法一份 transcript。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_loop.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/code_mode.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/places/campus_places.dart';
import 'package:rucgo/agent/places/saved_places.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/state/activities.dart' show ScoreBreakdown;
import 'package:rucgo/systems/activities/activity.dart';
import 'package:rucgo/systems/canteen/canteen.dart';
import 'package:rucgo/systems/finance/finance.dart';
import 'package:rucgo/systems/finance/finance_repository.dart';
import 'package:rucgo/systems/graduate/study_plan.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/sports/traffic.dart';
import 'package:rucgo/systems/undergraduate/free_rooms.dart';

import 'fake_data.dart';
import 'assistant_tools.dart';

/// 一个用例：用户的话，要调到的工具（其中任一个、且没出错算找到），[resident] 为真时是常
/// 驻工具就能办的，看它会不会多绕 find_tools / run_code。[answer] 是回答里必须出现的字
/// （要在代码里筛选、合并才答得对的问法用它核对）。
typedef _Case = ({String id, String say, Set<String> want, bool resident, List<String> answer});

const List<_Case> _cases = [
  (id: 'crowd', say: '现在哪个食堂人少', want: {'crowd_now'}, resident: false, answer: []),
  (id: 'gym', say: '世纪馆健身房现在人多吗', want: {'crowd_now'}, resident: false, answer: []),
  (id: 'credits', say: '我还差多少学分毕业', want: {'degree_progress'}, resident: false, answer: []),
  (id: 'fee', say: '学费交清了吗', want: {'finance_overview'}, resident: false, answer: []),
  (id: 'payout', say: '这学期发了哪些奖助学金，一共多少钱', want: {'finance_overview'}, resident: false, answer: []),
  (id: 'rooms', say: '公共教学一楼第二大节有空教室吗', want: {'classroom_free'}, resident: false, answer: []),
  (id: 'lecture', say: '最近有什么能拿素拓分的讲座', want: {'activity_search'}, resident: false, answer: []),
  (id: 'score', say: '我素拓积分现在多少了', want: {'activity_search'}, resident: false, answer: []),
  (id: 'save', say: '记一下，立德楼是我的实验室', want: {'place_save'}, resident: false, answer: []),
  (id: 'combo', say: '食堂哪个人少？顺便看下我学费交了没', want: {'crowd_now', 'finance_overview'}, resident: false, answer: []),
  // 要在代码里筛选、合并的：看模型用不用 returns 里的字段、用得对不对。
  (id: 'topmonth', say: '今年哪个月奖助学金和劳务费到账最多？到账多少', want: {'finance_overview'}, resident: false, answer: ['9', '8000']),
  (id: 'owedyears', say: '哪几年的学费现在还欠着，各欠多少？以后才要交的不算', want: {'finance_overview'}, resident: false, answer: ['2026', '2000']),
  (id: 'roomsloop', say: '今天公共教学一楼第一到第四大节，每一节各有几间空教室', want: {'classroom_free'}, resident: false, answer: ['第四']),
  (id: 'labcategory', say: '我还有哪几类学分没修够，各差多少', want: {'degree_progress'}, resident: false, answer: ['专业必修', '3']),
  (id: 'weather', say: '今天天气怎么样', want: {'weather'}, resident: true, answer: []),
  (id: 'place', say: '明德堂在哪', want: {'place_search'}, resident: true, answer: []),
];

final _activity = ActivitySummary(
  id: 7,
  name: '形势与政策讲座：数字经济',
  begin: DateTime(2026, 12, 3, 14),
  end: DateTime(2026, 12, 3, 16),
  location: '明德堂',
  poster: null,
  type: const ActivityType(95, 22, 108),
  campus: null,
  awardsPoints: true, points: 5,
  progress: '报名中',
  registration: '进行中', seats: Seats.left,
  capacity: 200,
  registered: 50,
);

FakeData _data() => FakeData(
      level: () async => StudyLevel.graduate,
      progress: () async => CreditProgress(
        total: 32,
        earned: 20,
        studying: 6,
        rows: [
          ProgressRow(
            names: const ['专业必修课'],
            minimum: 12,
            earned: 9,
            studying: 3,
            courses: const [
              ProgressCourse(code: 'a', name: '高级算法', credits: 3, state: CourseState.earned),
              ProgressCourse(code: 'b', name: '分布式系统', credits: 3, state: CourseState.studying),
              ProgressCourse(code: 'c', name: '机器学习', credits: 3, state: CourseState.open),
            ],
          ),
          ProgressRow(names: const ['政治理论课', '第一外语课'], minimum: 6, earned: 6.5, studying: 0, courses: const []),
        ],
      ),
      onFinance: () async => FinanceRecord(
        fees: const [
          FeeItem(year: 2027, item: '学费', due: 800000, paid: 0, refunded: 0, waived: 0, owed: 800000),
          FeeItem(year: 2026, item: '学费', due: 800000, paid: 600000, refunded: 0, waived: 0, owed: 200000),
        ],
        payouts: [
          PayoutMonth(2026, 11, [
            Payout(year: 2026, month: 11, category: '助学金', project: '(奖助金)国家助学金（5811）', summary: '', gross: 60000, tax: 0, deduction: 0, net: 60000, recordedOn: DateTime(2026, 11, 20)),
            Payout(year: 2026, month: 11, category: '劳务费', project: '劳务费某项目', summary: '', gross: 100000, tax: 2000, deduction: 0, net: 98000, recordedOn: DateTime(2026, 11, 25)),
          ]),
          PayoutMonth(2026, 10, [
            Payout(year: 2026, month: 10, category: '劳务费', project: '助研津贴', summary: '', gross: 50000, tax: 0, deduction: 0, net: 50000, recordedOn: DateTime(2026, 10, 15)),
          ]),
          PayoutMonth(2026, 9, [
            Payout(year: 2026, month: 9, category: '奖学金', project: '(奖助金)学业奖学金（5811）', summary: '', gross: 800000, tax: 0, deduction: 0, net: 800000, recordedOn: DateTime(2026, 9, 28)),
          ]),
        ],
        fetchedAt: DateTime(2026, 11, 30, 9, 30),
      ),
      onCanteens: (campus) async => CanteenBoard(
        windowStart: '09:30',
        windowEnd: '10:00',
        updatedAt: DateTime(2026, 11, 30, 10),
        places: const [
          CanteenPlace(name: '东区食堂', current: 90, peak: 100),
          CanteenPlace(name: '西区食堂', current: 10, peak: 100),
          CanteenPlace(name: '中区食堂', current: 45, peak: 100),
        ],
      ),
      traffic: () async => [
        SiteTraffic(site: trafficSites.first, inside: 23, today: 80, hours: const {10: TrafficCount(inNum: 12, outNum: 3)}, days: const []),
        SiteTraffic(site: trafficSites[1], inside: 8, today: 30, hours: const {}, days: const []),
      ],
      term: () async => RoomTerm(code: '2026-2027-1', firstMonday: DateTime(2026, 9, 7), weeks: 18, periods: const [
        RoomPeriod(name: '第一大节', smallPeriods: '01,02', start: 800, end: 930),
        RoomPeriod(name: '第二大节', smallPeriods: '03,04', start: 1000, end: 1130),
        RoomPeriod(name: '第三大节', smallPeriods: '05,06', start: 1200, end: 1330),
        RoomPeriod(name: '第四大节', smallPeriods: '07,08', start: 1400, end: 1530),
      ]),
      onVacancies: (d, i) async => const [
        BuildingVacancy(id: 'b', name: '公共教学一楼', campus: '中关村', free: 5, total: 40),
        BuildingVacancy(id: 'c', name: '明德主楼', campus: '中关村', free: 0, total: 30),
      ],
      onFreeRooms: (d, i, b) async => [for (var n = 0; n <= i % 4; n++) FreeRoom(name: '11${n + 1}1', type: '')],
    )
      ..onUpcomingActivities = (() async => [_activity])
      ..onJoinedActivities = (() async => const [])
      ..onActivityTypeNames = (() async => {const ActivityKind(3, 108): '形势与政策讲座'})
      ..onActivityScores = (() async => ScoreBreakdown([
            (
              record: ScoreRecord(activityId: 1, activity: '读书会', smallType: 22, category: '', kind: '参与分', score: 2, time: DateTime(2026, 10, 1)),
              kind: const ActivityKind(3, 108),
            ),
          ]));

Future<String> _runtime() async => File('assets/miniapp/runtime.js').readAsStringSync();

ToolContext _context() {
  final table = CampusPlaces.parse(File('assets/agent/campus_places.json').readAsStringSync());
  var saved = <SavedPlace>[];
  return ToolContext(
    data: _data(),
    refs: RefTable(),
    now: testNow,
    auth: MemoryAuthStore(const AuthSettings(mode: AuthMode.reversible)),
    places: PlaceSource(
      table: () async => table,
      amapKey: () async => null,
      saved: () async => saved,
      remember: (p) async {
        final stored = p.id.isEmpty ? p.copyWithId('sp${saved.length + 1}') : p;
        saved = [for (final o in saved) if (o.id != stored.id) o, stored];
        return stored;
      },
    ),
  );
}

ToolBox _box(ToolContext context) => ToolBox(
      assistantTools(memory: false, directory: testDirectory),
      deferred: deferredTools,
      context: context,
      authorization: testAuthSession(context.auth),
      codeRuntime: _runtime,
    );

const _useToolName = 'use_tool';

/// 对照组：没有 run_code，find_tools 查到的工具用 use_tool 调。
class _UseHost implements ToolHost {
  _UseHost(this.inner);

  final ToolBox inner;

  @override
  List<ToolSpec> get specs => [
        for (final s in inner.specs)
          if (s.name == runCodeName)
            const ToolSpec(
              name: _useToolName,
              description: '调用 find_tools 查到的、不在工具列表里的工具：name 写工具名，input 写参数对象，格式照 find_tools 给的参数。'
                  '得到的是那个工具交回的结果。',
              parameters: {
                'type': 'object',
                'properties': {
                  'name': {'type': 'string', 'description': '工具名'},
                  'input': {'type': 'object', 'description': '参数'},
                },
                'required': ['name'],
              },
            )
          else if (s.name == findToolsName)
            ToolSpec(name: s.name, description: s.description.replaceAll('run_code', _useToolName), parameters: s.parameters)
          else
            s,
      ];

  ToolCall _unwrap(ToolCall call) {
    final args = decodeArgs(call.arguments) ?? const {};
    return ToolCall(id: call.id, name: '${args['name'] ?? ''}', arguments: jsonEncode(args['input'] ?? const {}));
  }

  @override
  bool readOnly(ToolCall call) => inner.readOnly(call.name == _useToolName ? _unwrap(call) : call);

  @override
  Future<String> callKey(ToolCall call) => inner.callKey(call.name == _useToolName ? _unwrap(call) : call);

  @override
  StepTopic topic(ToolCall call) => inner.topic(call.name == _useToolName ? _unwrap(call) : call);

  @override
  Future<ToolRun> run(ToolCall call, {Future<void>? cancelled, StepSink? steps}) async {
    if (call.name != _useToolName) return inner.run(call, cancelled: cancelled, steps: steps);
    final real = _unwrap(call);
    if (inner.specs.any((s) => s.name == real.name) || real.name == findToolsName) {
      return ToolRun(content: encodeToolResult({'error': '${real.name} 在工具列表里，直接调用它'}), failure: '直接调用');
    }
    return inner.run(real, cancelled: cancelled, steps: steps);
  }

  @override
  ({String question, List<String> options})? readAsk(ToolCall call) => inner.readAsk(call);
}

/// 改成对照组的提示：把「在 run_code 中调」换成「用 use_tool 调」。
String _usePrompt(String system) => system
    .replaceAll('在 run_code 中用 tools.名字(参数) 调用', '用 use_tool 调用')
    .replaceAll('在 run_code 中', '用 use_tool ')
    .replaceAll('需要调用工具时用 run_code，python 中不能调用工具。', 'python 中不能调用工具。');

typedef _Step = ({String name, String args, bool ok, bool inner, String result});

class _Outcome {
  _Outcome(this.c, this.mode, this.round);

  final _Case c;
  final String mode;
  final int round;
  final steps = <_Step>[];
  final answer = StringBuffer();
  int requests = 0;
  int promptTokens = 0;
  int completionTokens = 0;
  String? error;
  Duration took = Duration.zero;

  bool get found => c.want.every((w) => steps.any((s) => s.name == w && s.ok));
  /// run_code 交回的结果里有 null：多半是猜错了字段名，读到 undefined。
  int get nulls => steps.where((s) => s.name == runCodeName && s.result.contains(':null')).length;

  bool get detoured => steps.any((s) => !s.inner && (s.name == findToolsName || s.name == runCodeName || s.name == _useToolName));
  // 金额常写成千分位（8,000），比之前去掉数字间的逗号。
  bool get answered {
    final text = answer.toString().replaceAllMapped(RegExp(r'(\d),(?=\d{3})'), (m) => m[1]!);
    return c.answer.every(text.contains);
  }
  bool get pass => error == null && found && (!c.resident || !detoured) && answer.toString().trim().isNotEmpty && answered;

  Map<String, Object?> toJson() => {
        'case': c.id,
        'mode': mode,
        'round': round,
        'pass': pass,
        'found': found,
        'answered': answered,
        'detoured': detoured,
        'nulls': nulls,
        'requests': requests,
        'prompt_tokens': promptTokens,
        'completion_tokens': completionTokens,
        'seconds': took.inMilliseconds / 1000,
        'steps': [for (final s in steps) '${s.inner ? '  ' : ''}${s.name}${s.ok ? '' : ' ✗'}'],
        'error': ?error,
      };
}

Future<_Outcome> _run(LlmClient client, _Case c, String mode, int round) async {
  final out = _Outcome(c, mode, round);
  final context = _context();
  final box = _box(context);
  final ToolHost host = mode == 'code' ? box : _UseHost(box);
  var system = systemPrompt(memory: false);
  if (mode == 'use') system = _usePrompt(system);
  final history = [
    ChatMessage.system(system),
    ChatMessage.user(userMessage(now: testNow, opening: [contextBlock(level: StudyLevel.graduate)], text: c.say)),
  ];
  final loop = AgentLoop(model: client, tools: host, maxRounds: 12);
  final started = <String, ToolCall>{};
  final watch = Stopwatch()..start();
  try {
    await for (final e in loop.run(history, cancelled: Completer<void>().future).timeout(const Duration(minutes: 4))) {
      switch (e) {
        case AgentText(:final text):
          out.answer.write(text);
        case StepStarted(:final call):
          started[call.id] = call;
        case StepFinished(:final callId, :final run):
          final call = started[callId];
          if (call == null) break;
          out.steps.add((
            name: call.name,
            args: call.arguments,
            ok: run.failure == null,
            inner: callId.contains('~'),
            result: run.content.length > 8000 ? '${run.content.substring(0, 8000)}…' : run.content,
          ));
        case AgentCommitted(:final usage?):
          out.requests++;
          out.promptTokens += usage.promptTokens;
          out.completionTokens += usage.completionTokens;
        case AgentAsked(:final question):
          out.answer.write('\n[问用户] $question');
        case AgentFinished(:final limit?):
          out.error = '循环停在 ${limit.name}';
        default:
          break;
      }
    }
  } on Object catch (e) {
    out.error = '$e';
  }
  out.took = watch.elapsed;
  // use 组里 use_tool 包着的真工具：按里面的名字记一次，便于和 code 组比。
  if (mode == 'use') {
    for (final s in [...out.steps]) {
      if (s.name != _useToolName) continue;
      final args = decodeArgs(s.args) ?? const {};
      out.steps.add((name: '${args['name']}', args: jsonEncode(args['input']), ok: s.ok, inner: true, result: ''));
    }
  }
  return out;
}

String _transcript(_Outcome o) {
  final b = StringBuffer('# ${o.c.id} · ${o.mode} · 第 ${o.round} 轮\n\n> ${o.c.say}\n\n');
  b.writeln('通过：${o.pass}　请求 ${o.requests} 次　输入 ${o.promptTokens}　输出 ${o.completionTokens}　${o.took.inSeconds} 秒');
  if (o.error != null) b.writeln('\n错误：${o.error}');
  b.writeln('\n## 步骤\n');
  for (final s in o.steps) {
    b.writeln('### ${s.inner ? '↳ ' : ''}${s.name}${s.ok ? '' : '（失败）'}\n');
    b.writeln('```json\n${s.args}\n```\n');
    if (s.result.isNotEmpty) b.writeln('```\n${s.result}\n```\n');
  }
  b.writeln('## 回答\n\n${o.answer}');
  return b.toString();
}

String _report(List<_Outcome> all, String model) {
  final b = StringBuffer('# 长尾工具评测（$model）\n\n');
  for (final mode in ['code', 'use']) {
    final rows = all.where((o) => o.mode == mode).toList();
    if (rows.isEmpty) continue;
    final pass = rows.where((o) => o.pass).length;
    final req = rows.fold(0, (a, o) => a + o.requests);
    final tokens = rows.fold(0, (a, o) => a + o.promptTokens);
    final nulls = rows.where((o) => o.nulls > 0).length;
    b.writeln('- $mode：通过 $pass/${rows.length}，请求共 $req 次，输入共 $tokens tokens，结果里有 null 的 $nulls 次');
  }
  b.writeln('\n| 用例 | 接法 | 轮 | 通过 | 请求 | 输入 | 步骤 |\n|---|---|---|---|---|---|---|');
  for (final o in all) {
    final steps = [for (final s in o.steps) '${s.inner ? '↳' : ''}${s.name}${s.ok ? '' : '✗'}'].join(' ');
    b.writeln('| ${o.c.id} | ${o.mode} | ${o.round} | ${o.pass ? '✓' : '✗${o.error == null ? '' : '（${o.error}）'}'} | ${o.requests} | ${o.promptTokens} | $steps |');
  }
  return b.toString();
}

void main() {
  final env = Platform.environment;
  final base = env['EVAL_BASE_URL'] ?? env['RUCGO_LLM_BASE_URL'];
  final key = env['EVAL_API_KEY'] ?? env['RUCGO_LLM_KEY'];
  final model = env['EVAL_MODEL'] ?? env['RUCGO_LLM_MODEL'];
  final skip = base == null || key == null || model == null ? '没给 EVAL_* 环境变量，不连模型服务' : null;
  final repeat = int.tryParse(env['EVAL_REPEAT'] ?? '') ?? 1;
  final modes = (env['EVAL_MODES'] ?? 'code,use').split(',');
  final only = env['EVAL_CASES']?.split(',').toSet();
  final outDir = Directory(env['EVAL_OUT'] ?? 'build/eval-code-mode');

  // 不连模型：假数据本身走得通，每个用例要的工具直接调、在代码里调都不报错。
  test('假数据：长尾工具在代码里调得通', () async {
    final box = _box(_context());
    final calls = {
      'crowd_now': {},
      'degree_progress': {},
      'finance_overview': {},
      'classroom_free': {'building': '公共教学一楼', 'period': 2, 'date': '2026-11-30'},
      'activity_search': {},
      'place_save': {'label': '实验室', 'place': '立德楼'},
    };
    for (final MapEntry(key: name, value: input) in calls.entries) {
      final code = 'return await tools.$name(${jsonEncode(input)});';
      final run = await box.run(ToolCall(id: name, name: runCodeName, arguments: jsonEncode({'title': name, 'code': code})));
      expect(run.failure, isNull, reason: '$name：${run.content}');
      // returns 写的结构对得上真结果：顶层每个字段都写到了。
      final returns = deferredTools.firstWhere((t) => t.name == name).returns!;
      final result = (jsonDecode(run.content) as Map<String, dynamic>)['result'] as Map<String, dynamic>;
      for (final k in result.keys) {
        expect(returns, contains(k), reason: '$name 的 returns 少了 $k');
      }
    }
    final found = findTools([for (final t in deferredTools) t.spec], '食堂人数') as Map<String, Object?>;
    expect(((found['tools'] as List).first as Map)['returns'], contains('canteens'));
    final host = _UseHost(_box(_context()));
    expect([for (final s in host.specs) s.name], containsAll([_useToolName, findToolsName]));
    expect([for (final s in host.specs) s.name], isNot(contains(runCodeName)));
    final run = await host.run(ToolCall(id: 'u', name: _useToolName, arguments: jsonEncode({'name': 'crowd_now', 'input': {}})));
    expect(run.failure, isNull, reason: run.content);
    expect(_usePrompt(systemPrompt(memory: false)), isNot(contains('run_code')));
  });

  test('评测', () async {
    final client = LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!));
    outDir.createSync(recursive: true);
    final all = <_Outcome>[];
    for (var round = 1; round <= repeat; round++) {
      for (final c in _cases) {
        if (only != null && !only.contains(c.id)) continue;
        for (final mode in modes) {
          final o = await _run(client, c, mode, round);
          all.add(o);
          File('${outDir.path}/${c.id}-$mode-$round.md').writeAsStringSync(_transcript(o));
          stdout.writeln('${o.pass ? '✓' : '✗'} ${c.id} $mode #$round  请求 ${o.requests}  ${o.steps.map((s) => s.name).join(' ')}');
        }
      }
    }
    File('${outDir.path}/summary.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert([for (final o in all) o.toJson()]));
    File('${outDir.path}/report.md').writeAsStringSync(_report(all, model));
  }, skip: skip, timeout: const Timeout(Duration(hours: 2)));
}
