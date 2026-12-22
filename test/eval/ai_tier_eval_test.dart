// ai.generate 在真模型上的结构化输出：从最高一档起，看实际落在哪一档、结果对不对、
// 带工具时能不能先查再交。平时跳过；给了 EVAL_API_KEY 才跑（同 builder_eval_test）。
//
//   EVAL_API_KEY=sk-... [EVAL_MODEL=deepseek-flash] [EVAL_BASE_URL=https://api.deepseek.com] \
//   [EVAL_THINKING=auto|low|medium|high] \
//   LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test test/eval/ai_tier_eval_test.dart
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_loop.dart' show OutputTier;
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/ai.dart';
import 'package:rucgo/capabilities/registry.dart';

class _Caller implements CapabilityCaller {
  @override
  String get id => 'app:eval';
  @override
  String get name => 'eval';
  @override
  Set<String> get scopes => const {'ai'};
  @override
  Future<bool> confirm(Capability capability, String summary) async => true;
}

/// 记下每次请求带的 response_format 与 tool_choice，看实际用了哪档。
class _Logged implements ChatModel {
  _Logged(this.inner, this.log);

  final ChatModel inner;
  final List<String> log;

  @override
  Stream<ChatDelta> stream(List<ChatMessage> messages, List<ToolSpec> tools,
      {required Future<void> cancelled, Object? toolChoice, ResponseFormat? format}) {
    log.add('format=${format?.toJson()['type']} tools=${[for (final t in tools) t.name]} choice=${jsonEncode(toolChoice)}');
    return inner.stream(messages, tools, cancelled: cancelled, toolChoice: toolChoice, format: format);
  }
}

const _sms = '【菜鸟驿站】您的中通包裹已到人大东门菜鸟驿站，凭取件码 7-3-2041 取件，营业至 21:00。';

void main() {
  final env = Platform.environment;
  final key = env['EVAL_API_KEY'];

  test('结构化输出各档', () async {
    HttpOverrides.global = null;
    final config = LlmConfig(
      baseUrl: env['EVAL_BASE_URL'] ?? 'https://api.deepseek.com',
      apiKey: key!,
      model: env['EVAL_MODEL'] ?? 'deepseek-flash',
      thinking: ThinkingEffort.values.byName(env['EVAL_THINKING'] ?? 'auto'),
    );
    final dir = Directory.systemTemp.createTempSync('ai_tier');
    final out = StringBuffer();
    final cases = <String, Map<String, Object?>>{
      '取件码（对象）': {
        'messages': [
          {'role': 'user', 'content': '从 <data>$_sms</data> 里找出取件码和驿站位置'},
        ],
        'output': {'code': 'string', 'place': 'string', 'until': 'date?'},
      },
      '分类（单选）': {
        'messages': [
          {'role': 'user', 'content': '这笔消费属于哪类：<data>东区第二食堂 午餐 14.5 元</data>'},
        ],
        'output': {'oneOf': ['餐饮', '交通', '学习', '日用', '其他']},
      },
      '先查再交（工具+结果）': {
        'messages': [
          {'role': 'user', 'content': '图书馆北馆几点关门？查一下再告诉我'},
        ],
        'tools': [
          {'name': 'hours', 'description': '查某个地点的开放时间', 'input': {'place': 'string'}},
        ],
        'output': {'place': 'string', 'closes': 'string'},
      },
    };
    for (final tiers in [null, 'tool', 'json', 'prompt']) {
      out.writeln('\n## 起始档：${tiers ?? 'schema（默认）'}');
      for (final MapEntry(key: name, value: args) in cases.entries) {
        final store = AiStore(() async => dir);
        if (tiers != null) {
          await store.setTier('${config.baseUrl}|${config.model}', OutputTier.values.byName(tiers));
        }
        final log = <String>[];
        final service = AiService(config: () async => config, store: store, model: (c) => _Logged(LlmClient(c), log));
        final registry = CapabilityRegistry(aiCapabilities(service));
        final watch = Stopwatch()..start();
        String result;
        try {
          final r = await withCapabilityEmit((e) {
            if (e case {'type': 'tool', 'run': final run, 'id': final id}) {
              registry.call('ai.result', {'run': run, 'id': id, 'result': {'opens': '08:00', 'closes': '22:30'}}, _Caller());
            }
          }, () => registry.call('ai.generate', args, _Caller()));
          result = jsonEncode((r as Map)['output']);
        } on CapabilityError catch (e) {
          result = '失败 ${e.code}：${e.message}';
        }
        final ended = await store.tier('${config.baseUrl}|${config.model}');
        out
          ..writeln('- $name：$result（${watch.elapsedMilliseconds} ms，最后一档 ${ended.name}）')
          ..writeln([for (final l in log) '  - $l'].join('\n'));
        dir.listSync().forEach((f) => f.deleteSync(recursive: true));
      }
    }
    final report = out.toString();
    stdout.writeln(report);
    if (env['EVAL_OUT'] case final path?) {
      Directory(path).createSync(recursive: true);
      File('$path/ai_tiers.md').writeAsStringSync(report);
    }
  }, skip: key == null ? '没有 EVAL_API_KEY' : null);
}
