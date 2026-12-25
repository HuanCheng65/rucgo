/// 用量：请求怎么记、价钱怎么算、什么时候提醒。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/llm_client.dart';
import 'package:rucgo/agent/model_prices.dart';
import 'package:rucgo/agent/model_usage.dart';
import 'package:rucgo/agent/sse.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/model_usage.dart';

import '../support/reminders.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.body, {this.status = 200});

  final Stream<String> Function() body;
  final int status;
  Map<String, dynamic>? sent;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    sent = jsonDecode(options.data as String) as Map<String, dynamic>;
    return ResponseBody(body().map((s) => Uint8List.fromList(utf8.encode(s))), status);
  }

  @override
  void close({bool force = false}) {}
}

String _event(Object json) => 'data: ${jsonEncode(json)}\n\n';
String _text(String s) => _event({
  'choices': [
    {
      'delta': {'content': s},
    },
  ],
});
final _stop = _event({
  'choices': [
    {'delta': <String, Object>{}, 'finish_reason': 'stop'},
  ],
});
String _usage(Map<String, Object> usage) => _event({'choices': <Object>[], 'usage': usage});

const _config = LlmConfig(
  baseUrl: 'https://api.deepseek.com',
  apiKey: 'sk-test',
  model: 'deepseek-flash',
  use: ModelUse(ModelUseKind.chat, 'c1'),
);

final _book = PriceBook.fromJson(jsonDecode(File('assets/model/prices.json').readAsStringSync()));

/// 2026-12-21 是周一。北京时间。
DateTime _beijing(int day, int hour) => DateTime.utc(2026, 12, day, hour - 8);

UsageRecord _record({
  DateTime? at,
  ModelUse use = const ModelUse(ModelUseKind.chat, 'c1'),
  String host = 'api.deepseek.com',
  String model = 'deepseek-flash',
  int input = 1000000,
  int cached = 0,
  int output = 0,
  bool thinking = false,
}) => UsageRecord(
  at: at ?? _beijing(21, 20),
  use: use,
  host: host,
  model: model,
  input: input,
  cached: cached,
  output: output,
  thinking: thinking,
);

