// 写应用 Agent 评测：用真模型按一组典型需求从头做应用，记下做没做成、用了几轮、多少
// token、卡在哪。平时跳过；给了 EVAL_API_KEY 才跑：
//
//   EVAL_API_KEY=sk-... [EVAL_MODEL=deepseek-flash] [EVAL_BASE_URL=https://api.deepseek.com] \
//   [EVAL_CASES=power,gpa] [EVAL_OUT=build/eval/xxx] \
//   LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/eval/builder_eval_test.dart
//
// 每个需求一个目录：transcript.md（过程）、app/（最后的源码）、history.json（发给模型的历史）；
// 总表在 report.md 与 summary.json。Key 只从环境变量读。
@Timeout(Duration(hours: 6))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/context_budget.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/capabilities/campus/academic.dart';
import 'package:rucgo/capabilities/campus/card.dart';
import 'package:rucgo/capabilities/campus/common.dart';
import 'package:rucgo/capabilities/campus/life.dart';
import 'package:rucgo/capabilities/campus/spaces.dart';
import 'package:rucgo/capabilities/device/clipboard.dart';
import 'package:rucgo/capabilities/device/sms.dart';
import 'package:rucgo/capabilities/general/ai.dart';
import 'package:rucgo/capabilities/general/clock.dart';
import 'package:rucgo/capabilities/general/media.dart';
import 'package:rucgo/capabilities/general/events.dart';
import 'package:rucgo/capabilities/general/exports.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/events/event_log.dart';

import 'campus_fixtures.dart';
import 'package:rucgo/miniapp/builder/builder.dart';
import 'package:rucgo/miniapp/builder/session.dart';
import 'package:rucgo/miniapp/studio/project.dart';

/// 评测用的需求：用户会怎么说就怎么写，不提示实现。
const cases = <(String, String)>[
  ('power', '宿舍电费不到 20 块的时候提醒我，每天看一次就行'),
  ('gpa', '做个绩点模拟：我填几门课的预计分数和学分，算出加上这些以后总绩点是多少'),
  ('aa', '宿舍 AA 记账：记下谁付了多少钱，最后算出每个人该转给谁多少'),
  ('canteen', '中午 11 点半提醒我现在哪个食堂人最少'),
  ('spend', '统计这周校园卡花了多少钱，在今天页放个磁贴显示'),
  ('exams', '期末考试倒计时，磁贴显示最近的一门还有几天'),
  ('todo', '简单的待办清单，能设截止时间，到时间提醒我'),
  ('gym', '健身房人少于 30 个的时候通知我'),
  ('notice', '学校通知里出现「奖学金」三个字就提醒我'),
  ('pomodoro', '番茄钟：专注 25 分钟、休息 5 分钟，记下每天专注了几轮'),
  ('parcel', '收到快递短信就把取件码记下来，取了以后我能划掉'),
  ('room', '帮我看着成长空间的研讨间，周五下午有空的就提醒我'),
  ('receipt', '拍一张小票，自动记下花了多少钱、买了什么，分好类'),
  ('smsai', '收到快递短信时自动读出取件码和驿站在哪，记下来，取了以后能划掉'),
  ('weekly', '每周一给我一段话总结上周校园卡钱主要花在哪了'),
];

/// 模型问用户时怎么答：有选项选第一个，没有就让它按常见的做。
String answer(BuildAsked asked) => asked.options.isNotEmpty ? asked.options.first : '按你觉得最常见的做法来就行。';

/// 数请求次数与用量。
class _Counted implements ChatModel {
  _Counted(this.inner);

  final ChatModel inner;
  var requests = 0;
  var prompt = 0;
  var completion = 0;
  var maxPrompt = 0;

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) async* {
    requests++;
    await for (final d in inner.stream(messages, tools, cancelled: cancelled, toolChoice: toolChoice, format: format)) {
      if (d case TurnEnd(:final usage?)) {
        prompt += usage.promptTokens;
        completion += usage.completionTokens;
        if (usage.promptTokens > maxPrompt) maxPrompt = usage.promptTokens;
      }
      yield d;
    }
  }
}

class _NoNotify implements CallerNotifier {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('试跑时发了真通知');
}

