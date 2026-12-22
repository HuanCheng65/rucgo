// 编译前变换：回调缓存、推迟读取、状态位置，以及改完行号不变、改完的代码能被 sucrase 编过。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { transform } from 'sucrase';
import { reactivity } from './reactivity.ts';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');

const run = (src: string, file = 'App.tsx') => reactivity(src, file);
const compiles = (code: string) =>
  transform(code, { transforms: ['typescript', 'jsx', 'imports'], jsxPragma: '__h', jsxFragmentPragma: '__Fragment', production: true });

test('组件里的回调按捕获的变量缓存', () => {
  const r = run(`import { state } from 'rucgo';
const store = state({ n: 0 });
function bump(id: string) {}
export default function App() {
  const s = state({ open: false });
  return <Page>{[1, 2].map((it) => <Button label="x" onPress={() => bump(String(it) + s.open + store.n)} />)}</Page>;
}`);
  assert.equal(r.memo, 2);
  // map 的回调没捕获组件外的东西以外的变量：s 是组件里的
  assert.match(r.code, /__memo\("App\.tsx:\d+", \[s\], \(it\) =>/);
  // 内层回调捕获 it 和 s，模块顶层的 bump、store 不算
  assert.match(r.code, /__memo\("App\.tsx:\d+", \[it, s\], \(\) => bump/);
  compiles(r.code);
});

test('组件外的函数、函数声明、用了 this 的不包', () => {
  const r = run(`const f = () => 1;
function Helper() { return 1; }
export function App() {
  function inner() { return 1; }
  const g = function () { return this; };
  return <Page />;
}`);
  assert.equal(r.memo, 0);
});

test('捕获的变量被重新赋值或在后面才声明的不包', () => {
  const r = run(`export function App() {
  let n = 0;
  n = 2;
  const a = () => n;
  const b = () => later;
  const later = 1;
  const c = () => hoisted();
  function hoisted() { return 1; }
  return <Page />;
}`);
  // 只有 c 能包（hoisted 是函数声明）
  assert.equal(r.memo, 1);
  assert.match(r.code, /__memo\("App\.tsx:\d+", \[hoisted\], \(\) => hoisted\(\)\)/);
});

test('传给组件的纯路径推迟读取', () => {
  const r = run(`import { state } from 'rucgo';
function Row(p: { done: boolean; name: string; n: number; key?: string }) { return <Text>{p.name}</Text>; }
export default function App() {
  const s = state({ items: [{ id: 'a', done: false, name: 'x', meta: { n: 1 } }] });
  return <Page>{s.items.map((it, i) => <Row key={it.id} done={it.done} name={s.items[i]?.name} n={it.meta.n} />)}<Text tone={s.items.length}>t</Text></Page>;
}`);
  assert.equal(r.lazy, 4);
  assert.match(r.code, /<Row \$lazy=\{__LZ\d\} key=\{it\.id\} done=\{__lazy\(it, "done"\)\}/);
  assert.match(r.code, /n=\{__lazy\(it, __LZ\d\)\}/);
  assert.match(r.code, /const __LZ\d = \["meta", "n"\];/);
  assert.match(r.code, /name=\{__lazy\(s, \["items", i, "\?name"\]\)\}/);
  // 小写开头的原生组件不改
  assert.match(r.code, /<Text \$lazy=\{__LZ\d\} tone=\{__lazy\(s, __LZ\d\)\}/);
  compiles(r.code);
});

test('带展开属性、函数调用、回调属性不推迟', () => {
  const r = run(`export function App() {
  const o = { a: { b: 1 } };
  return <Page><Row {...o} x={o.a.b} /><Row y={o.a.f()} z={o} onPress={o.a} /></Page>;
}`);
  assert.equal(r.lazy, 0);
});

test('状态调用加上位置，行号不变', () => {
  const src = `import { state, computed, effect, resource as load } from 'rucgo';
export function App() {
  const s = state({ a: 1 });
  const c = computed(() => s.a * 2,);
  effect(() => { s.a; });
  const r = load(async () => 1);
  return <Page />;
}
function other() { const state = (x: number) => x; return state(1); }`;
  const r = run(src);
  assert.equal(r.sited, 4); // load 是改名引入的 resource；other 里的 state 是自己的，不算
  assert.equal(r.memo, 0); // state/computed/effect/resource 的函数只用一次，不缓存
  assert.match(r.code, /state\(\{ a: 1 \}, "\\u0001App\.tsx:3:13"\)/);
  assert.match(r.code, /computed\(\(\) => s\.a \* 2,"\\u0001App\.tsx:4:13"\)/);
  assert.equal(r.code.split('\n').length, src.split('\n').length);
  compiles(r.code);
});

test('语法错误原样交回', () => {
  const r = run('export function App() { return <Page>; }');
  assert.equal(r.code, 'export function App() { return <Page>; }');
});

test('示例应用改完能编、行数不变', () => {
  for (const id of ['parcels', 'studyrooms', 'week', 'early']) {
    let src: string;
    try {
      src = readFileSync(join(root, 'examples', id, 'App.tsx'), 'utf8');
    } catch {
      continue;
    }
    const r = run(src);
    assert.equal(r.code.split('\n').length, src.split('\n').length, id);
    compiles(r.code);
  }
});

test('组件自己的参数不推迟（父组件交来的普通对象）', () => {
  const r = run(`function Item(p: { it: { a: number } }) { const q = p.it; return <Row v={p.it.a} w={q.a} />; }
const Card = ({ it }: { it: { a: number } }) => <Row v={it.a} />;`);
  // 只有 q.a：q 是组件里声明的
  assert.equal(r.lazy, 1);
  assert.match(r.code, /w=\{__lazy\(q, "a"\)\}/);
});

test('没有副作用的表达式包成函数推迟，调用应用自己的函数的不推迟', () => {
  const r = run(`import { state } from 'rucgo';
const fmt = (n: number) => n + ' 元';
export function App() {
  const s = state({ items: [{ done: false, amount: 1.5, tags: ['a'] }] });
  return <Page>{s.items.map((it) => (
    <Row label={it.done ? '已取' : '待取'} value={\`\${it.amount.toFixed(2)} 元\`} tags={it.tags.join('、')}
      big={Math.round(it.amount) > 1} f={fmt(it.amount)} n={it.done as boolean} />
  ))}</Page>;
}`);
  assert.match(r.code, /label=\{__lazy\(\(\) => \(it\.done \? '已取' : '待取'\)\)\}/);
  assert.match(r.code, /value=\{__lazy\(\(\) => \(`\$\{it\.amount\.toFixed\(2\)\} 元`\)\)\}/);
  assert.match(r.code, /tags=\{__lazy\(\(\) => \(it\.tags\.join\('、'\)\)\)\}/);
  assert.match(r.code, /big=\{__lazy\(\(\) => \(Math\.round\(it\.amount\) > 1\)\)\}/);
  assert.match(r.code, /f=\{fmt\(it\.amount\)\}/);
  assert.match(r.code, /n=\{__lazy\(\(\) => \(it\.done as boolean\)\)\}/);
  compiles(r.code);
});
