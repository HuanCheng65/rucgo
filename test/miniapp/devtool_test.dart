// 写应用的模型操作预览（rucgo open / ui / tap / set / back / logs / store / call / shot）：
// 命令从制作环境的 bash 进来，作用在预览里跑着的那个应用上；rucgo check 通过时预览换成新的。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart' show AgendaTodo;
import 'package:rucgo/plugins/agenda_services.dart';
import 'package:rucgo/plugins/data_services.dart';
import 'package:rucgo/plugins/hook_trial.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/exports.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/miniapp/browser/web_devtool.dart';
import 'package:rucgo/miniapp/exports.dart';
import 'package:rucgo/miniapp/studio/devtool.dart';
import 'package:rucgo/miniapp/studio/outline.dart';
import 'package:rucgo/miniapp/studio/project.dart';
import 'package:rucgo/miniapp/studio/sandbox.dart';
import 'package:rucgo/miniapp/studio/snapshot.dart';
import 'package:rucgo/miniapp/studio/studio.dart';
import 'package:rucgo/miniapp/tree.dart';
import 'package:rucgo/workspace/workspace.dart';

import '../support/undergraduate_timetable.dart';

const _app = r'''
import { stored, open, view, action, s } from 'rucgo';
import { Page, Section, Row, Toggle, Button } from 'rucgo/ui';

const data = stored('data', { count: 0, on: false });

function Settings() {
  return (
    <Page title="设置">
      <Section>
        <Toggle label="提醒" value={data.on} onChange={(v) => { data.on = v; console.log('提醒', v); }} />
      </Section>
    </Page>
  );
}

export default function App() {
  return (
    <Page title="计数">
      <Section>
        <Row title={`已数 ${data.count}`} />
        <Button onPress={() => { data.count++; console.log('加到', data.count); }}>加一</Button>
        <Button onPress={() => open(Settings)}>设置</Button>
      </Section>
    </Page>
  );
}

export const count = view(() => data.count, { describe: '数到几', type: s.number('次数') });
export const reset = action({ describe: '清零', input: s.object({}) }, () => { data.count = 0; });
''';

const _widgets = r'''
import { stored, sheet, close, confirm, toast } from 'rucgo';
import { Page, Section, Row, Button, Tabs, Segmented, Search, Chips } from 'rucgo/ui';

const d = stored('d', { tab: 'find', q: '', view: 'w', picked: '', tags: [] as string[] });

function Picker() {
  return (
    <Page title="选一本">
      <Section><Row title="红楼梦" onPress={() => close('红楼梦')} /></Section>
    </Page>
  );
}

export default function App() {
  return (
    <Tabs value={d.tab} onChange={(v) => (d.tab = v)}
      items={[{ value: 'find', label: '检索', icon: 'search' }, { value: 'mine', label: '我的', icon: 'person' }]}>
      {d.tab === 'find' ? (
        <Page title="检索">
          <Search placeholder="书名" onSubmit={(q) => (d.q = q)} />
          <Segmented value={d.view} onChange={(v) => (d.view = v)} options={{ w: '周', m: '月' }} />
          <Chips multiple value={d.tags} onChange={(v) => (d.tags = v)} options={{ new: '新书', cn: '中文' }} />
          <Section>
            <Row title={`搜 ${d.q} · ${d.view} · ${d.tags.join('+')}`} />
            <Row title={`选了 ${d.picked}`} />
          </Section>
          <Button onPress={async () => { d.picked = (await sheet<{}, string>(Picker)) ?? '无'; toast('已选 ' + d.picked); }}>挑一本</Button>
          <Button onPress={async () => { if (await confirm({ message: '清掉选的书', action: '清掉' })) d.picked = '空'; }}>清掉</Button>
        </Page>
      ) : (
        <Page title="我的" />
      )}
    </Tabs>
  );
}
''';