void main() {
  final env = Platform.environment;
  final key = env['EVAL_API_KEY'];
  TestWidgetsFlutterBinding.ensureInitialized();

  test('写应用评测', () async {
    // 测试框架默认把所有 HTTP 请求都拦成 400；评测要连真模型。
    HttpOverrides.global = null;
    final config = LlmConfig(
      baseUrl: env['EVAL_BASE_URL'] ?? 'https://api.deepseek.com',
      apiKey: key!,
      model: env['EVAL_MODEL'] ?? 'deepseek-flash',
    );
    final only = env['EVAL_CASES']?.split(',').map((s) => s.trim()).toSet();
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '').split('.').first;
    final out = Directory(env['EVAL_OUT'] ?? 'build/eval/$stamp')..createSync(recursive: true);
    final caseLimit = Duration(minutes: int.tryParse(env['EVAL_CASE_MINUTES'] ?? '') ?? 20);
    final results = <Map<String, Object?>>[];

    for (final (id, request) in cases) {
      if (only != null && !only.contains(id)) continue;
      final dir = Directory('${out.path}/$id')..createSync(recursive: true);
      final tmp = Directory.systemTemp.createTempSync('eval-$id');
      final container = ProviderContainer(retry: (_, _) => null);
      final campus = CampusData(() async => container);
      // 学校系统没有登录，学校数据换成示例数据（campus_fixtures.dart），试跑能看到像样的界面。
      final registry = CapabilityRegistry(withFixtures([
        ...storeCapabilities(CallerStores(() async => tmp)),
        ...notifyCapabilities(_NoNotify()),
        ...smsCapabilities(null),
        ...clipboardCapabilities(),
        ...tileCapabilities(TileStore(() async => tmp)),
        ...eventCapabilities(EventLog(() async => tmp)),
        ...clockCapabilities((_, _) async {}),
        ...aiCapabilities(AiService(config: () async => config, store: AiStore(() async => tmp))),
        ...mediaCapabilities(MediaStore(() async => tmp), () => null),
        ...exportCapabilities(ExportStore(() async => tmp), _NoActions()),
        ...spaceCapabilities(
          () async => throw StateError('评测环境没有登录学校系统'),
          book: (_, _) => throw StateError('评测环境没有登录学校系统'),
          cancel: (_) => throw StateError('评测环境没有登录学校系统'),
        ),
        ...academicCapabilities(campus),
        ...cardCapabilities(campus),
        ...lifeCapabilities(campus),
      ], DateTime.now()));
      final model = _Counted(LlmClient(config));
      final project = AppProject(Directory('${tmp.path}/project'));
      final builder = await AppBuilder.open(
        assets: rootBundle,
        project: project,
        registry: registry,
        model: model,
        appId: id,
        window: () async => presetWindow(config.model) ?? defaultContextWindow,
        withReasoning: config.echoesReasoning,
      );
      final log = StringBuffer('# $id\n\n> $request\n\n');
      final tools = <String, int>{};
      var checks = 0;
      var checksFailed = 0;
      var failedSteps = 0;
      var asks = 0;
      var versions = 0;
      String? error;
      var stopped = false;
      final started = DateTime.now();
      final cancel = Completer<void>();
      final timer = Timer(caseLimit, () {
        stopped = true;
        cancel.complete();
      });
      final titles = <String, String>{};
        final checkSteps = <String>{};
      var thinking = false;
      try {
        String? next = request;
        var continues = 0;
        while (next != null && !stopped) {
          log.writeln('\n## 用户\n\n$next\n');
          final text = next;
          next = null;
          BuildAsked? asked;
          BuildIdle? idle;
          await for (final e in builder.session.send(text, cancelled: cancel.future)) {
            if (thinking && e is! BuildThinking) {
              thinking = false;
              log.writeln('\n</think>\n');
            }
            switch (e) {
              case BuildText(:final text):
                log.write(text);
              case BuildThinking(:final text):
                if (!thinking) log.write('\n<think>\n');
                thinking = true;
                log.write(text);
              case BuildStepStarted(:final id, :final tool, :final title, :final args):
                tools[tool] = (tools[tool] ?? 0) + 1;
                titles[id] = title;
                // 标题现在是模型写的一句说明，按实际命令认 check。
                if (tool == 'bash' && '${args['command']}'.contains('rucgo check')) checkSteps.add(id);
                log.writeln('\n\n### ▶ $title');
              case BuildStepFinished(:final id, :final result):
                if (checkSteps.contains(id)) {
                  checks++;
                  // 接了 | head 之类时退出码会丢，所以也看输出里有没有报问题。
                  if (!result.ok || RegExp(r'有 \d+ 个问题|编译失败|运行出错').hasMatch(result.text)) checksFailed++;
                }
                if (!result.ok) failedSteps++;
                final body = result.text.length > 3000 ? '${result.text.substring(0, 3000)}…（后略）' : result.text;
                log.writeln('${result.ok ? '' : '**失败** '}```\n$body\n```');
              case BuildTodos(:final items):
                log.writeln('\n[步骤] ${items.map((t) => '${t.done ? '✓' : t.active ? '>' : '○'} ${t.text}').join(' / ')}');
              case BuildAsked():
                asks++;
                asked = e;
                log.writeln('\n[提问] ${e.question} 选项：${e.options.join(' | ')}');
              case BuildDelivered(:final version, :final summary):
                versions = version;
                log.writeln('\n[交付 v$version] $summary');
              case BuildCompacted():
                log.writeln('\n[压缩]');
              case BuildCommitted():
                break;
              case BuildRetrying(:final attempt):
                log.writeln('\n[断线重发 第 $attempt 次]');
              case BuildIdle():
                idle = e;
            }
          }
          if (idle?.error case final err?) {
            error = err;
            log.writeln('\n[错误] $err');
            break;
          }
          if (asked != null && asks <= 5) {
            next = answer(asked);
          } else if (versions == 0 && continues < 2 && !stopped) {
            // 没交付就停下了（到了轮数上限，或自己停了）：像用户那样说一声继续。
            continues++;
            next = '继续';
          }
        }
      } catch (e, s) {
        error = '$e';
        log.writeln('\n[异常] $e\n$s');
      } finally {
        timer.cancel();
      }
      final seconds = DateTime.now().difference(started).inSeconds;
      final draft = await project.draft();
      for (final MapEntry(:key, :value) in draft.entries) {
        File('${dir.path}/app/$key')
          ..createSync(recursive: true)
          ..writeAsStringSync(value);
      }
      File('${dir.path}/transcript.md').writeAsStringSync(log.toString());
      File('${dir.path}/history.json').writeAsStringSync(const JsonEncoder.withIndent(' ')
          .convert([for (final m in builder.session.history) m.toJson(withReasoning: true)]));
      final result = <String, Object?>{
        'id': id,
        'request': request,
        'delivered': versions > 0,
        'versions': versions,
        'requests': model.requests,
        'promptTokens': model.prompt,
        'completionTokens': model.completion,
        'maxPrompt': model.maxPrompt,
        'tools': tools,
        'checks': checks,
        'checksFailed': checksFailed,
        'failedSteps': failedSteps,
        'asks': asks,
        'seconds': seconds,
        'timedOut': stopped,
        'error': error,
        'files': draft.keys.toList()..sort(),
      };
      results.add(result);
      File('${out.path}/summary.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert(results));
      File('${out.path}/report.md').writeAsStringSync(_report(config.model, results));
      // ignore: avoid_print
      print('EVAL| $id 交付=${versions > 0} 请求=${model.requests} 用时=${seconds}s 错误=${error ?? '-'}');
      builder.dispose();
      container.dispose();
      tmp.deleteSync(recursive: true);
    }
  }, skip: key == null ? '没给 EVAL_API_KEY' : false);
}

