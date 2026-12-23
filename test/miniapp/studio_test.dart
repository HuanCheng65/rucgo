// 写应用的制作环境：bash、rucgo check/run/test 在 QuickJS 里真跑，试跑时只读能力真调、写操作拦下；
// 项目存储（草稿、版本、回退）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/device/sms.dart';
import 'package:rucgo/capabilities/general/exports.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/exports.dart';
import 'package:rucgo/miniapp/studio/project.dart';
import 'package:rucgo/miniapp/studio/sandbox.dart';
import 'package:rucgo/miniapp/browser/web_devtool.dart' show WebAction, WebGate;
import 'package:rucgo/miniapp/studio/devtool.dart';
import 'package:rucgo/miniapp/studio/studio.dart';
import 'package:rucgo/miniapp/studio/types.dart';
import 'package:rucgo/workspace/workspace.dart';

class _Inbox implements SmsInbox {
  @override
  Future<void> unwatch(String app) async {}

  @override
  Future<void> watch(String app, List<String> keywords) async {}

  @override
  Future<bool> ensurePermission() async => true;

  @override
  Future<List<SmsMessage>> list({DateTime? since, required int limit}) async {
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    return [
      SmsMessage(
        id: '1',
        from: '106',
        body: '【丰巢】您的快递已存入知行楼3号丰巢柜，取件码12345678，请于${tomorrow.month}月${tomorrow.day}日18:00前取件。',
        at: DateTime.now().subtract(const Duration(hours: 1)),
      ),
    ];
  }
}

/// 试跑不该真发通知：走到这里就是沙盒漏了。
class _NoNotify implements CallerNotifier {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('试跑时发了真通知');
}

Map<String, String> _files(String dir) => {
      for (final f in Directory(dir).listSync().whereType<File>())
        f.path.substring(dir.length + 1): f.readAsStringSync(),
    };

class _Gate implements WebGate {
  String? refusal = '没做：核对认为用户的话没有授权这一步。';
  final asked = <WebAction>[];

  @override
  Future<String?> allow(WebAction action) async {
    asked.add(action);
    return refusal;
  }

  @override
  void done(WebAction action) {}
}

