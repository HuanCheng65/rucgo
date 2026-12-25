/// 提示、工具说明与返回内容的端到端评测：拿真实说法问真实模型，跑完整个工具循环，看事情办没
/// 办对、回答与结果合不合。改提示或工具说明时新旧各跑几遍对比，变差的改回去。
///
/// 要连模型服务，平时只跑不连模型的那一项。跑法（地址、Key、模型换成自己的）：
///
///     RUCGO_LLM_BASE_URL=https://api.deepseek.com RUCGO_LLM_KEY=... RUCGO_LLM_MODEL=deepseek-flash \
///     EVAL_OUT=build/eval-prompt EVAL_REPEAT=3 flutter test test/agent/prompt_eval/prompt_eval_test.dart
///
/// EVAL_CASES 只跑几道（逗号隔开），EVAL_JOBS 同时跑几道。结果写进 EVAL_OUT：report.md、
/// summary.json，每道每遍一份过程。旧版的跑法：把这个文件夹拷到旧提交里，只换 adapter.dart
/// （见 adapter_c79f392.txt）。EVAL_ALLY=1 换成启用 Remi Ally 时的提示与工具。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_loop.dart';
import 'package:rucgo/agent/authorization.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/capabilities/general/files.dart' show MemoryFileArea;
import 'package:rucgo/agent/speech.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/tasks/task.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/workspace/workspace.dart' show DirMount;

import '../fake_data.dart';
import '../scripted_model.dart';
import 'adapter.dart';
import 'cases.dart';
import 'world.dart';

Future<String> _runtime() => File('assets/miniapp/runtime.js').readAsString();
/// 用户装着的一个应用：改应用的题用它。
DirMount _app() {
  final dir = Directory.systemTemp.createTempSync('prompt-eval-app');
  File('${dir.path}/app.json').writeAsStringSync('{"id": "ledger", "name": "记账", "version": 1}');
  File('${dir.path}/App.tsx').writeAsStringSync(r"""
const bills = stored('bills', [] as { name: string, amount: number }[])
export default () => <Page title="记账">
  <List>{bills.map(b => <Row title={b.name} value={`¥${b.amount}`} />)}</List>
</Page>
""");
  return DirMount('/apps/ledger', dir.path, readOnly: true);
}

Future<String> _shell() => File('assets/miniapp/shell.js').readAsString();

class _Outcome {
  _Outcome(this.c, this.round, this.result);

  final EvalCase c;
  final int round;
  final EvalResult result;
  final transcript = StringBuffer();
  var problems = <String>[];
  var requests = 0;
  var promptTokens = 0;
  var completionTokens = 0;
  var failures = 0;
  String? error;

  bool get pass => error == null && problems.isEmpty;

  Map<String, Object?> toJson() => {
        'case': c.id,
        'round': round,
        'pass': pass,
        'problems': problems,
        'error': ?error,
        'requests': requests,
        'prompt_tokens': promptTokens,
        'completion_tokens': completionTokens,
        'tool_errors': failures,
        'tools': result.tools,
        'done': result.world.done,
      };
}

ToolBox _box(ToolContext context, EvalPrompt prompt) => ToolBox(
      prompt.tools,
      deferred: prompt.deferred,
      context: context,
      authorization: testAuthSession(context.auth),
      codeRuntime: _runtime,
    );

