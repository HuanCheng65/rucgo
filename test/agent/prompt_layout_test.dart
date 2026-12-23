/// 提示的拼法：开头的资料只写一次、之后只写变化；不在工具列表里的工具怎么让模型知道、在哪一步
/// 附上参数。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/code_mode.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/agent/opening.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/plugins/builtin/memory_plugin.dart';
import 'package:rucgo/systems/portal/identity.dart';

import 'assistant_tools.dart';
import 'fake_data.dart';
import 'prompt_eval/world.dart';

OpeningBlock _memory(Map<String, String> texts) =>
    memoryBlock([for (final MapEntry(:key, :value) in texts.entries) MemoryEntry(id: key, text: value, updated: testNow)]);

ToolBox _box(World world) => ToolBox(
      assistantTools(memory: false, directory: testDirectory),
      deferred: deferredTools(),
      context: contextWith(world.data),
      authorization: testAuthSession(contextWith(world.data).auth),
      codeRuntime: () => File('assets/miniapp/runtime.js').readAsString(),
    );

Future<Map<String, dynamic>> _call(ToolBox box, String name, Map<String, Object?> args) async {
  final run = await box.run(ToolCall(id: name, name: name, arguments: jsonEncode(args)));
  expect(run.failure, isNull, reason: run.content);
  return jsonDecode(run.content) as Map<String, dynamic>;
}

List<Object?> _names(Object? next) => [for (final t in ((next as Map?)?['tools'] as List?) ?? const []) (t as Map)['name']];

void main() {
  group('开头的资料', () {
    OpeningBlock context({Map<String, String>? places = const {'宿舍': '品园3楼'}}) =>
        contextBlock(level: StudyLevel.graduate, organization: '信息学院', places: places);

    test('头一条写全，没变化时之后什么都不带', () {
      final told = ToldOpening();
      final first = told.next([context(), _memory({'mem_1': '常去 B307'})]);
      expect([for (final b in first.opening) b.tag], ['context', 'memory']);
      expect(first.updates, isEmpty);
      final second = told.next([context(), _memory({'mem_1': '常去 B307'})]);
      expect(second.opening, isEmpty);
      expect(second.updates, isEmpty);
    });

    test('改了、加了、删了各写一条，写过的不再写', () {
      final told = ToldOpening()..next([context(), _memory({'mem_1': '常去 B307', 'mem_2': '不吃辣'})]);
      final now = [context(places: const {'宿舍': '品园3楼', '实验室': '立德楼'}), _memory({'mem_1': '常去 B305'})];
      expect(told.next(now).updates, [
        '常用地点「实验室」（新增）：立德楼',
        '记忆 mem_1 改为：常去 B305',
        '记忆 mem_2 已删除，不要再使用',
      ]);
      expect(told.next(now).updates, isEmpty);
    });

    test('没取到不算变化；用户关掉的说一次', () {
      final told = ToldOpening()..next([context(), _memory({'mem_1': '常去 B307'})]);
      expect(told.next([context(places: null), _memory({'mem_1': '常去 B307'})]).updates, isEmpty);
      expect(told.next([context()]).updates, isEmpty, reason: '记忆这次没取到');
      expect(told.next([context(), _memory({'mem_1': '常去 B305'})]).updates, ['记忆 mem_1 改为：常去 B305']);
      expect(told.next([context()], closed: {memoryTag}).updates.single, contains('<memory> 的内容不要再使用'));
      expect(told.next([context()], closed: {memoryTag}).updates, isEmpty);
    });

    test('模型自己改的不再告诉它，之后用户又改的照样说', () {
      final told = ToldOpening()..next([context(), _memory({'mem_1': '常去 B307'})]);
      told.own(memoryTag, 'mem_1', memoryFact('mem_1', '常去 B305'));
      expect(told.next([context(), _memory({'mem_1': '常去 B305'})]).updates, isEmpty);
      expect(told.next([context(), _memory({'mem_1': '常去 B301'})]).updates, ['记忆 mem_1 改为：常去 B301']);
    });

    test('变化太多时重写一份完整的', () {
      final told = ToldOpening()..next([context(), _memory(const {})]);
      final many = told.next([context(), _memory({for (var i = 0; i <= maxUpdates; i++) 'mem_$i': '第 $i 条'})]);
      expect(many.updates, isEmpty);
      expect([for (final b in many.opening) b.tag], ['context', 'memory']);
    });
  });

  group('不在工具列表里的工具', () {
    test('系统提示的目录里每个都有，工具列表里一个都没有', () {
      final system = systemPrompt(memory: false);
      final listed = {for (final s in _box(World()).specs) s.name};
      for (final t in deferredTools()) {
        expect(system, contains(t.name));
        expect(listed, isNot(contains(t.name)));
      }
    });

    test('查到空间时附上 space_book 的参数，一问只附一次', () async {
      final box = _box(World());
      const args = {'date': '2026-12-01', 'from': '16:00', 'to': '18:00'};
      final first = await _call(box, 'space_search', args);
      expect(_names(first['next_tools']), ['space_book']);
      final card = ((first['next_tools'] as Map)['tools'] as List).single as Map;
      expect(card['parameters'], isNotNull);
      expect((first['next_tools'] as Map)['how'], callInCode);
      expect((await _call(box, 'space_search', args))['next_tools'], isNull);
    });

    test('在代码里查的，附在整段代码的结果后面，代码拿到的结果里没有', () async {
      final out = await _call(_box(World()), runCodeName, {
        'title': '查空间',
        'code': 'const r = await tools.space_search({date: "2026-12-01", from: "16:00", to: "18:00"}); return "next_tools" in r;',
      });
      expect(out['result'], isFalse);
      expect(_names(out['next_tools']), ['space_book']);
    });

    test('查办事事项附 hall_fill，填写附 hall_submit；填写说明只在头一次给，只写这张表用得上的', () async {
      final box = _box(World());
      final found = await _call(box, 'hall_search', {'query': '户籍材料'});
      expect(_names(found['next_tools']), ['hall_fill']);
      final id = ((found['matters'] as List).single as Map)['id'];
      final first = await _call(box, 'hall_fill', {'matter': id});
      expect(first['guide'], contains('fields 按栏目 id 传值'));
      expect(first['guide'], isNot(contains('重复表')));
      expect(first['guide'], isNot(contains('附件由用户')));
      expect(_names(first['next_tools']), ['hall_submit']);
      final second = await _call(box, 'hall_fill', {'matter': id, 'fields': {'联系电话': '13800000000'}});
      expect([for (final m in second['missing'] as List) (m as Map)['ask']], ['ask', 'ask'], reason: '缺两项时一次问全');
      final third = await _call(box, 'hall_fill', {'matter': id, 'fields': {'办理事由': '办护照用'}});
      expect(third['missing'], [containsPair('ask', 'ask_user')]);
      expect(second['guide'], isNull);
      expect(second['next_tools'], isNull);
    });

    test('find_tools 写工具名只给那几个，有对应 skill 的附上全文', () async {
      final box = _box(World());
      final visitor = await _call(box, findToolsName, {'query': 'visitor_book'});
      expect([for (final t in visitor['tools'] as List) (t as Map)['name']], ['visitor_book']);
      expect(visitor['guide'], contains('预约访客入校'));
      final two = await _call(box, findToolsName, {'query': 'crowd_now classroom_free'});
      expect([for (final t in two['tools'] as List) (t as Map)['name']], unorderedEquals(['crowd_now', 'classroom_free']));
      expect(two['guide'], isNull);
    });
  });
}