void main() {
  late Directory tmp;
  late CapabilityRegistry registry;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('studio');
    registry = CapabilityRegistry([
      ...storeCapabilities(CallerStores(() async => tmp)),
      ...notifyCapabilities(_NoNotify()),
      ...smsCapabilities(_Inbox()),
      ...tileCapabilities(TileStore(() async => tmp)),
      ...exportCapabilities(ExportStore(() async => tmp), MiniAppActions(() => registry)),
    ]);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// 草稿放进临时文件夹，挂在 /app：和手机上一样走真实文件夹。
  Future<MiniStudio> open(Map<String, String> project, {bool types = false}) async {
    final sdk = (jsonDecode(File('assets/miniapp/sdk.json').readAsStringSync()) as Map).cast<String, String>();
    final p = AppProject(Directory('${tmp.path}/project'));
    for (final MapEntry(:key, :value) in project.entries) {
      await p.write(key, value);
    }
    return MiniStudio.start(
      shell: File('assets/miniapp/shell.js').readAsStringSync(),
      runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
      sandbox: StudioSandbox(registry, appId: 'parcels'),
      app: DirMount('/app', await p.draftPath(), limits: AppProject.limits),
      sdk: sdk,
      docs: {'capabilities.md': '# 能力目录\n'},
      uiProps: File('assets/miniapp/ui-props.json').readAsStringSync(),
      types: types
          ? await TypeChecker.start(
              tsc: File('assets/miniapp/tsc/tsc.js').readAsStringSync(),
              libs: File('assets/miniapp/tsc/libs.json').readAsStringSync(),
            )
          : null,
    );
  }

  test('bash：常用命令、写进草稿文件夹、只读目录、不开放的命令、死循环', () async {
    final sw = Stopwatch()..start();
    final s = await open(_files('miniapps/examples/parcels'));
    // ignore: avoid_print
    print('制作环境启动 ${sw.elapsedMilliseconds} ms');
    addTearDown(s.dispose);

    final ls = await s.exec('ls');
    expect(ls.exitCode, 0);
    expect(ls.stdout, contains('App.tsx'));

    // 草稿可以放 /tmp：一开始就有这个目录。
    final scratch = await s.exec('cd /tmp && echo hi > a.txt && cat /tmp/a.txt');
    expect((scratch.exitCode, scratch.stdout.trim()), (0, 'hi'));

    sw.reset();
    final grep = await s.exec("grep -c 'stored' App.tsx");
    // ignore: avoid_print
    print('grep 一次 ${sw.elapsedMilliseconds} ms');
    expect(int.parse(grep.stdout.trim()), greaterThan(0));

    final edit = await s.exec("sed -i 's/取快递/拿快递/' app.json && echo '// x' > note.ts && rm parse.test.ts");
    expect(edit.exitCode, 0, reason: edit.text);
    expect(edit.wrote, ['/app']);
    final draft = await AppProject(Directory('${tmp.path}/project')).draft();
    expect(draft['app.json'], contains('拿快递'));
    expect(draft['note.ts'], '// x\n');
    expect(draft.containsKey('parse.test.ts'), isFalse);

    final ro = await s.exec('echo x > /sdk/rucgo.ts');
    expect(ro.stderr, contains('/sdk 是只读的'));
    // 草稿文件夹的规矩：点开头的名字、出文件夹都不行。
    expect((await s.exec('echo x > .env')).exitCode, isNot(0));
    expect((await s.exec('cat /app/../../etc/passwd')).exitCode, isNot(0));
    expect(File('${tmp.path}/project/draft/.env').existsSync(), isFalse);
    expect((await s.exec('head -n 1 /sdk/rucgo.ts')).stdout, contains('SDK'));

    expect((await s.exec('curl https://example.com')).exitCode, isNot(0));

    sw.reset();
    final loop = await s.exec('while true; do :; done');
    // ignore: avoid_print
    print('死循环被挡住 ${sw.elapsedMilliseconds} ms');
    expect(loop.exitCode, isNot(0));
    expect((await s.exec('echo 还能用')).stdout, contains('还能用'));
  });

  test('rucgo check：试画首页，只读能力真调、写操作拦下', () async {
    final s = await open(_files('miniapps/examples/parcels'), types: true);
    addTearDown(s.dispose);
    final sw = Stopwatch()..start();
    final r = await s.exec('rucgo check');
    // ignore: avoid_print
    print('check ${sw.elapsedMilliseconds} ms\n${r.text}');
    expect(r.exitCode, 0, reason: r.text);
    expect(r.stdout, contains('检查通过'));
    expect(r.stdout, contains('首页界面大纲'));
    expect(r.stdout, contains('Page「取快递」'));
    // 读了假短信，画出了那件快递。
    expect(r.stdout, contains('12345678'));
    expect(r.stdout, contains('短信：含'));

    // 类型错误：传错参数类型。
    await s.exec(r"sed -i 's/^function pick(p: Parcel) {/function pick(p: Parcel) {\n  const n: number = p.code;/' App.tsx");
    final typed = await s.exec('rucgo check');
    expect(typed.exitCode, 1, reason: typed.text);
    expect(typed.text, matches(RegExp(r"类型错误 App\.tsx:\d+:\d+  Type 'string' is not assignable to type 'number'")));

    // 写错组件名、语法错误。
    await s.exec(r'''cat > App.tsx <<'X'
import { Page } from 'rucgo/ui';
export default function App() {
  return <Page title="试"><fancy /></Page>;
}
X''');
    final bad = await s.exec('rucgo check');
    expect(bad.exitCode, 1);
    expect(bad.text, contains('不认识的组件 fancy'));
    await s.exec(r'''cat > App.tsx <<'X'
import { Page } from 'rucgo/ui';
export default function App() {
  return <Page title="试"><Fancy /></Page>;
}
X''');
    final undefinedName = await s.exec('rucgo check');
    expect(undefinedName.text, contains("'Fancy' is not defined"));
    expect(undefinedName.text, contains('App.tsx:3:'));
    expect(undefinedName.text, isNot(contains('app.js')));
    expect(undefinedName.text, isNot(contains('runtime.js')));

    await s.exec(r'''printf 'export default function App() {\n  return <Page title="x">\n}\n' > App.tsx''');
    final syntax = await s.exec('rucgo check');
    expect(syntax.exitCode, 1);
    expect(syntax.stderr, matches(RegExp(r'App\.tsx:\d+')));
  });

  test('rucgo check：绕过类型的错参数也查得出', () async {
    final s = await open({
      'app.json': '{"id": "demo", "name": "演示", "icon": "star", "description": "演示", "scopes": []}',
      'App.tsx': '''
import { Page, Section, Row, Text, Chips, Message } from 'rucgo/ui';
const any = (x: unknown) => x as any;
export default function App() {
  return (
    <Page title="演示">
      <Text role={any('body')} text="你好" />
      <Chips value="all" onChange={() => {}} options={any(['全部', '今天'])} />
      <Message text={any(null)} />
      <Section>
        <Row title="一行" {...any({ subtitle: '说明' })} />
      </Section>
    </Page>
  );
}
''',
    });
    addTearDown(s.dispose);
    final r = await s.exec('rucgo check');
    expect(r.exitCode, isNot(0), reason: r.text);
    expect(r.text, contains('<Text> 的 role 不能是 文字 "body"'));
    expect(r.text, contains('<Chips> 的 options 应该是列表或对象'));
    expect(r.text, contains('<Message> 缺参数 text（现在是 null）'));
    expect(r.text, contains('<Row> 没有参数 subtitle'));
    expect(r.text, contains('有 4 个问题'));
  });

  test('rucgo check：写对了的例子查参数不误报', () async {
    for (final dir in ['miniapps/examples/studyrooms', 'miniapps/studio/example']) {
      final s = await open(_files(dir));
      addTearDown(s.dispose);
      final r = await s.exec('rucgo check');
      expect(r.stdout, contains('检查通过'), reason: '$dir\n${r.text}');
    }
  });

  test('rucgo check：改 App 的应用，wrap 用样例数据各画一遍', () async {
    final ok = await open(_files('miniapps/examples/early'), types: true);
    addTearDown(ok.dispose);
    final r = await ok.exec('rucgo check');
    // ignore: avoid_print
    print(r.text);
    expect(r.stdout, contains('检查通过'), reason: r.text);
    expect(r.text, contains('包住 App 的组件：agenda.lesson@1、agenda.lesson.detail@1'));
    expect(r.text, contains('改 App 的服务：after agent.prompt.turn@1'));
    expect(r.text, contains('wrap agenda.lesson@1（样例'));
    expect(r.text, contains('Badge'));

    final bad = await open({
      'app.json': '{"id": "demo", "name": "演示", "icon": "star", "description": "演示", "scopes": ["store"]}',
      'App.tsx': '''
import { stored, wrap } from 'rucgo';
import { Page, Badge } from 'rucgo/ui';
const seen = stored('seen', { n: 0 });
wrap('agenda.lesson@1', (lesson, Original) => {
  seen.n++;
  return <Badge text={lesson.room.slice(0, 2).toUpperCase().trim() || (null as any).x} />;
});
export default function App() {
  return <Page title="演示" />;
}
''',
    });
    addTearDown(bad.dispose);
    final b = await bad.exec('rucgo check');
    expect(b.text, contains('画的时候改了数据'), reason: b.text);
    expect(b.text, contains('用样例数据'), reason: b.text);
  });

  test('rucgo check：往里加的放在有的位置、只放小东西，Original 上只能改开放的字段', () async {
    String app(String body) => '''
import { wrap, Original } from 'rucgo';
import { Page, Row, Text, Box, Stack } from 'rucgo/ui';
$body
export default function App() {
  return <Page title="演示" />;
}
''';
    const json = '{"id": "demo", "name": "演示", "icon": "star", "description": "演示", "api": 2, "scopes": []}';
    final bad = await open({
      'app.json': json,
      'App.tsx': app('''
const O: any = Original;
wrap('agenda.todo@1', () => <O><O.BelowInfo><Row title="一行" /></O.BelowInfo><O.TopRight><Text>右</Text></O.TopRight><Text>散着</Text></O>);
wrap('agenda.todo.detail@1', () => <Row title="一行" />);
wrap('agenda.event.detail@1', () => <Stack><O /><Row title="一行" /></Stack>);
wrap('notices.item@1', () => <Text>只剩这个</Text>);
wrap('exams.exam@1', () => <O />);
wrap('exams.exam@1', () => <O dimmed />);
const wrong: any = { weekday: 3 };
wrap('agenda.lesson@1', (lesson, Original) => <Original {...lesson} {...wrong} room="302" />);
'''),
    });
    addTearDown(bad.dispose);
    final b = await bad.exec('rucgo check');
    for (final x in [
      'wrap agenda.todo@1：Original.BelowInfo 只放得下',
      'wrap agenda.todo@1：这里没有 Original.TopRight，有的是：Original.AfterTitle、Original.BelowInfo',
      'wrap agenda.todo@1：Text 没有写放在哪',
      'wrap agenda.todo.detail@1：没有写 Original。详情只能往里加',
      'wrap agenda.event.detail@1：详情里要加的都写在 <Original>…</Original> 里面',
      '提醒：wrap notices.item@1 交回的界面里没有 Original',
      'exams.exam@1 写了几个 wrap',
    ]) {
      expect(b.text, contains(x), reason: b.text);
    }
    expect(b.text, contains('Original 上不能改 weekday，能改的有：name、room、teachers、color'), reason: b.text);

    final ok = await open({
      'app.json': json,
      'App.tsx': app('''
wrap('agenda.todo@1', (t, O) => <O><O.BelowInfo>{t.repeats && <Text>每周</Text>}</O.BelowInfo></O>);
wrap('agenda.lesson.detail@1', (c, O) => <O><Row title={c.name} /></O>);
wrap('agenda.lesson@1', (lesson, Original) => lesson.week === 1
  ? <Original {...lesson} room="302" dimmed struck />
  : <Box bg={lesson.color} onPress={Original.open}><Text>{lesson.name}</Text></Box>);
'''),
    }, types: true);
    addTearDown(ok.dispose);
    final r = await ok.exec('rucgo check');
    expect(r.text, contains('检查通过'), reason: r.text);
  });

  test('rucgo check：把 App 的整页换掉要用户有这个意思；保留原页面的、同意过的不问', () async {
    String app(String body) => '''
import { wrap } from 'rucgo';
import { Page, Stack, Badge } from 'rucgo/ui';
wrap('page.agenda@1', (_, Original) => $body);
export default function App() {
  return <Page title="演示" />;
}
''';
    const json = '{"id": "demo", "name": "演示", "icon": "star", "description": "演示", "api": 2, "scopes": ["pages"]}';
    final s = await open({'app.json': json, 'App.tsx': app('<Page title="我的课表" />')});
    addTearDown(s.dispose);
    final gate = _Gate();
    s.devtool = MiniDevtool(
      MiniPreview(
        sandbox: StudioSandbox(registry, appId: 'demo'),
        runtime: () async => File('assets/miniapp/runtime.js').readAsStringSync(),
      ),
      open: (_) async {},
      gate: gate,
    );
    final no = await s.exec('rucgo check');
    expect(no.exitCode, isNot(0));
    expect(no.text, contains('换掉了整个「日程」页'), reason: no.text);
    expect(gate.asked.single.intent, contains('把 RUCGo 的整个「日程」页换成'));
    expect(gate.asked.single.instead, contains('.detail@1'));

    gate.refusal = null;
    expect((await s.exec('rucgo check')).text, contains('检查通过'));
    expect((await s.exec('rucgo check')).text, contains('检查通过'));
    expect(gate.asked, hasLength(2), reason: '同意过的不再问');

    final kept = await open({'app.json': json, 'App.tsx': app('<Stack><Original /><Badge text="1" /></Stack>')});
    addTearDown(kept.dispose);
    kept.devtool = MiniDevtool(s.devtool!.preview, open: (_) async {}, gate: gate..refusal = '没做');
    expect((await kept.exec('rucgo check')).text, contains('检查通过'));
  });

  test('rucgo test 与 run', () async {
    final s = await open(_files('miniapps/examples/parcels'));
    addTearDown(s.dispose);
    final sw = Stopwatch()..start();
    final t = await s.exec('rucgo test');
    // ignore: avoid_print
    print('test ${sw.elapsedMilliseconds} ms\n${t.text}');
    expect(t.exitCode, 0, reason: t.text);
    expect(t.stdout, contains('✓ parse.test.ts'));
    expect(t.stdout, contains('通过'));

    await s.exec(r'''cat > bad.test.ts <<'X'
import { test } from 'node:test';
import assert from 'node:assert/strict';
test('一加一', () => assert.equal(1 + 1, 3));
X''');
    final f = await s.exec('rucgo test bad');
    expect(f.exitCode, 1);
    expect(f.stderr, contains('✗ 一加一'));
    expect(f.stderr, contains('期望：3'));

    // run：真调只读能力，写操作拦下并列出。
    await s.exec(r'''cat > try.ts <<'X'
import { sms, notify } from 'rucgo';
const list = await sms.list({ limit: 5 });
console.log('短信', list.length, list[0].body.slice(0, 4));
await notify.send('测试', '不会真发');
X''');
    final run = await s.exec('rucgo run try.ts');
    expect(run.exitCode, 0, reason: run.text);
    expect(run.stdout, contains('短信 1 【丰巢】'));
    expect(run.stdout, contains('拦下的操作'));
    expect(run.stdout, contains('notify.send@1'));

    // 应用代码死循环：引擎 5 秒中断，环境还能用。
    await s.exec("echo 'while (true) {}' > spin.ts");
    final spin = await s.exec('rucgo run spin.ts');
    expect(spin.exitCode, 1);
    expect((await s.exec('echo ok')).stdout, contains('ok'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('写入与编译：外面改的文件命令里马上看得到，compile 产出能装的代码，也能编给定的一份', () async {
    final s = await open(_files('miniapps/examples/parcels'));
    addTearDown(s.dispose);
    await AppProject(Directory('${tmp.path}/project')).write('extra.ts', 'export const x = 1;\n');
    expect((await s.exec('cat extra.ts')).stdout, contains('x = 1'));
    await s.workspace.write('/app/more.ts', 'export const y = 2;\n');
    expect(File('${tmp.path}/project/draft/more.ts').readAsStringSync(), contains('y = 2'));
    final c = await s.compile();
    expect(c['ok'], isTrue);
    expect(c['code'], contains('globalThis.App'));
    final other = await s.compile(files: {'App.tsx': 'export default function App() { return <Page title="别的版本" /> }'});
    expect(other['ok'], isTrue);
    expect(other['code'], contains('别的版本'));
  });

  test('项目：草稿、版本、回退、路径检查', () async {
    final p = AppProject(Directory('${tmp.path}/apps/demo'));
    await p.write('App.tsx', 'v1');
    await p.write('/app/lib/a.ts', 'a');
    expect(await p.draft(), {'App.tsx': 'v1', 'lib/a.ts': 'a'});
    expect(await p.dirty, isTrue);
    final v1 = await p.saveVersion('第一版');
    expect(v1.number, 1);
    expect(await p.dirty, isFalse);
    await p.write('App.tsx', 'v2');
    await p.write('lib/a.ts', null);
    expect(await p.dirty, isTrue);
    await p.saveVersion('改了首页');
    expect((await p.versions()).map((v) => v.note), ['第一版', '改了首页']);
    await p.restore(1);
    expect(await p.draft(), {'App.tsx': 'v1', 'lib/a.ts': 'a'});
    for (final bad in ['../x', 'a/../../b', '.env', '', 'a//b']) {
      expect(() => AppProject.safePath(bad), throwsArgumentError, reason: bad);
    }
  });
}