Future<_Outcome> _run(ChatModel model, EvalCase c, int round) async {
  final world = World(booked: c.booked, financeDown: c.financeDown);
  final out = _Outcome(c, round, EvalResult(world));
  final memory = MemoryStore(MemoryFileArea());
  for (final m in c.memories) {
    await memory.save(text: m, now: testNow);
  }
  final prompt = await evalPrompt(memory);
  final agents = EvalAgents(world);
  final app = _app();
  final workspace = ChatWorkspace(shell: _shell, apps: () async => [app]);
  final refs = RefTable();
  final auth = MemoryAuthStore(AuthSettings(mode: c.ask ? AuthMode.ask : AuthMode.reversible));
  final base = contextWith(world.data);
  final messages = EvalMessages();
  final history = <ChatMessage>[ChatMessage.system(prompt.system)];
  String? asked;
  try {
    for (final (i, say) in c.say.indexed) {
      if (i == 1 && c.changed != null) await memory.save(id: 'mem_1', text: c.changed!, now: testNow);
      final memories = await memory.all();
      final now = testNow.add(Duration(minutes: 2 * i));
      history.add(asked == null
          ? ChatMessage.user(messages.user(say, now: now, memories: memories))
          : ChatMessage.tool(callId: asked, content: messages.answer(say, now: now, memories: memories)));
      asked = null;
      out.transcript.writeln('## 用户\n\n$say\n');
      final context = agents.context(
        data: world.data, refs: refs, now: now, auth: auth, workspace: workspace,
        fillings: base.fillings, tasks: base.tasks, campus: base.campus, history: base.history,
        said: c.say.sublist(0, i + 1),
        words: [for (final (j, w) in c.say.indexed) if (j <= i) UserWords(text: w, at: testNow.add(Duration(minutes: 2 * j)))],
      );
      final text = StringBuffer();
      final said = <String>[];
      final started = <String, ToolCall>{};
      final loop = AgentLoop(model: model, tools: _box(context, prompt), maxRounds: 12);
      await for (final e in loop.run([...history], cancelled: Completer<void>().future).timeout(const Duration(minutes: 4))) {
        switch (e) {
          case AgentText(text: final t):
            text.write(t);
          case StepStarted(:final call):
            started[call.id] = call;
            text.clear();
            // 启用 Remi Ally 时用工具发的才是回答，直接写的只在一条都没发时算。
            if (call.name == tellUserName) said.add(SaidMessage.read(call.arguments)?.text ?? '');
          case StepFinished(:final callId, :final run):
            final call = started[callId]!;
            if (!isSpeech(call.name)) out.result.tools.add(call.name);
            if (run.failure != null) out.failures++;
            if (call.name == 'booking_cancel' && run.failure == null && call.arguments.contains('bk_')) world.cancelAsked = true;
            final inner = callId.contains('~') ? '↳ ' : '';
            out.transcript.writeln('### $inner${call.name}${run.failure == null ? '' : '（失败）'}\n\n```\n${call.arguments}\n```\n\n```\n${run.content}\n```\n');
          case AgentCommitted(messages: final added, :final usage):
            history.addAll(added);
            if (usage != null) {
              out.requests++;
              out.promptTokens += usage.promptTokens;
              out.completionTokens += usage.completionTokens;
            }
          case AgentAsked(:final callId, :final question, :final options):
            asked = callId;
            text.write('\n[问用户] $question ${options.join('、')}');
          case AgentFinished(:final limit?):
            out.error = '循环停在 ${limit.name}';
          default:
            break;
        }
      }
      final answer = [...said, if (said.isEmpty || asked != null) '$text'].join('\n\n');
      out.result.answers.add(answer);
      out.transcript.writeln('## 回答\n\n$answer\n');
    }
    if (base.fillings.open(World.matterId) case final f?) {
      out.result.filled = {for (final x in f.fields) x.label: f.textOf(x) ?? ''};
    }
    for (final t in await base.tasks.all()) {
      world.done.add('任务 ${jsonEncode(t.toJson())}');
    }
    out.problems = c.check(out.result).nonNulls.toList();
  } on Object catch (e) {
    out.error = '$e';
  } finally {
    workspace.dispose();
    Directory(app.path).deleteSync(recursive: true);
  }
  return out;
}

String _report(List<_Outcome> all, String model) {
  final b = StringBuffer('# 提示评测（$model）\n\n');
  int sum(int Function(_Outcome) f) => all.fold(0, (a, o) => a + f(o));
  b.writeln('通过 ${all.where((o) => o.pass).length}/${all.length}，请求 ${sum((o) => o.requests)} 次，输入 ${sum((o) => o.promptTokens)}，输出 ${sum((o) => o.completionTokens)}，工具出错 ${sum((o) => o.failures)} 次\n');
  b.writeln('| 题 | 通过 | 请求 | 没过的原因 |\n|---|---|---|---|');
  for (final c in evalCases) {
    final rows = [for (final o in all) if (o.c.id == c.id) o];
    if (rows.isEmpty) continue;
    final why = {for (final o in rows) ...[?o.error, ...o.problems]}.join('；').replaceAll('\n', ' ').replaceAll('|', '/');
    b.writeln('| ${c.id} | ${rows.where((o) => o.pass).length}/${rows.length} | ${[for (final o in rows) o.requests].join(' ')} | $why |');
  }
  return b.toString();
}