void main() {
  group('记账', () {
    test('按服务报的记，命中缓存的分开算', () async {
      final records = <UsageRecord>[];
      final client = LlmClient(
        _config,
        dio: Dio()
          ..httpClientAdapter = _Adapter(
            () => Stream.value(
              '${_text('好')}$_stop${_usage({
                'prompt_tokens': 1000,
                'completion_tokens': 50,
                'prompt_cache_hit_tokens': 900,
                'completion_tokens_details': {'reasoning_tokens': 20},
              })}data: [DONE]\n\n',
            ),
          ),
        meter: records.add,
      );
      await client.stream(const [ChatMessage.user('hi')], const [], cancelled: Completer<void>().future).toList();
      final r = records.single;
      expect((r.input, r.cached, r.output, r.thinking, r.estimated), (100, 900, 50, true, false));
      expect((r.use, r.host, r.model), (const ModelUse(ModelUseKind.chat, 'c1'), 'api.deepseek.com', 'deepseek-flash'));
    });

    test('OpenAI、百炼的缓存命中写在 prompt_tokens_details 里', () {
      final usage = TokenUsage.read({
        'prompt_tokens': 100,
        'completion_tokens': 5,
        'prompt_tokens_details': {'cached_tokens': 64},
      })!;
      expect((usage.cachedTokens, usage.promptTokens), (64, 100));
    });

    test('用户中途停下：没有用量，按字数估', () async {
      final records = <UsageRecord>[];
      final stop = Completer<void>();
      final body = StreamController<String>()..add(_text('一二三四五六七八九十'));
      addTearDown(body.close);
      final client = LlmClient(
        _config,
        dio: Dio()..httpClientAdapter = _Adapter(() => body.stream),
        meter: records.add,
      );
      await expectLater(
        client.stream(const [ChatMessage.user('你好')], const [], cancelled: stop.future).map((d) {
          if (!stop.isCompleted) stop.complete();
          return d;
        }).toList(),
        throwsA(isA<ChatCancelled>()),
      );
      expect(records.single.estimated, isTrue);
      expect(records.single.output, greaterThan(0));
      expect(records.single.input, greaterThan(0));
    });

    test('被拒的请求不记', () async {
      final records = <UsageRecord>[];
      final client = LlmClient(
        _config,
        dio: Dio()..httpClientAdapter = _Adapter(() => Stream.value('{}'), status: 401),
        meter: records.add,
      );
      await expectLater(
        client.stream(const [ChatMessage.user('hi')], const [], cancelled: Completer<void>().future).toList(),
        throwsA(isA<LlmError>()),
      );
      expect(records, isEmpty);
    });

    test('核对动作的请求也要用量、也记', () async {
      final records = <UsageRecord>[];
      final adapter = _Adapter(
        () => Stream.value(
          '${_text('好')}$_stop${_usage({'prompt_tokens': 10, 'completion_tokens': 2})}data: [DONE]\n\n',
        ),
      );
      final client = LlmClient(_config, dio: Dio()..httpClientAdapter = adapter, meter: records.add);
      await client.answer(const [ChatMessage.user('hi')], maxTokens: 16);
      expect(adapter.sent!['stream_options'], {'include_usage': true});
      expect(records.single.tokens, 12);
    });

    test('存进当月的文件，坏掉的一行跳过，过了期的月份删掉', () async {
      final dir = Directory.systemTemp.createTempSync('usage');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/2025-10.jsonl').writeAsStringSync('');
      File('${dir.path}/2025-12.jsonl').writeAsStringSync('');
      final ledger = ModelUsageLog(() async => dir);
      final at = DateTime(2026, 12, 3, 9);
      await ledger.add(_record(at: at, thinking: true));
      File('${dir.path}/2026-12.jsonl').writeAsStringSync('{"t":1\n', mode: FileMode.append);
      await ledger.add(_record(at: at, use: const ModelUse(ModelUseKind.mail)));
      final read = await ledger.month(DateTime(2026, 12));
      expect([for (final r in read) r.use], const [ModelUse(ModelUseKind.chat, 'c1'), ModelUse(ModelUseKind.mail)]);
      expect(read.first.toJson(), _record(at: at, thinking: true).toJson());
      expect(await ledger.first(), DateTime(2025, 12));
    });
  });

  group('价钱', () {
    test('DeepSeek 工作日高峰两倍，周末与平时一倍', () {
      expect(_book.costOf(_record(at: _beijing(21, 20))), 1);
      expect(_book.costOf(_record(at: _beijing(21, 10))), 2);
      expect(_book.costOf(_record(at: _beijing(21, 12))), 1);
      expect(_book.costOf(_record(at: _beijing(20, 10))), 1);
      expect(_book.costOf(_record(input: 0, cached: 1000000)), 0.02);
      expect(_book.costOf(_record(input: 0, output: 1000000)), 4);
    });

    test('思考时输出另有价格；美元的折成人民币；认不出的不算钱', () {
      const ali = 'dashscope.aliyuncs.com';
      expect(_book.costOf(_record(host: ali, model: 'qwen-plus', input: 0, output: 1000000)), 2);
      expect(_book.costOf(_record(host: ali, model: 'qwen-plus', input: 0, output: 1000000, thinking: true)), 8);
      expect(_book.costOf(_record(host: ali, model: 'qwen3.8-flash', input: 0, output: 1000000, thinking: true)), 2.7);
      expect(_book.costOf(_record(host: 'api.openai.com', model: 'gpt-5.4-mini')), closeTo(0.75 * 6.8, 1e-9));
      expect(_book.costOf(_record(host: 'example.com')), isNull, reason: '别家转发的同名模型价格不同');
    });

    test('自己填的价格优先，不按高峰加倍', () {
      final own = _book.withOwn({
        PriceBook.keyOf('api.deepseek.com', 'deepseek-flash'): const ModelPrice(input: 3, cached: 1, output: 9),
      });
      expect(own.costOf(_record(at: _beijing(21, 10))), 3);
    });

    test('调价之后的按新价算，之前的不变', () {
      final book = PriceBook.fromJson({
        'updated': '2027-01-01',
        'usd': 7,
        'models': [
          {
            'host': 'a.com',
            'names': ['m'],
            'since': [
              {'input': 1, 'cached': 1, 'output': 1},
              {'from': '2026-12-22T00:00:00+08:00', 'input': 5, 'cached': 1, 'output': 1},
            ],
          },
        ],
      });
      expect(book.costOf(_record(host: 'a.com', model: 'm', at: _beijing(21, 20))), 1);
      expect(book.costOf(_record(host: 'a.com', model: 'm', at: _beijing(22, 9))), 5);
    });

    test('余额：两个币种都有时给有钱的那个', () {
      final b = parseBalance({
        'is_available': true,
        'balance_infos': [
          {'currency': 'USD', 'total_balance': '0.00'},
          {'currency': 'CNY', 'total_balance': '23.58'},
        ],
      })!;
      expect((b.amount, b.dollars), (23.58, false));
    });
  });

  group('每月用量提醒', () {
    late ProviderContainer container;
    late FakeNotifications port;
    late ModelUsageLog ledger;

    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      final dir = Directory.systemTemp.createTempSync('usage');
      addTearDown(() => dir.deleteSync(recursive: true));
      ledger = ModelUsageLog(() async => dir);
      final prefs = MemoryPrefs();
      port = FakeNotifications();
      container = ProviderContainer(
        overrides: [
          preferencesProvider.overrideWithValue(prefs),
          modelUsageLogProvider.overrideWithValue(ledger),
          priceSourceProvider.overrideWithValue(() async => null),
          assistantClockProvider.overrideWithValue(() => DateTime(2026, 12, 21, 20)),
          reminderSchedulerProvider.overrideWithValue(
            ReminderScheduler(port: port, settings: ReminderSettings(prefs), locale: () => const Locale('zh')),
          ),
        ],
      );
      addTearDown(container.dispose);
    });

    test('到了才发，一个月一档只发一次；换一档重新算', () async {
      await container.read(usageCapProvider.notifier).set(5);
      await ledger.add(_record(input: 3000000));
      await remindOfUsage(container);
      expect(port.shown, isEmpty);

      await ledger.add(_record(input: 2500000, use: const ModelUse(ModelUseKind.task, 't')));
      await remindOfUsage(container);
      await remindOfUsage(container);
      final r = port.shown.single;
      expect((r.title, r.body), ('本月模型用量已达 ¥5', '其中自动运行 ¥2.50'));
      expect(ReminderTarget.decode(r.payload), isA<OpenUsage>());

      await container.read(usageCapProvider.notifier).set(10);
      await remindOfUsage(container);
      expect(port.shown, hasLength(1));
    });

    test('没有通知权限时不算提醒过', () async {
      await container.read(usageCapProvider.notifier).set(5);
      await ledger.add(_record(input: 6000000));
      port.allowed = false;
      await remindOfUsage(container);
      port.allowed = true;
      await remindOfUsage(container);
      expect(port.shown, hasLength(1));
    });
  });

  test('更新渠道上更新的价格表取来就用；旧的不用', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final json = jsonDecode(File('assets/model/prices.json').readAsStringSync()) as Map<String, dynamic>;
    ((json['models'] as List).first as Map)['since'] = [
      {'input': 7, 'cached': 1, 'output': 1},
    ];
    for (final (updated, expected) in [('2099-01-01', 7.0), ('2020-01-01', 1.0)]) {
      final container = ProviderContainer(
        overrides: [
          preferencesProvider.overrideWithValue(MemoryPrefs()),
          priceSourceProvider.overrideWithValue(() async => jsonEncode({...json, 'updated': updated})),
        ],
      );
      addTearDown(container.dispose);
      container.listen(modelPricesProvider, (_, _) {});
      await container.read(modelPricesProvider.future);
      await pumpEventQueue();
      expect((await container.read(modelPricesProvider.future)).costOf(_record()), expected);
    }
  });
}