const _library = r'''
import { state } from 'rucgo';
import { Page, Section, Row, Button } from 'rucgo/ui';

const s = state({ got: '' });
fetch('https://jw.ruc.edu.cn/list', { method: 'POST', body: 'page=1' }).catch((e) => console.log('首页', e.code));

export default function App() {
  return (
    <Page title="我的借阅">
      <Section><Row title={`续借 ${s.got}`} /></Section>
      <Button onPress={async () => { s.got = await (await fetch('https://jw.ruc.edu.cn/renew', { method: 'POST', body: 'id=1' })).text(); }}>续借</Button>
    </Page>
  );
}
''';

class _Gate implements WebGate {
  final asked = <WebAction>[];
  final did = <WebAction>[];

  @override
  Future<String?> allow(WebAction action) async {
    asked.add(action);
    return null;
  }

  @override
  void done(WebAction action) => did.add(action);
}

/// 从 JSON 样子的 Map 搭一棵树（测试用）。
MiniNode _tree(Map<String, Object?> j) => MiniNode(
      j['id']! as int,
      j['type']! as String,
      (j['props'] as Map<String, Object?>?) ?? const {},
      [for (final c in (j['children'] as List<Object?>?) ?? const []) _tree(c! as Map<String, Object?>)],
    );

const _json = '{"id": "demo", "name": "计数", "icon": "star", "description": "演示", "scopes": ["store"]}';

