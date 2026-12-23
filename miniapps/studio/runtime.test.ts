// 运行时（assets/miniapp/runtime.js）跳过重画的规则：经过编译前变换的应用，改了数据只重画该重画的，
// 跳过的组件不能留着旧回调。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { compile } from './compile.ts';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
const runtime = readFileSync(join(root, '..', 'assets', 'miniapp', 'runtime.js'), 'utf8');

function sdk() {
  const out: Record<string, string> = {};
  for (const f of ['rucgo.ts', 'ui.ts', 'motion.ts', 'points.ts', 'schema.ts', 'jsx.d.ts']) out[`/sdk/${f}`] = readFileSync(join(root, 'sdk', f), 'utf8');
  return out;
}

/** 编好、装进 vm、画出首屏。返回按文字找节点、点按钮、数重画次数的小工具。 */
function mount(app: string) {
  const r = compile({ files: { ...sdk(), '/app/App.tsx': app } });
  if (!r.ok) assert.fail(JSON.stringify(r.problems));
  const ctx: any = { console: { log() {}, warn() {}, error() {} } };
  ctx.globalThis = ctx;
  vm.createContext(ctx);
  vm.runInContext(runtime, ctx);
  vm.runInContext(r.code, ctx);
  ctx.App = ctx.__app.default;
  const nodes = new Map<number, any>();
  const apply = (json: string) => {
    const res = JSON.parse(json);
    if (res.error) throw new Error(res.error);
    for (const n of res.patch?.nodes ?? []) nodes.set(n.i, n);
    return res.patch?.nodes?.length ?? 0;
  };
  apply(ctx.__mount());
  const find = (pred: (n: any) => boolean) => [...nodes.values()].find(pred);
  return {
    find,
    text: (t: string) => find((n) => n.p?.text === t || n.p?.title === t || n.p?.label === t),
    press(label: string) {
      const t = find((x) => x.p?.text === label);
      const n = find((x) => x.p?.onPress && (x.p.label === label || x.p.title === label || (t && x.c?.includes(t.i))));
      assert.ok(n, `找不到 ${label}`);
      return apply(ctx.__event(n.p.onPress.$h));
    },
  };
}

test('孩子里的回调换了，外面包一层的组件也要重画', () => {
  const app = mount(`import { state } from 'rucgo';
import { Page, Stack, Button, Text } from 'rucgo/ui';
export default function App() {
  const s = state({ picked: [] as number[], sent: '' });
  // send 捕获的是这次算出来的数组：每次画都是新函数。
  const list = s.picked.slice();
  const send = () => (s.sent = list.join(','));
  return (
    <Page title="t">
      <Button onPress={() => (s.picked = [...s.picked, s.picked.length + 1])}>加</Button>
      <Text text={'发 ' + s.sent} />
      <>
        <Stack><Button onPress={send}>发</Button></Stack>
      </>
    </Page>
  );
}`);
  app.press('加');
  app.press('加');
  app.press('发');
  assert.ok(app.text('发 1,2'));
});

test('改一行的字段只发那一行', () => {
  const app = mount(`import { state } from 'rucgo';
import { Page, Section, Row } from 'rucgo/ui';
const data = state({ items: Array.from({ length: 50 }, (_, i) => ({ id: i, title: '第 ' + i + ' 行', done: false })) });
export default function App() {
  return (
    <Page title="t">
      <Section>
        {data.items.map((it) => <Row key={it.id} title={it.title} selected={it.done} onPress={() => (it.done = !it.done)} />)}
      </Section>
    </Page>
  );
}`);
  const sent = app.press('第 7 行');
  assert.equal(sent, 1);
  assert.equal(app.text('第 7 行').p.selected, true);
  assert.equal(app.text('第 8 行').p.selected, false);
});

test('列表换个顺序再存回去：里面的项还是原来那几个，照样能改', () => {
  const app = mount(`import { state } from 'rucgo';
import { Page, Button, Text } from 'rucgo/ui';
const data = state({ list: [{ id: 1, n: 0 }, { id: 2, n: 0 }, { id: 3, n: 0 }] });
export default function App() {
  return (
    <Page title="t">
      <Button label="转" onPress={() => { const [first, ...rest] = data.list; data.list = [...rest, first]; }} />
      <Button label="加" onPress={() => { data.list[0].n++; }} />
      {data.list.map((x) => <Text key={x.id} text={x.id + ':' + x.n} />)}
    </Page>
  );
}`);
  for (let i = 0; i < 4; i++) app.press('转');
  app.press('加');
  assert.ok(app.text('2:1'));
});

test('motion 在组件里重跑还是同一个；follow 数变了才叫它动', () => {
  const app = mount(`import { state } from 'rucgo';
import { Button, clock, follow, frame, Motion, motion, Page, Text } from 'rucgo/ui';
export default function App() {
  const s = state({ n: 0, tick: 0 });
  const x = motion(5);
  const y = follow(s.n * 10, { spring: 'gentle' });
  return (
    <Page title="t">
      <Text text={'画 ' + s.tick} />
      <Motion x={x} y={y.map([0, 100], [0, 50])} opacity={frame({ t: clock, k: s.n }, ({ t, k }) => [1, 2].map((v) => v * k)[0] + Math.sin(t))} />
      <Button label="重画" onPress={() => { s.tick++; }} />
      <Button label="加" onPress={() => { s.n++; }} />
    </Page>
  );
}`);
  const node = () => app.find((n) => n.t === 'Motion').p;
  const first = node();
  assert.equal(first.x.v, 5);
  assert.equal(first.opacity.v, 0);
  app.press('重画');
  assert.equal(node().x.$m, first.x.$m);
  app.press('加');
  assert.equal(node().y.$x.$m, first.y.$x.$m);
  assert.equal(node().opacity.v, 1);
});

test('frame 的函数用了外面的变量：当场说清怎么改', () => {
  assert.throws(
    () =>
      mount(`import { clock, frame, Page, Text } from 'rucgo/ui';
export default function App() {
  const w = 3;
  return <Page title="t"><Text text={frame({ t: clock }, ({ t }) => t * w)} /></Page>;
}`),
    /frame 的函数用不了外面的 w.*写进第一个参数/,
  );
});
