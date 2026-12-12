// 手机上的编译与 esbuild 产物对得上：同一应用跑检查模式收集到的声明、对外接口与清单一致。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, dirname, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { compile, mapPositions } from './compile.ts';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
const runtime = readFileSync(join(root, '..', 'assets', 'miniapp', 'runtime.js'), 'utf8');

function tree(dir: string, mount: string, out: Record<string, string> = {}) {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) tree(p, `${mount}/${name}`, out);
    else if (/\.(tsx?|json)$/.test(name) && !name.endsWith('.test.ts')) out[`${mount}/${name}`] = readFileSync(p, 'utf8');
  }
  return out;
}
const sdk = () => tree(join(root, 'sdk'), '/sdk');

function inspect(code: string) {
  const ctx: any = { console: { log() {}, warn() {}, error() {} } };
  ctx.globalThis = ctx;
  vm.createContext(ctx);
  vm.runInContext(runtime, ctx);
  vm.runInContext(code, ctx);
  const exports: Record<string, string> = {};
  for (const [name, v] of Object.entries<any>(ctx.__app ?? {})) if (v?.kind) exports[name] = v.kind;
  return { declared: ctx.__rucgoDeclarations, exports, App: typeof ctx.App };
}

for (const id of ['parcels', 'studyrooms']) {
  test(`${id}：与 esbuild 编出的检查结果一致`, () => {
    const files = { ...sdk(), ...tree(join(root, 'examples', id), '/app') };
    const r = compile({ files, apps: {} });
    assert.ok(r.ok, JSON.stringify(!r.ok && r.problems));
    const mine = inspect(r.code);
    const theirs = inspect(readFileSync(join(root, '..', 'test', 'fixtures', 'miniapps', `${id}.js`), 'utf8'));
    assert.equal(mine.App, 'function');
    assert.deepEqual(JSON.parse(JSON.stringify(mine.declared)), JSON.parse(JSON.stringify(theirs.declared)));
    assert.deepEqual(mine.exports, theirs.exports);
  });
}

test('语法错误带文件和行号', () => {
  const r = compile({ files: { ...sdk(), '/app/App.tsx': 'export default function App() {\n  return <Page title="x" \n}\n' } });
  assert.equal(r.ok, false);
  if (!r.ok) {
    assert.equal(r.problems[0].file, '/app/App.tsx');
    assert.ok(r.problems[0].line! >= 2, JSON.stringify(r.problems));
  }
});

test('不能引入 npm 包，找不到的相对路径报出来', () => {
  const r = compile({
    files: { ...sdk(), '/app/App.tsx': "import x from 'lodash';\nimport { y } from './nope';\nexport default () => [x, y];\n" },
  });
  assert.equal(r.ok, false);
  if (!r.ok) {
    assert.match(r.problems.map((p) => p.message).join('\n'), /不能引入 lodash/);
    assert.match(r.problems.map((p) => p.message).join('\n'), /找不到 \.\/nope/);
  }
});

test('app: 引入按对方清单生成', () => {
  const r = compile({
    files: { ...sdk(), '/app/App.tsx': "import { waiting } from 'app:parcels';\nexport default () => waiting;\n" },
    apps: { parcels: { waiting: { kind: 'view' } } },
  });
  assert.ok(r.ok);
  if (r.ok) assert.deepEqual(r.uses, ['parcels']);
});

test('报错位置换回源文件的行号', async () => {
  const files = {
    ...sdk(),
    '/app/App.tsx': "import { helper } from './util.ts';\nexport default function App() {\n  return null;\n}\nhelper();\n",
    '/app/util.ts': "// 注释\ntype X = { a: number };\n\nexport function helper(): X {\n  throw new Error('坏了');\n}\n",
  };
  const r = compile({ files });
  assert.ok(r.ok);
  if (!r.ok) return;
  let stack = '';
  const ctx: any = { console: { error: (s: string) => (stack += s) } };
  ctx.globalThis = ctx;
  vm.runInNewContext(r.code, ctx, { filename: 'app.js' });
  await new Promise((r) => setTimeout(r, 0));
  const shown = mapPositions(stack, r.lines);
  assert.match(shown, /坏了/);
  assert.match(shown, /util\.ts:5:\d+/);
  assert.match(shown, /App\.tsx:5:\d+/);
  assert.doesNotMatch(shown, /app\.js/);
});
