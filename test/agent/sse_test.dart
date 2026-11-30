import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/sse.dart';

Stream<List<int>> _bytes(List<List<int>> chunks) => Stream.fromIterable(chunks);

String _chunk(Map<String, Object?> delta, {String? finish}) => 'data: ${jsonEncode({
      'choices': [
        {'index': 0, 'delta': delta, 'finish_reason': finish},
      ],
    })}\n\n';

void main() {
  group('sseData', () {
    test('一个汉字的字节被切在两块里也能解对', () async {
      final bytes = utf8.encode('data: 你好\n\n');
      // 「你」的三个字节拆开。
      final events = await sseData(_bytes([bytes.sublist(0, 7), bytes.sublist(7)])).toList();
      expect(events, ['你好']);
    });

    test('多行 data 用换行拼起来，注释与别的字段跳过', () async {
      final text = ': keep-alive\nevent: message\ndata: a\ndata: b\nid: 1\n\ndata:c\n\n';
      expect(await sseData(_bytes([utf8.encode(text)])).toList(), ['a\nb', 'c']);
    });

    test('流在最后一个空行之前断开，已收齐的那条照样给出', () async {
      expect(await sseData(_bytes([utf8.encode('data: x')])).toList(), ['x']);
    });
  });

  group('parseChatStream', () {
    test('正文增量依次给出，结尾没有工具调用', () async {
      final out = await parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'role': 'assistant', 'content': null}}]}),
        jsonEncode({'choices': [{'delta': {'content': '明天'}}]}),
        jsonEncode({'choices': [{'delta': {'content': '有课'}, 'finish_reason': 'stop'}]}),
        // 用量统计那一块没有 choices。
        jsonEncode({'choices': [], 'usage': {'total_tokens': 3}}),
        '[DONE]',
      ])).toList();
      expect([for (final d in out) if (d is TextDelta) d.text], ['明天', '有课']);
      final end = out.last as TurnEnd;
      expect(end.toolCalls, isEmpty);
      expect(end.finishReason, 'stop');
    });

    test('推理过程（reasoning_content）单独给出，不混进正文', () async {
      final out = await parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'reasoning_content': '先看', 'content': null}}]}),
        jsonEncode({'choices': [{'delta': {'reasoning_content': '课表'}}]}),
        jsonEncode({'choices': [{'delta': {'content': '明天有课'}, 'finish_reason': 'stop'}]}),
      ])).toList();
      expect([for (final d in out) if (d is ReasoningDelta) d.text], ['先看', '课表']);
      expect([for (final d in out) if (d is TextDelta) d.text], ['明天有课']);
    });

    test('推理过程写在 reasoning 字段里的服务也认；两个字段都有时只算一次', () async {
      final out = await parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'reasoning': '先看'}}]}),
        jsonEncode({'choices': [{'delta': {'reasoning_content': '课表', 'reasoning': '课表'}}]}),
        jsonEncode({'choices': [{'delta': {'content': '有课'}, 'finish_reason': 'stop'}]}),
      ])).toList();
      expect([for (final d in out) if (d is ReasoningDelta) d.text], ['先看', '课表']);
    });

    test('工具调用开了头就说一声，每个调用一次', () async {
      final out = await parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'id': 'a', 'function': {'name': 'x', 'arguments': ''}}]}}]}),
        jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'function': {'arguments': '{}'}}]}}]}),
        jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 1, 'id': 'b', 'function': {'name': 'y', 'arguments': '{}'}}]}}]}),
      ])).toList();
      expect(out.whereType<ToolCallsBegun>(), hasLength(2));
      expect(out.first, isA<ToolCallsBegun>());
    });

    test('工具调用按 index 归拢：标识与名字只在第一块，参数分段到达', () async {
      final out = await parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'tool_calls': [
          {'index': 0, 'id': 'call_a', 'type': 'function', 'function': {'name': 'day_overview', 'arguments': ''}},
        ]}}]}),
        jsonEncode({'choices': [{'delta': {'tool_calls': [
          {'index': 1, 'id': 'call_b', 'function': {'name': 'card_overview', 'arguments': ''}},
        ]}}]}),
        jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'function': {'arguments': '{"date":'}}]}}]}),
        jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'function': {'arguments': '"2026-12-01"}'}}]}}]}),
        jsonEncode({'choices': [{'delta': {}, 'finish_reason': 'tool_calls'}]}),
      ])).toList();
      final end = out.whereType<TurnEnd>().single;
      expect(out.last, same(end));
      expect([for (final c in end.toolCalls) c.id], ['call_a', 'call_b']);
      expect(end.toolCalls[0].arguments, '{"date":"2026-12-01"}');
      // 不带参数的调用补成空对象。
      expect(end.toolCalls[1].arguments, '{}');
    });

    test('流里的错误对象原样报出服务端的话', () async {
      final stream = parseChatStream(Stream.fromIterable([
        jsonEncode({'error': {'message': 'Insufficient Balance', 'type': 'invalid_request_error'}}),
      ]));
      await expectLater(stream.toList(), throwsA(isA<LlmError>().having((e) => e.message, 'message', 'Insufficient Balance')));
    });

    test('工具调用缺 index 时报错，不猜', () async {
      final stream = parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'tool_calls': [{'id': 'x', 'function': {'name': 'f'}}]}}]}),
      ]));
      await expectLater(stream.toList(), throwsA(isA<LlmError>()));
    });

    test('拼完仍缺名字的调用报错', () async {
      final stream = parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'tool_calls': [{'index': 0, 'id': 'x'}]}}]}),
      ]));
      await expectLater(stream.toList(), throwsA(isA<LlmError>().having((e) => e.message, 'message', contains('名称'))));
    });
  });

  group('LlmClient', () {
    test('流式请求：带上工具与 stream，正文与工具调用都解出来', () async {
      final adapter = _Adapter((options) {
        final body = jsonDecode(options.data as String) as Map<String, dynamic>;
        expect(options.uri.toString(), 'https://api.example.com/v1/chat/completions');
        expect(options.headers['Authorization'], 'Bearer sk-test');
        expect(body['stream'], true);
        expect(body['tool_choice'], 'auto');
        expect((body['tools'] as List).single['function']['name'], 'ping');
        return ResponseBody.fromString(
          '${_chunk({'content': '好'})}${_chunk({'tool_calls': [{'index': 0, 'id': 'c1', 'function': {'name': 'ping', 'arguments': '{}'}}]}, finish: 'tool_calls')}data: [DONE]\n\n',
          200,
        );
      });
      final client = LlmClient(
        const LlmConfig(baseUrl: 'https://api.example.com/v1/', apiKey: 'sk-test', model: 'm'),
        dio: Dio()..httpClientAdapter = adapter,
      );
      final out = await client
          .stream(const [ChatMessage.user('hi')], const [ToolSpec(name: 'ping', description: '', parameters: {})],
              cancelled: Completer<void>().future)
          .toList();
      expect((out.first as TextDelta).text, '好');
      expect((out.last as TurnEnd).toolCalls.single.name, 'ping');
    });

    // 思考强度按各家的官方写法给；认不出的服务、文档里不支持思考的模型什么都不加。
    const ds = 'https://api.deepseek.com', ali = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
    const oa = 'https://api.openai.com/v1', other = 'https://api.example.com/v1';
    for (final (url, model, effort, expected) in <(String, String, ThinkingEffort, Map<String, Object?>)>[
      (ds, 'deepseek-flash', ThinkingEffort.auto, {}),
      (ds, 'deepseek-flash', ThinkingEffort.low, {'thinking': {'type': 'enabled'}, 'reasoning_effort': 'low'}),
      (ds, 'deepseek-v4-pro', ThinkingEffort.medium, {'thinking': {'type': 'enabled'}, 'reasoning_effort': 'high'}),
      (ds, 'deepseek-v4-pro', ThinkingEffort.high, {'thinking': {'type': 'enabled'}, 'reasoning_effort': 'max'}),
      (ali, 'qwen-plus', ThinkingEffort.auto, {}),
      (ali, 'qwen-plus', ThinkingEffort.low, {'enable_thinking': true, 'thinking_budget': 4096}),
      (ali, 'qwen3.8-flash', ThinkingEffort.medium, {'enable_thinking': true, 'thinking_budget': 16384}),
      (ali, 'qwen4-max', ThinkingEffort.high, {'enable_thinking': true, 'thinking_budget': 32768}),
      (ali, 'qwen-max', ThinkingEffort.high, {}),
      (ali, 'qwen-turbo', ThinkingEffort.low, {}),
      (oa, 'gpt-5.4-mini', ThinkingEffort.low, {'reasoning_effort': 'low'}),
      (oa, 'gpt-5.5', ThinkingEffort.medium, {'reasoning_effort': 'medium'}),
      (oa, 'o4-mini', ThinkingEffort.high, {'reasoning_effort': 'high'}),
      (oa, 'gpt-4.1', ThinkingEffort.high, {}),
      (other, 'llama-4', ThinkingEffort.high, {}),
      (other, 'gpt-5.5', ThinkingEffort.high, {'reasoning_effort': 'high'}),
    ]) {
      test('思考强度：$url $model ${effort.name}', () async {
        Map<String, dynamic>? sent;
        final client = LlmClient(
          LlmConfig(baseUrl: url, apiKey: 'k', model: model, thinking: effort),
          dio: Dio()
            ..httpClientAdapter = _Adapter((options) {
              sent = jsonDecode(options.data as String) as Map<String, dynamic>;
              return ResponseBody.fromString('${_chunk({'content': '好'}, finish: 'stop')}data: [DONE]\n\n', 200);
            }),
        );
        await client.stream(const [ChatMessage.user('hi')], const [], cancelled: Completer<void>().future).toList();
        const known = {'thinking', 'reasoning_effort', 'enable_thinking', 'thinking_budget'};
        expect({for (final e in sent!.entries) if (known.contains(e.key)) e.key: e.value}, expected);
      });
    }

    // DeepSeek 思考模式：带工具的请求里少了历史回复的推理过程会报 400。百炼同样从这个
    // 字段读回推理过程。别的服务不认它，带上可能报 400。
    for (final (url, echoes) in [
      ('https://api.deepseek.com', true),
      ('https://dashscope.aliyuncs.com/compatible-mode/v1', true),
      ('https://api.openai.com/v1', false),
      ('https://api.example.com/v1', false),
    ]) {
      test('历史回复的推理过程只发给要它的服务：$url', () async {
        Map<String, dynamic>? sent;
        final client = LlmClient(
          LlmConfig(baseUrl: url, apiKey: 'k', model: 'm'),
          dio: Dio()
            ..httpClientAdapter = _Adapter((options) {
              sent = jsonDecode(options.data as String) as Map<String, dynamic>;
              return ResponseBody.fromString('${_chunk({'content': '好'}, finish: 'stop')}data: [DONE]\n\n', 200);
            }),
        );
        const call = ToolCall(id: 'c1', name: 'ping', arguments: '{}');
        await client.stream(const [
          ChatMessage.user('hi'),
          ChatMessage.assistant('', toolCalls: [call], reasoning: '要先 ping'),
          ChatMessage.tool(callId: 'c1', content: '{}'),
        ], const [ToolSpec(name: 'ping', description: '', parameters: {})], cancelled: Completer<void>().future).toList();
        final assistant = (sent!['messages'] as List)[1] as Map<String, dynamic>;
        expect(assistant['reasoning_content'], echoes ? '要先 ping' : null);
        expect(assistant.containsKey('reasoning_content'), echoes);
      });
    }

    test('非 200 时读出响应体里服务端的原话', () async {
      final client = LlmClient(
        const LlmConfig(baseUrl: 'https://api.example.com/v1', apiKey: 'bad', model: 'm'),
        dio: Dio()
          ..httpClientAdapter = _Adapter((_) => ResponseBody.fromString(
              jsonEncode({'error': {'message': 'Incorrect API key provided'}}), 401)),
      );
      await expectLater(
        client.stream(const [ChatMessage.user('hi')], const [], cancelled: Completer<void>().future).toList(),
        throwsA(isA<LlmError>()
            .having((e) => e.status, 'status', 401)
            .having((e) => e.message, 'message', 'Incorrect API key provided')),
      );
    });

    test('模型清单按名字排好', () async {
      final client = LlmClient(
        const LlmConfig(baseUrl: 'https://api.example.com/v1', apiKey: 'k', model: ''),
        dio: Dio()
          ..httpClientAdapter = _Adapter((options) {
            expect(options.uri.path, '/v1/models');
            return ResponseBody.fromString(jsonEncode({'data': [{'id': 'b'}, {'id': 'a'}]}), 200);
          }),
      );
      expect(await client.models(), ['a', 'b']);
    });
  });

  group('用量与超长', () {
    test('用量在最后单独一块（choices 为空），读进 TurnEnd', () async {
      final out = await parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'content': '好'}, 'finish_reason': 'stop'}], 'usage': null}),
        jsonEncode({'choices': [], 'usage': {'prompt_tokens': 1200, 'completion_tokens': 30, 'total_tokens': 1230}}),
        '[DONE]',
      ])).toList();
      final end = out.last as TurnEnd;
      expect(end.usage!.promptTokens, 1200);
      expect(end.usage!.total, 1230);
    });

    test('服务端接受了参数却没报用量：照常结束，用量为空', () async {
      final out = await parseChatStream(Stream.fromIterable([
        jsonEncode({'choices': [{'delta': {'content': '好'}, 'finish_reason': 'stop'}]}),
        '[DONE]',
      ])).toList();
      expect((out.last as TurnEnd).usage, isNull);
    });

    test('流里的错误带上代码；超长按代码或各家原话认', () async {
      final stream = parseChatStream(Stream.fromIterable([
        jsonEncode({'error': {'message': 'too long', 'code': 'context_length_exceeded'}}),
      ]));
      await expectLater(stream.toList(), throwsA(isA<LlmError>().having((e) => e.contextOverflow, 'overflow', true)));
      expect(
          const LlmError("This model's maximum context length is 65536 tokens. However, you requested 73149 tokens")
              .contextOverflow,
          true);
      expect(const LlmError('<400> InternalError.Algo.InvalidParameter: Range of input length should be [1, 129024]')
          .contextOverflow, true);
      expect(const LlmError('Insufficient Balance', status: 402).contextOverflow, false);
    });

    test('非 200 的响应体里的错误代码也带上', () async {
      final adapter = _Adapter((_) => ResponseBody.fromString(
          jsonEncode({'error': {'message': 'x', 'code': 'context_length_exceeded'}}), 400));
      final client = LlmClient(
        const LlmConfig(baseUrl: 'https://api.openai.com/v1', apiKey: 'sk', model: 'gpt-5.4-mini'),
        dio: Dio()..httpClientAdapter = adapter,
      );
      await expectLater(
        client.stream(const [ChatMessage.user('hi')], const [], cancelled: Completer<void>().future).toList(),
        throwsA(isA<LlmError>().having((e) => e.code, 'code', 'context_length_exceeded').having((e) => e.status, 'status', 400)),
      );
    });

    test('stream_options 只对文档里写了的三家预设带，其余不带', () async {
      Future<Object?> options(String baseUrl) async {
        Object? sent = 'absent';
        final adapter = _Adapter((o) {
          final body = jsonDecode(o.data as String) as Map<String, dynamic>;
          sent = body.containsKey('stream_options') ? body['stream_options'] : 'absent';
          return ResponseBody.fromString('${_chunk({'content': '好'}, finish: 'stop')}data: [DONE]\n\n', 200);
        });
        final client = LlmClient(LlmConfig(baseUrl: baseUrl, apiKey: 'sk', model: 'm'), dio: Dio()..httpClientAdapter = adapter);
        await client.stream(const [ChatMessage.user('hi')], const [], cancelled: Completer<void>().future).toList();
        return sent;
      }

      for (final url in ['https://api.openai.com/v1', 'https://api.deepseek.com', 'https://dashscope.aliyuncs.com/compatible-mode/v1']) {
        expect(await options(url), {'include_usage': true}, reason: url);
      }
      expect(await options('https://api.example.com/v1'), 'absent');
    });

    test('上下文窗口取模型清单里那一项的字段；没写为空', () async {
      final adapter = _Adapter((_) => ResponseBody.fromString(
          jsonEncode({
            'data': [
              {'id': 'a', 'context_length': 131072},
              {'id': 'b'},
              {'id': 'c', 'max_model_len': 32768},
            ],
          }),
          200));
      Future<int?> window(String model) =>
          LlmClient(LlmConfig(baseUrl: 'https://api.example.com/v1', apiKey: 'sk', model: model),
                  dio: Dio()..httpClientAdapter = adapter)
              .contextWindow();
      expect(await window('a'), 131072);
      expect(await window('b'), isNull);
      expect(await window('c'), 32768);
      expect(await window('missing'), isNull);
    });
  });

  test('历史消息的编码：只有工具调用的回复 content 为 null，工具结果带调用标识', () {
    const call = ToolCall(id: 'c1', name: 'f', arguments: '{}');
    expect(const ChatMessage.assistant('', toolCalls: [call]).toJson(), {
      'role': 'assistant',
      'content': null,
      'tool_calls': [call.toJson()],
    });
    expect(const ChatMessage.tool(callId: 'c1', content: '{}').toJson(),
        {'role': 'tool', 'content': '{}', 'tool_call_id': 'c1'});
  });
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);

  final ResponseBody Function(RequestOptions options) respond;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<List<int>>? requestStream, Future<void>? cancelFuture) async =>
      respond(options);

  @override
  void close({bool force = false}) {}
}
