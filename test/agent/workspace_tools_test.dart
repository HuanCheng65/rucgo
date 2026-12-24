// Remi 的工作区：四件文件工具、/skills、太长的结果存进 /work、对话删了 /work 跟着删。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/agent_run.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/agent/code_mode.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/skills.dart';
import 'package:rucgo/agent/tasks/task_log.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/workspace_tools.dart';
import 'package:rucgo/agent/workspace.dart';

import 'fake_data.dart';

/// 交回一大段文字的工具。
class Big extends AgentTool {
  const Big();

  @override
  String get name => 'big_list';
  @override
  String get description => '一大批数据';
  @override
  Map<String, Object?> get parameters => const {'type': 'object'};
  @override
  Set<String> get sites => const {};
  @override
  StepTopic topic(ToolArgs args, ToolContext context) => const CardTopic();

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async =>
      ToolOutput(data: {'items': [for (var i = 0; i < 3000; i++) 'item-$i-xxxxxxxxxx']});
}

Future<String> _shell() async => File('assets/miniapp/shell.js').readAsStringSync();
Future<String> _runtime() async => File('assets/miniapp/runtime.js').readAsStringSync();

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('remi-work'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ToolBox box(ChatWorkspace? ws) => ToolBox(
        [const Big(), ...workspaceTools],
        context: ToolContext(data: FakeData(), refs: RefTable(), now: testNow, workspace: ws),
        codeRuntime: _runtime,
      );

  Future<ToolRun> call(ToolBox b, String name, Map<String, Object?> args) =>
      runTool(b.kernel, ToolInvocation(host: b, call: ToolCall(id: 'c${args.hashCode}', name: name, arguments: jsonEncode(args))));

  String text(ToolRun r) => jsonDecode(r.content) is String ? jsonDecode(r.content) as String : r.content;

  test('读写改跑命令，/work 落在磁盘上', () async {
    final ws = ChatWorkspace(shell: _shell, workDir: '${tmp.path}/w');
    addTearDown(ws.dispose);
    final b = box(ws);

    final wrote = await call(b, 'write', {'path': 'notes/plan.md', 'content': '一\n二\n三\n'});
    expect(wrote.failure, isNull);
    expect(File('${tmp.path}/w/notes/plan.md').readAsStringSync(), '一\n二\n三\n');

    await call(b, 'edit', {
      'path': '/work/notes/plan.md',
      'edits': [
        {'oldText': '二', 'newText': '贰'},
      ],
    });
    expect(File('${tmp.path}/w/notes/plan.md').readAsStringSync(), '一\n贰\n三\n');

    expect(text(await call(b, 'read', {'path': 'notes/plan.md'})), contains('贰'));
    final ls = text(await call(b, 'bash', {'command': 'ls /skills && grep -c . notes/plan.md'}));
    expect(ls, contains('visitor-entry'));
    expect(ls, contains('3'));
  });

  test('图片、Office 文件经过命令不变样', () async {
    final bytes = File('test/fixtures/documents/report.docx').readAsBytesSync();
    Directory('${tmp.path}/w').createSync();
    File('${tmp.path}/w/a.docx').writeAsBytesSync(bytes);
    final ws = ChatWorkspace(shell: _shell, workDir: '${tmp.path}/w');
    addTearDown(ws.dispose);
    final run = await call(box(ws), 'bash', {
      'command': 'cp a.docx /tmp/b.docx && cp /tmp/b.docx c.docx && cat a.docx > d.docx && cat a.docx >> d.docx',
    });
    expect(run.failure, isNull);
    expect(File('${tmp.path}/w/c.docx').readAsBytesSync(), bytes);
    expect(File('${tmp.path}/w/d.docx').readAsBytesSync(), [...bytes, ...bytes]);
  });

  test('/skills 能读不能写，说清楚', () async {
    final ws = ChatWorkspace(shell: _shell);
    addTearDown(ws.dispose);
    final b = box(ws);
    final skill = builtinSkills.first;
    expect(text(await call(b, 'read', {'path': skill.path})), contains('name: ${skill.name}'));
    final denied = await call(b, 'write', {'path': skill.path, 'content': 'x'});
    expect(denied.failure, contains('/skills 是只读的'));
    expect(denied.failure, isNot(contains('参数有误')));
  });

  test('没有工作区：文件工具用不了，长结果原样交回', () async {
    final b = box(null);
    expect((await call(b, 'read', {'path': 'a'})).failure, contains('没有工作区'));
    final big = await call(b, 'big_list', {});
    expect(big.content.length, greaterThan(spillLimit));
    expect(jsonDecode(big.content), contains('items'));
  });

  test('太长的结果存进 /work/results，交回开头和路径', () async {
    final ws = ChatWorkspace(shell: _shell, workDir: '${tmp.path}/w');
    addTearDown(ws.dispose);
    final b = box(ws);
    final run = await call(b, 'big_list', {});
    final j = jsonDecode(run.content) as Map<String, Object?>;
    expect(j['saved'], '/work/results/big_list-1.json');
    expect((j['head'] as String).length, spillHead);
    expect(run.output?.data, isNotNull, reason: '交给界面的结果不变');
    final saved = File('${tmp.path}/w/results/big_list-1.json').readAsStringSync();
    expect((jsonDecode(saved) as Map)['items'], hasLength(3000));

    // 再存一份不覆盖。
    expect((jsonDecode((await call(b, 'big_list', {})).content) as Map)['saved'], '/work/results/big_list-2.json');
  });

  test('run_code：代码里拿到全文，交回的太长也存下', () async {
    final ws = ChatWorkspace(shell: _shell, workDir: '${tmp.path}/w');
    addTearDown(ws.dispose);
    final b = box(ws);
    Future<ToolRun> code(String c) => call(b, runCodeName, {'title': 't', 'code': c});

    final small = await code('const r = await tools.big_list({}); return r.items.length;');
    expect(jsonDecode(small.content), {'result': 3000});

    final big = await code('return await tools.big_list({});');
    expect((jsonDecode(big.content) as Map)['saved'], startsWith('/work/results/run_code-'));

    final rw = await code("await tools.write({path: 'a.txt', content: 'hi'}); return await tools.read({path: 'a.txt'});");
    expect((jsonDecode(rw.content) as Map)['result'], contains('hi'));
  });

  test('删对话、删任务时 /work 一起删', () async {
    final chats = FileChatStore(Directory('${tmp.path}/chats'));
    await chats.putFile('c1', 'a.png', Uint8List(1));
    Directory('${chats.workDir('c1')}/results').createSync(recursive: true);
    await chats.delete('c1');
    expect(Directory(chats.workDir('c1')).existsSync(), isFalse);
    expect(MemoryChatStore().workDir('c1'), isNull);

    final tasks = FileTaskStore(Directory('${tmp.path}/tasks'));
    await tasks.append('t1', ChatTitleEntry(testNow, 'x'));
    Directory(tasks.workDir('t1')).createSync(recursive: true);
    await tasks.delete('t1');
    expect(Directory(tasks.workDir('t1')).existsSync(), isFalse);
  });

  test('系统提示里有做法的索引，与 /skills 里的一一对上', () {
    final prompt = systemPrompt(memory: false);
    for (final s in builtinSkills) {
      expect(prompt, contains('- ${s.name}：${s.description}（${s.path}）'));
      expect(skillFiles()['${s.name}/SKILL.md'], startsWith('---\nname: ${s.name}\ndescription: ${s.description}\n---'));
      expect(s.name, matches(RegExp(r'^[a-z0-9-]+$')));
    }
    expect(prompt, isNot(contains('visitor_book（用 find_tools')));
  });
}