void main() {
  // 不连模型：每道题要用的数据都备好了，照着调一遍都办得成，没过时才能怪到提示上。
  test('假数据：题里要办的事都办得成', () async {
    final world = World(booked: true);
    final base = contextWith(world.data);
    final context = ToolContext(
      data: world.data, refs: base.refs, now: testNow, auth: base.auth, fillings: base.fillings,
      said: const ['评教都给最高档，讲课很清楚', '电话 13800000000，集体户，办护照用'],
      words: [UserWords(text: '奖学金的通知一出来就告诉我', at: testNow)],
    );
    final box = _box(context, await evalPrompt(null));
    Future<Map<String, dynamic>> call(String name, [Map<String, Object?> args = const {}]) async {
      final run = await box.run(ToolCall(id: name, name: name, arguments: jsonEncode(args)));
      expect(run.failure, isNull, reason: '$name：${run.content}');
      return jsonDecode(run.content) as Map<String, dynamic>;
    }

    await call('day_overview', {'date': '2026-12-01'});
    await call('booking_cancel');
    await call('booking_cancel', {'booking': 'bk_1'});
    await call('space_search', {'date': '2026-12-01', 'from': '16:00', 'to': '18:00'});
    await call('space_book', {'space': 'sp_1', 'date': '2026-12-01', 'from': '16:00', 'to': '18:00', 'purpose': '学习讨论'});
    final matter = (await call('hall_search', {'query': '户籍材料'}))['matters'] as List;
    final id = (matter.first as Map)['id'];
    final filled = await call('hall_fill', {'matter': id, 'fields': {'联系电话': '13800000000', '个人户口类型': '集体户', '办理事由': '办护照用'}});
    expect(filled['missing'] ?? const [], isEmpty, reason: '$filled');
    await call('hall_submit', {'matter': id});
    await call('activity_search');
    await call('activity_join', {'activity': 'ac_1'});
    await call('campus_search', {'query': '校园网'});
    await call('degree_progress');
    await call('course_search', {'query': '机器学习', 'term': '2026-2027-2'});
    await call('crowd_now');
    await call('classroom_free', {'building': '公共教学一楼', 'period': 2, 'date': '2026-11-30'});
    await call('visitor_book');
    await call('visitor_book', {'visitors': [{'past': 'pv_1'}], 'dates': ['2026-12-01'], 'purpose': '参访游玩'});
    await call('evaluation_fill');
    await call('evaluation_fill', {'ratings': [{'course': 'pj_2', 'level': '非常满意', 'comment': '讲课很清楚'}, {'course': 'all', 'level': '非常满意'}]});
    await call('card_loss', {'action': 'report'});
    final watch = await call('task_create', {
      'name': '奖学金通知', 'instruction': ['奖学金的通知一出来就告诉我'], 'acts': 'notify',
      'wake': [{'event': 'notice', 'filter': {'title': {'contains': '奖学金'}}}],
    });
    expect(await context.tasks.all(), hasLength(1), reason: '$watch');
    for (final what in [
      '预约 B305 2026-12-01 16:00-18:00 学习讨论', '报名 7', '访客 李华 2026-12-01 参访游玩', '挂失',
      '评教 高级算法 q1-a,q2-a', '评教 数据库系统 q1-a,q2-a 讲课很清楚',
    ]) {
      expect(world.did(what), isTrue, reason: '$what 不在 ${world.done}');
    }
    expect({for (final c in evalCases) c.id}.length, evalCases.length);
    final names = {for (final t in (await evalPrompt(null)).tools) t.name};
    expect(names.contains('build_app'), !evalAlly);
    expect(names.contains('spawn_agent'), evalAlly);
  });

  test('不连模型的一遍：追问的回答接得上，记忆的变化告诉了模型，skill 读得到', () async {
    final model = ScriptedModel([
      [calls([('r', 'read', {'path': '/skills/visitor-entry/SKILL.md'})])],
      [calls([('a', 'ask_user', {'question': '哪个时段？', 'options': ['16:00-18:00', '18:00-20:00']})])],
      [const TextDelta('好。'), done],
    ]);
    final c = evalCases.firstWhere((c) => c.id == 'memory_changed');
    final o = await _run(model, c, 1);
    expect(o.error, isNull);
    expect(o.result.tools, ['read']);
    expect(o.transcript.toString(), contains('预约访客入校'));
    expect(o.result.answers.first, contains('[问用户] 哪个时段？'));
    expect(o.problems.single, contains('没有办成'));
    final answered = model.requests.last.last;
    expect(answered.role, ChatRole.tool);
    expect(answered.content, contains(c.say.last));
    expect(answered.content, contains(c.changed!));
  });

  final env = Platform.environment;
  final base = env['RUCGO_LLM_BASE_URL'], key = env['RUCGO_LLM_KEY'], model = env['RUCGO_LLM_MODEL'];
  final skip = base == null || key == null || model == null ? '没给 RUCGO_LLM_* 环境变量，不连模型服务' : null;

  test('评测', () async {
    final client = LlmClient(LlmConfig(baseUrl: base!, apiKey: key!, model: model!));
    final outDir = Directory(env['EVAL_OUT'] ?? 'build/eval-prompt')..createSync(recursive: true);
    final only = env['EVAL_CASES']?.split(',').toSet();
    final jobs = [
      for (var round = 1; round <= (int.tryParse(env['EVAL_REPEAT'] ?? '') ?? 1); round++)
        for (final c in evalCases)
          if ((evalAlly || !c.ally) && (only == null || only.contains(c.id))) (c, round),
    ];
    final all = <_Outcome>[];
    final queue = jobs.iterator;
    Future<void> worker() async {
      while (queue.moveNext()) {
        final (c, round) = queue.current;
        final o = await _run(client, c, round);
        all.add(o);
        final verdict = o.pass ? '通过' : '没过：${o.error ?? o.problems.join('；')}';
        File('${outDir.path}/${c.id}-$round.md').writeAsStringSync('# ${c.id} 第 $round 遍\n\n$verdict\n\n${o.transcript}');
        stdout.writeln('${o.pass ? '✓' : '✗'} ${c.id} #$round 请求 ${o.requests} ${o.pass ? '' : verdict}');
      }
    }

    await Future.wait([for (var i = 0; i < (int.tryParse(env['EVAL_JOBS'] ?? '') ?? 4); i++) worker()]);
    File('${outDir.path}/summary.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert([for (final o in all) o.toJson()]));
    File('${outDir.path}/report.md').writeAsStringSync(_report(all, model));
  }, skip: skip, timeout: const Timeout(Duration(hours: 2)));
}