void main() {
  late Directory tmp;
  late CapabilityRegistry registry;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('devtool');
    registry = CapabilityRegistry([
      ...storeCapabilities(CallerStores(() async => tmp)),
      ...exportCapabilities(ExportStore(() async => tmp), MiniAppActions(() => registry)),
    ]);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// 制作环境和预览接好：rucgo 的预览命令走 [MiniDevtool]，截图换成记下截的是哪页。
  Future<(MiniStudio, MiniPreview, List<String>)> open({String app = _app}) async {
    final p = AppProject(Directory('${tmp.path}/project'));
    await p.write('app.json', _json);
    await p.write('App.tsx', app);
    final studio = await MiniStudio.start(
      shell: File('assets/miniapp/shell.js').readAsStringSync(),
      runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
      sandbox: StudioSandbox(registry, appId: 'check'),
      app: DirMount('/app', await p.draftPath(), limits: AppProject.limits),
      sdk: (jsonDecode(File('assets/miniapp/sdk.json').readAsStringSync()) as Map).cast<String, String>(),
      docs: {'capabilities.md': '# 能力目录\n'},
    );
    final preview = MiniPreview(
      sandbox: StudioSandbox(registry, appId: 'demo'),
      runtime: () async => File('assets/miniapp/runtime.js').readAsStringSync(),
    );
    final shots = <String>[];
    studio.devtool = MiniDevtool(
      preview,
      open: (code) async => preview.put(code),
      shoot: (page, {required stacked}) async {
        shots.add('${page.str('title')} ${stacked ? '压着' : '首页'}');
        return Uint8List.fromList([0xff, 0xd8]);
      },
    );
    preview.held = true;
    addTearDown(() {
      preview.dispose();
      studio.dispose();
    });
    return (studio, preview, shots);
  }

  /// ui 大纲里某个字所在那行的编号。
  String idOf(String outline, String text) =>
      RegExp('#(\\d+)').firstMatch(outline.split('\n').firstWhere((l) => l.contains(text)))!.group(1)!;

  test('没接预览时说清楚；check 通过后预览换成这一版', () async {
    final (studio, preview, _) = await open();
    studio.devtool = null;
    final none = await studio.exec('rucgo ui');
    expect(none.exitCode, isNot(0));
    expect(none.stderr, contains('这里没有预览'));

    final (s2, p2, _) = await open();
    final check = await s2.exec('rucgo check');
    expect(check.exitCode, 0, reason: check.text);
    expect(check.stdout, contains('预览已换成这一版'));
    expect(p2.bundle, isNotNull);
    expect(p2.draft, isTrue);
    expect(preview.bundle, isNull);
  });

  test('rucgo web：帮助在外壳里，其余交给宿主；没接浏览器时说清楚', () async {
    final (studio, _, _) = await open();
    final help = await studio.exec('rucgo web help');
    expect(help.exitCode, 0);
    expect(help.stdout, contains('rucgo web open <网址>'));
    expect(help.stdout, contains('rucgo web net'));
    expect((await studio.exec('rucgo web nope')).stderr, contains('没有 nope 子命令'));
    final none = await studio.exec('rucgo web open https://jw.ruc.edu.cn');
    expect(none.exitCode, isNot(0));
    expect(none.stderr, contains('这里没有浏览器'));
    expect((await studio.exec('rucgo help')).stdout, contains('rucgo web'));
  });

  test('rucgo hook：真的跑改课表、列待办、办理前检查，交回差别；写错的、慢的说清楚', () async {
    const app = '''
import { after, before, provide, stop, stored } from 'rucgo';
import { Page, Button } from 'rucgo/ui';
const moved = stored('moved', { on: false });
after('data.timetable@1', (t) => (moved.on ? { ...t, courses: t.courses.map((c, i) => (i ? c : { ...c, teachers: '代课' })) } : t));
provide('agenda.todos@1', () => (moved.on ? [{ id: 'a', title: '取快递' }] : []));
before('action.space.book@1', (b) => {
  if (b.periods[0].start === '08:00') stop('与早课冲突', { canContinue: true });
});
after('action.space.book@1', () => { moved.on = true; });
export default function App() {
  return <Page title="演示"><Button text="改" onPress={() => { moved.on = true; }} /></Page>;
}
''';
    final (studio, _, _) = await open(app: app);
    final asked = AskedData();
    final table = undergraduateFixtureTimetable();
    asked.data(timetableData, DataRequest(table.term, Future.value(table)));
    asked.list(agendaTodoList, agendaTodoJs, const <AgendaTodo>[]);
    studio.devtool!.hookInput = (service) async => asked[service];

    final check = await studio.exec('rucgo check');
    expect(check.exitCode, 0, reason: check.text);
    expect(check.stdout, contains('after data.timetable@1 试跑：\n没有改动。'));
    expect(check.stdout, contains('放行'));

    final idle = await studio.exec('rucgo hook data.timetable@1');
    expect(idle.stdout, contains('没有改动'), reason: 'check 里假设的预约不留下数据\n${idle.text}');
    final button = idOf((await studio.exec('rucgo ui')).stdout, '改');
    await studio.exec('rucgo tap $button');
    final all = await studio.exec('rucgo hook');
    expect(all.exitCode, 0, reason: all.text);
    expect(RegExp('^~ .*teachers：.* → "代课"', multiLine: true).allMatches(all.stdout), hasLength(1), reason: all.text);
    expect(all.stdout, contains('列了 1 条'));
    expect(all.stdout, contains('取快递'));

    final clash = await studio.exec(
      """rucgo hook action.space.book@1 '{"kind":"room","place":"B301","periods":[{"date":"2026-03-02","start":"08:00","end":"09:30"}]}'""",
    );
    expect(clash.stdout, contains('拦下：与早课冲突（用户可以选择继续办理）'), reason: clash.text);
    final shape = await studio.exec("""rucgo hook action.space.book@1 '{"place":"B301"}'""");
    expect(shape.exitCode, isNot(0));
    expect(shape.text, contains('给的数据不对'));
    expect((await studio.exec('rucgo hook data.grades@1')).text, contains('应用没有改 data.grades@1'));
  });

  test('rucgo check：after 交回的数据不合要求算问题；没有真实数据时说没有试', () async {
    const app = '''
import { after } from 'rucgo';
import { Page } from 'rucgo/ui';
after('data.timetable@1', (t) => ({ ...t, courses: [{ id: '没有这门课', name: 'x', meetings: [] } as any] }));
export default function App() { return <Page title="演示" />; }
''';
    final (studio, _, _) = await open(app: app);
    final none = await studio.exec('rucgo check');
    expect(none.exitCode, 0, reason: none.text);
    expect(none.stdout, contains('没有试'));
    final asked = AskedData();
    final table = undergraduateFixtureTimetable();
    asked.data(timetableData, DataRequest(table.term, Future.value(table)));
    studio.devtool!.hookInput = (service) async => asked[service];
    final bad = await studio.exec('rucgo check');
    expect(bad.exitCode, isNot(0), reason: bad.text);
    expect(bad.text, contains('after data.timetable@1 试跑出错：没有 id 是 没有这门课 的课'));
  });

  test('点、设值、退回、日志、存储：都作用在预览里的同一个应用上', () async {
    final (studio, preview, _) = await open();
    final opened = await studio.exec('rucgo open');
    expect(opened.exitCode, 0, reason: opened.text);
    expect(opened.stdout, contains('页面：「计数」'));
    expect(opened.stdout, contains('已数 0'));

    final ui = (await studio.exec('rucgo ui')).stdout;
    final add = idOf(ui, '加一');
    final tap = await studio.exec('rucgo tap $add');
    expect(tap.exitCode, 0, reason: tap.text);
    expect(tap.stdout, contains('点了 #$add 的 onPress'));
    expect(tap.stdout, contains('加到 1'));
    expect(tap.stdout, contains('已数 1'));
    // 用户在制作页的预览里看到的就是它。
    expect(preview.host!.root!.find((n) => n.str('title') == '已数 1'), isNotNull);

    final settings = await studio.exec('rucgo tap ${idOf(ui, '设置')}');
    expect(settings.stdout, contains('页面：「计数」 › 「设置」'));
    // 只列最上面那页。
    expect(settings.stdout, isNot(contains('已数')));

    final toggle = idOf(settings.stdout, '提醒');
    expect((await studio.exec('rucgo set $toggle maybe')).stderr, contains('true 或 false'));
    final set = await studio.exec('rucgo set $toggle 开');
    expect(set.exitCode, 0, reason: set.text);
    expect(set.stdout, contains('设成了 true'));
    expect(set.stdout, contains('提醒 true'));

    final back = await studio.exec('rucgo back');
    expect(back.exitCode, 0, reason: back.text);
    expect(back.stdout, contains('页面：「计数」'));
    expect(back.stdout, isNot(contains('»')));
    expect((await studio.exec('rucgo back')).stderr, contains('已经在首页'));

    final logs = await studio.exec('rucgo logs');
    expect(logs.stdout, allOf(contains('加到 1'), contains('提醒 true')));
    expect((await studio.exec('rucgo logs 1')).stdout, contains('最后 1 条'));

    final store = await studio.exec('rucgo store data');
    expect(jsonDecode(store.stdout), {'count': 1, 'on': true});
    expect((await studio.exec('rucgo store nope')).stderr, contains('有的键'));

    expect((await studio.exec('rucgo tap 99999')).stderr, contains('界面上没有 #99999'));
    expect((await studio.exec('rucgo tap 设置')).stderr, contains('编号要是数字'));
  });

  test('call 看 view 的值、跑 action；shot 截当前页；重开从首页开始，存储保留', () async {
    final (studio, preview, shots) = await open();
    await studio.exec('rucgo open');
    final ui = (await studio.exec('rucgo ui')).stdout;
    await studio.exec('rucgo tap ${idOf(ui, '加一')}');
    await studio.exec('rucgo tap ${idOf(ui, '加一')}');

    final view = await studio.exec('rucgo call count');
    expect(view.exitCode, 0, reason: view.text);
    expect(view.stdout, contains('view count 现在的值：\n2'));
    final reset = await studio.exec("rucgo call reset '{}'");
    expect(reset.exitCode, 0, reason: reset.text);
    expect(reset.stdout, contains('已数 0'));
    expect((await studio.exec('rucgo call nope')).stderr, contains('有：count、reset'));
    expect((await studio.exec('rucgo call reset {x')).stderr, contains('参数要是 JSON'));

    await studio.exec('rucgo tap ${idOf(ui, '加一')}');
    await studio.exec('rucgo tap ${idOf(ui, '设置')}');
    final shot = await studio.exec('rucgo shot');
    expect(shot.stdout, contains('截了「设置」'));
    expect(shots, ['设置 压着']);
    expect(studio.devtool!.takeShots(), hasLength(1));
    expect(studio.devtool!.takeShots(), isEmpty);

    final reopened = await studio.exec('rucgo open');
    expect(reopened.stdout, contains('页面：「计数」'));
    expect(reopened.stdout, contains('已数 1'));
    expect(preview.logs, isEmpty);
  });

  test('标签栏、搜索、分段、多选、面板、确认框、提示：大纲里看得到，点得动', () async {
    final (studio, _, _) = await open(app: _widgets);
    final opened = await studio.exec('rucgo open');
    expect(opened.exitCode, 0, reason: opened.text);
    expect(opened.stdout, contains('页面：「检索」'));
    var ui = opened.stdout;

    expect((await studio.exec('rucgo set ${idOf(ui, 'Search')} 红楼')).stdout, contains('搜 红楼'));
    expect((await studio.exec('rucgo set ${idOf(ui, 'Segmented')} 月')).stdout, contains('· m ·'));
    final chips = await studio.exec('rucgo set ${idOf(ui, 'Chips')} \'["新书","cn"]\'');
    expect(chips.stdout, contains('new+cn'), reason: chips.text);

    // 面板：压一层，点里面那行关上并交回结果，接着弹一条提示。
    final opened2 = await studio.exec('rucgo tap ${idOf(ui, '挑一本')}');
    expect(opened2.stdout, contains('页面：「检索」 › 「选一本」'), reason: opened2.text);
    final picked = await studio.exec('rucgo tap ${idOf(opened2.stdout, '红楼梦')}');
    expect(picked.stdout, contains('选了 红楼梦'), reason: picked.text);
    expect(picked.stdout, contains('浮在页面上'));
    expect(picked.stdout, contains('Toast「已选 红楼梦」'));

    // 确认框：取消不改，确认才改。
    ui = (await studio.exec('rucgo tap ${idOf(picked.stdout, '清掉')}')).stdout;
    expect(ui, contains('Dialog「清掉选的书」'));
    ui = (await studio.exec('rucgo tap ${idOf(ui, 'Dialog')} onCancel')).stdout;
    expect(ui, allOf(contains('选了 红楼梦'), isNot(contains('Dialog'))));
    ui = (await studio.exec('rucgo tap ${idOf(ui, '清掉')}')).stdout;
    ui = (await studio.exec('rucgo tap ${idOf(ui, 'Dialog')} onConfirm')).stdout;
    expect(ui, contains('选了 空'));

    final tabs = await studio.exec('rucgo set ${idOf(ui, 'Tabs')} 我的');
    expect(tabs.stdout, contains('页面：「我的」'), reason: tabs.text);
  });

  test('预览里点按钮：这一步的 POST 先拿「点了什么、在哪页」核对，放行了才真的发；打开时的不发', () async {
    final sent = <String>[];
    registry = CapabilityRegistry([
      ...registry.all,
      Capability(
        name: 'net.fetch',
        version: 1,
        consequence: Consequence.read,
        scope: 'net',
        description: '发请求',
        run: (caller, args) async {
          sent.add('${args['url']}');
          return {'status': 200, 'statusText': '', 'headers': const [], 'url': args['url'], 'redirected': false, 'text': '已续借'};
        },
      ),
    ]);
    final (studio, preview, _) = await open(app: _library);
    final gate = _Gate();
    studio.devtool!.gate = gate;
    preview.sandbox.declared = () => ['school:jw.ruc.edu.cn'];
    final opened = await studio.exec('rucgo open');
    expect(opened.exitCode, 0, reason: opened.text);
    expect(sent, isEmpty, reason: '打开时的 POST 不在一步动作里');
    expect(gate.asked, isEmpty);

    final tap = await studio.exec('rucgo tap ${idOf(opened.stdout, '续借」 [onPress]')}');
    expect(tap.stdout, contains('续借 已续借'), reason: tap.text);
    expect(sent, ['https://jw.ruc.edu.cn/renew']);
    expect(gate.asked.single.intent, '在正在制作的应用的预览里点 Button「续借」，页面：「我的借阅」');
    expect(gate.asked.single.title, '点击「续借」');
    expect(gate.asked.single.web, isFalse);
    expect(gate.did, hasLength(1));
  });

  test('看旧版本时提醒不是草稿', () async {
    final (studio, preview, _) = await open();
    await studio.exec('rucgo open');
    preview.put(preview.bundle!, draft: false);
    final ui = await studio.exec('rucgo ui');
    expect(ui.stdout, contains('不是最新草稿'));
  });

  test('set 的值按组件换成 onChange 会交的样子', () {
    MiniNode node(String type, Map<String, Object?> props) => MiniNode(1, type, props, const []);
    expect(inputValue(node('Slider', {}), '3.5'), 3.5);
    expect(inputValue(node('Chips', {'options': [{'value': 'a', 'label': '甲'}, 'b']}), '甲'), 'a');
    expect(inputValue(node('Chips', {'options': ['a', 'b']}), 'b'), 'b');
    expect(() => inputValue(node('Chips', {'options': ['a']}), 'z'), throwsA(anything));
    expect(inputValue(node('Checklist', {}), '["x"]'), ['x']);
    expect(inputValue(node('Field', {'type': 'number'}), '7'), 7);
    expect(inputValue(node('Field', {}), '123'), '123');
    expect(inputValue(node('Field', {'type': 'number'}), ''), isNull);
    expect(inputValue(node('Segmented', {'options': [{'value': 'w', 'label': '周'}]}), '周'), 'w');
    expect(inputValue(node('Tabs', {'items': [{'value': 'a', 'label': '检索', 'icon': 'search'}]}), '检索'), 'a');
    expect(inputValue(node('Chips', {'multiple': true, 'options': ['a', 'b']}), '["b","a"]'), ['b', 'a']);
    expect(inputValue(node('Gesture', {}), '{"a":1}'), {'a': 1});
    expect(inputValue(node('Gesture', {}), 'hi'), 'hi');
  });

  test('页面大纲：能点的带编号，压着的页只列最上面', () {
    final root = _tree({
      'id': 1,
      'type': 'Page',
      'props': {'title': '首页'},
      'children': [
        {'id': 2, 'type': 'Button', 'props': {'label': '加', 'onPress': {r'$h': 3}}},
        {'id': 4, 'type': 'Text', 'props': {'text': 'fn 不是处理函数'}},
        {
          'id': 5,
          'type': 'Page',
          'props': {'title': '详情', 'onBack': {r'$h': 6}},
          'children': [
            {'id': 7, 'type': 'Row', 'props': {'title': '行', 'actions': [{'label': '删', 'onPress': {r'$h': 8}}]}},
          ],
        },
      ],
    });
    expect(currentPage(root).path, ['首页', '详情']);
    final outline = miniPageOutline(root);
    expect(outline, startsWith('页面：「首页」 › 「详情」'));
    expect(outline, contains('#7'));
    expect(outline, isNot(contains('#2')));
  });

  // 测试的 binding 不会自己画帧（testWidgets 里只有 pump 才画），截图等不到 App 的帧，按时限往下走。
  test('截图：后台按手机尺寸画出 JPEG', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final page = _tree({
      'id': 1,
      'type': 'Page',
      'props': {'title': '截图'},
      'children': [
        {'id': 2, 'type': 'Text', 'props': {'text': '你好'}},
      ],
    });
    final jpeg = await snapshotMiniPage(page, stacked: true);
    // JPEG 开头是 FF D8。
    expect(jpeg.sublist(0, 2), [0xff, 0xd8]);
    expect(jpeg.length, greaterThan(1000));
  });
}