String _report(String model, List<Map<String, Object?>> rows) {
  final b = StringBuffer('# 写应用评测（$model）\n\n')
    ..writeln('| 需求 | 交付 | 请求 | 输入 tok | 输出 tok | 最长输入 | 检查 失败/总 | 失败步骤 | 提问 | 用时 | 错误 |')
    ..writeln('|---|---|---|---|---|---|---|---|---|---|---|');
  for (final r in rows) {
    b.writeln('| ${r['id']} | ${r['delivered'] == true ? 'v${r['versions']}' : '✗'} | ${r['requests']} | '
        '${r['promptTokens']} | ${r['completionTokens']} | ${r['maxPrompt']} | ${r['checksFailed']}/${r['checks']} | '
        '${r['failedSteps']} | ${r['asks']} | ${r['seconds']}s${r['timedOut'] == true ? '（超时）' : ''} | '
        '${(r['error'] as String?)?.replaceAll('|', '/').replaceAll('\n', ' ') ?? ''} |');
  }
  final done = rows.where((r) => r['delivered'] == true).length;
  b.writeln('\n交付 $done/${rows.length}。');
  return b.toString();
}

/// 评测里没有别的应用可调。
class _NoActions implements AppActions {
  @override
  Future<Map<String, ExportedAction>?> actionsOf(String app) async => null;

  @override
  Future<({bool known, Object? result})> run(String app, String name, Object? input) async => (known: true, result: null);
}
