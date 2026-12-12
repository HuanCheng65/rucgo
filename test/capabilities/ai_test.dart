// ai.generate：固定说明在最前、结构化输出分档与降档、改一轮、工具交回应用、额度、流式。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/ai.dart';
import 'package:rucgo/capabilities/registry.dart';

class _Caller implements CapabilityCaller {
  _Caller([this.id = 'app:test']);

  @override
  final String id;
  @override
  String get name => 'test';
  @override
  Set<String> get scopes => const {'ai'};

  @override
  Future<bool> confirm(Capability capability, String summary) async => true;
}

typedef _Request = ({List<ChatMessage> messages, List<ToolSpec> tools, Object? choice, Map<String, Object?> extra});

/// 按顺序交出准备好的回答；每次请求记下来。
class _Model implements AiModel {
  _Model(this.replies);

  final List<Object> replies;
  final requests = <_Request>[];

  @override
  Stream<ChatDelta> generate(
    List<ChatMessage> messages,
    List<ToolSpec> tools, {
    required Future<void> cancelled,
    Object? toolChoice,
    Map<String, Object?> extra = const {},
  }) async* {
    requests.add((messages: messages, tools: tools, choice: toolChoice, extra: extra));
    switch (replies.removeAt(0)) {
      case final LlmError e:
        throw e;
      case final String text:
        for (final piece in text.split('|')) {
          yield TextDelta(piece);
        }
        yield const TurnEnd(toolCalls: [], finishReason: 'stop');
      case final List<ToolCall> calls:
        yield TurnEnd(toolCalls: calls, finishReason: 'tool_calls');
    }
  }
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('ai_test'));
  tearDown(() => dir.deleteSync(recursive: true));

  const llm = LlmConfig(baseUrl: 'https://example.com', apiKey: 'k', model: 'm');

  (CapabilityRegistry, _Model) setup(List<Object> replies, {int limit = 50, Map<String, String> images = const {}}) {
    final model = _Model(replies);
    final service = AiService(
      config: () async => llm,
      store: AiStore(() async => dir),
      model: (_) => model,
      now: () => DateTime(2026, 12, 12, 9, 30),
      dailyLimit: limit,
      images: (caller, id) async => images[id],
    );
    return (CapabilityRegistry(aiCapabilities(service)), model);
  }

  Future<String?> code(Future<Object?> f) async {
    try {
      await f;
      return null;
    } on CapabilityError catch (e) {
      return e.code;
    }
  }

  test('文字：固定说明在最前、应用的 system 其次、时间再后；流式一段段送出', () async {
    final (registry, model) = setup(['你|好']);
    final pieces = <Object?>[];
    final r = await withCapabilityEmit(
      pieces.add,
      () => registry.call('ai.generate', {
        'system': '你是取件码助手',
        'messages': [
          {'role': 'user', 'content': '你好'},
        ],
      }, _Caller()),
    ) as Map;
    expect(r['text'], '你好');
    expect(r['session'], isA<String>());
    expect(pieces, [
      {'text': '你'},
      {'text': '好'},
    ]);
    final sent = model.requests.single;
    expect(sent.messages[0].content, aiPreamble);
    expect(sent.messages[1].content, '你是取件码助手');
    expect(sent.messages[2].content, startsWith('此刻：2026-12-12 星期六 09:30'));
    expect(sent.messages[3].content, '你好');
    expect(sent.extra, isEmpty);
  });

  test('结构化：先用 json_schema（strict，可选字段可为 null），按形状返回', () async {
    final (registry, model) = setup(['{"code": "3-2-1", "place": null}']);
    final r = await registry.call('ai.generate', {
      'messages': [
        {'role': 'user', 'content': 'x'},
      ],
      'output': {'code': 'string', 'place': 'string?'},
    }, _Caller()) as Map;
    expect(r['output'], {'code': '3-2-1', 'place': null});
    final format = model.requests.single.extra['response_format'] as Map;
    expect(format['type'], 'json_schema');
    final schema = (format['json_schema'] as Map)['schema'] as Map;
    expect(schema['required'], ['code', 'place']);
    expect(schema['additionalProperties'], false);
    expect(((schema['properties'] as Map)['place'] as Map)['type'], ['string', 'null']);
  });

  test('服务不认 json_schema：降到强制工具一档，记住，下次直接用', () async {
    final (registry, model) = setup([
      const LlmError('response_format not supported', status: 400),
      [const ToolCall(id: 'c1', name: 'answer', arguments: '{"value": "8-1-2"}')],
      [const ToolCall(id: 'c2', name: 'answer', arguments: '{"value": "9-9-9"}')],
    ]);
    Future<Object?> ask() => registry.call('ai.generate', {
          'messages': [
            {'role': 'user', 'content': 'x'},
          ],
          'output': 'string',
        }, _Caller());
    expect((await ask() as Map)['output'], '8-1-2');
    expect(model.requests[1].extra, isEmpty);
    expect(model.requests[1].tools.single.name, 'answer');
    expect(model.requests[1].choice, {
      'type': 'function',
      'function': {'name': 'answer'},
    });
    expect((await ask() as Map)['output'], '9-9-9');
    expect(model.requests, hasLength(3), reason: '第二次没再试 json_schema');
    expect(jsonDecode(File('${dir.path}/ai.json').readAsStringSync())['tiers'], {'https://example.com|m': 'tool'});
  });

  test('只靠说明的一档：形状写在最后一条之前，回答里带的话和代码块去掉', () async {
    final (registry, model) = setup([
      const LlmError('bad', status: 400),
      const LlmError('bad', status: 400),
      const LlmError('bad', status: 400),
      '好的，结果如下：\n```json\n{"n": 3}\n```',
    ]);
    final r = await registry.call('ai.generate', {
      'messages': [
        {'role': 'user', 'content': 'x'},
      ],
      'output': {'n': 'number'},
    }, _Caller()) as Map;
    expect(r['output'], {'n': 3});
    final last = model.requests.last.messages;
    expect(last[last.length - 2].content, contains('{n: number}'));
    expect(last.last.content, 'x');
  });

  test('形状不对：让模型改一次；还不对报 invalid', () async {
    final (registry, model) = setup(['{"n": "三"}', '{"n": 3}', '{"n": "三"}', '{}']);
    Future<Object?> ask() => registry.call('ai.generate', {
          'messages': [
            {'role': 'user', 'content': 'x'},
          ],
          'output': {'n': 'number'},
        }, _Caller());
    expect((await ask() as Map)['output'], {'n': 3});
    expect(model.requests[1].messages.last.content, contains('结果.n 应该是数字'));
    expect(await code(ask()), CapabilityError.invalid);
  });

  test('应用的工具：调用交回应用；带 session 接着问不另算次数；参数不是对象的包一层', () async {
    final (registry, model) = setup([
      [const ToolCall(id: 'c1', name: 'search', arguments: '{"input": "图书馆"}')],
      '找到了',
    ], limit: 1);
    final tools = [
      {'name': 'search', 'description': '找地点', 'input': 'string'},
    ];
    final first = await registry.call('ai.generate', {
      'messages': [
        {'role': 'user', 'content': '图书馆在哪'},
      ],
      'tools': tools,
    }, _Caller()) as Map;
    expect(first['toolCalls'], [
      {'id': 'c1', 'name': 'search', 'input': '图书馆', 'wrapped': true},
    ]);
    expect(model.requests.single.tools.single.parameters, {
      'type': 'object',
      'properties': {
        'input': {'type': 'string'},
      },
      'required': ['input'],
    });

    final second = await registry.call('ai.generate', {
      'messages': [
        {'role': 'user', 'content': '图书馆在哪'},
        {'role': 'assistant', 'content': '', 'toolCalls': first['toolCalls']},
        {'role': 'tool', 'toolCallId': 'c1', 'content': {'name': '图书馆'}},
      ],
      'tools': tools,
      'session': first['session'],
    }, _Caller()) as Map;
    expect(second['text'], '找到了');
    final history = model.requests[1].messages;
    expect(history[history.length - 2].toolCalls.single.arguments, '{"input":"图书馆"}');
    expect(history.last.content, '{"name":"图书馆"}');

    // 别的应用拿这个 session 不行；新的一问超了今天的额度。
    expect(
      await code(registry.call('ai.generate', {'messages': [], 'session': first['session']}, _Caller('app:other'))),
      CapabilityError.invalid,
    );
    expect(await code(registry.call('ai.generate', {'messages': []}, _Caller())), CapabilityError.limited);
  });

  test('图：编号换成 data URI；没有这张图报 invalid；没配模型报 not_available', () async {
    final (registry, model) = setup(['一只猫'], images: {'abc': 'data:image/jpeg;base64,AAAA'});
    await registry.call('ai.generate', {
      'messages': [
        {
          'role': 'user',
          'content': [
            {'image': 'abc'},
            '这是什么',
          ],
        },
      ],
    }, _Caller());
    final parts = model.requests.single.messages.last.parts;
    expect((parts[0] as ImagePart).url, 'data:image/jpeg;base64,AAAA');
    expect((parts[1] as TextPart).text, '这是什么');

    expect(
      await code(registry.call('ai.generate', {
        'messages': [
          {
            'role': 'user',
            'content': [
              {'image': 'nope'},
            ],
          },
        ],
      }, _Caller())),
      CapabilityError.invalid,
    );

    final none = CapabilityRegistry(aiCapabilities(AiService(config: () async => null, store: AiStore(() async => dir))));
    expect(await code(none.call('ai.generate', {'messages': []}, _Caller())), CapabilityError.notAvailable);
  });

  test('extractJson：代码块、前后的话', () {
    expect(extractJson('```json\n[1, 2]\n```'), [1, 2]);
    expect(extractJson('结果是 {"a": {"b": 1}} 。'), {
      'a': {'b': 1},
    });
    expect(extractJson('没有'), isNull);
  });
}
