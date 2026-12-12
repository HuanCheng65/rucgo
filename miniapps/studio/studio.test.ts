// 打好的 studio.js 在一个干净的上下文里能用：bash、只读目录、rucgo check/run/test、改动回报。
// 宿主用 node 的 vm 模拟（与手机上 Dart 那边做的事相同：另起一份运行时跑代码）。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..');
const assets = join(root, '..', 'assets', 'miniapp');
const runtime = readFileSync(join(assets, 'runtime.js'), 'utf8');
const bundle = readFileSync(join(assets, 'studio.js'), 'utf8');

function tree(dir: string, out: Record<string, string> = {}, prefix = '') {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) tree(p, out, `${prefix}${name}/`);
    else out[`${prefix}${name}`] = readFileSync(p, 'utf8');
  }
  return out;
}

/** 宿主：run 跑代码收 console，check 跑检查模式。 */
async function host(call: any) {
  const logs: string[] = [];
  const ctx: any = {};
  ctx.globalThis = ctx;
  vm.createContext(ctx);
  vm.runInContext(runtime, ctx);
  ctx.console = { log: (...a: any[]) => logs.push(a.join(' ')), warn: (...a: any[]) => logs.push(a.join(' ')), error: (...a: any[]) => logs.push(a.join(' ')) };
  try {
    vm.runInContext(call.code, ctx);
  } catch (e: any) {
    return { ok: false, text: String(e.message) };
  }
  await new Promise((r) => setTimeout(r, 20));
  if (call.op === 'check') return { ok: true, text: `声明：${JSON.stringify(ctx.__rucgoDeclarations)}` };
  return { ok: !ctx.__testFailed, text: logs.join('\n') };
}

// 跑在本上下文里（vm 新上下文里 TextEncoder 等跨上下文对不上）。每次 __studioStart 都换一份新环境。
vm.runInThisContext(bundle);
function studio(project: Record<string, string>) {
  const ctx: any = globalThis;
  ctx.__studioStart(JSON.stringify({ project, sdk: tree(join(root, 'sdk')), docs: { 'capabilities.md': '# 能力\n' } }));
  let next = 1;
  return async (cmd: string) => {
    const id = next++;
    ctx.__studioExec(id, cmd);
    for (;;) {
      await new Promise((r) => setTimeout(r, 0));
      for (const m of JSON.parse(ctx.__studioTake())) {
        if (m.type === 'host') ctx.__hostReply(m.id, JSON.stringify(await host(m.call)));
        if (m.type === 'done' && m.id === id) return m.result;
      }
    }
  };
}

const parcels = () => ({
  'App.tsx': readFileSync(join(root, 'examples', 'parcels', 'App.tsx'), 'utf8'),
  'parse.ts': readFileSync(join(root, 'examples', 'parcels', 'parse.ts'), 'utf8'),
  'parse.test.ts': readFileSync(join(root, 'examples', 'parcels', 'parse.test.ts'), 'utf8'),
  'app.json': readFileSync(join(root, 'examples', 'parcels', 'app.json'), 'utf8'),
});

test('bash 常用命令与改动回报', async () => {
  const exec = studio(parcels());
  const ls = await exec('ls');
  assert.equal(ls.exitCode, 0);
  assert.match(ls.stdout, /App\.tsx/);
  const grep = await exec("grep -n 'persisted(' App.tsx | head -3");
  assert.match(grep.stdout, /persisted/);
  const edit = await exec("sed -i 's/取快递/拿快递/' app.json && echo '// x' > note.ts && rm parse.test.ts");
  assert.equal(edit.exitCode, 0);
  assert.deepEqual(Object.keys(edit.changed).sort(), ['app.json', 'note.ts', 'parse.test.ts']);
  assert.equal(edit.changed['parse.test.ts'], null);
  assert.match(edit.changed['app.json'], /拿快递/);
  assert.match((await exec('cat /sdk/rucgo.ts | head -1')).stdout, /SDK/);
});

test('只读目录改了会还原', async () => {
  const exec = studio(parcels());
  const r = await exec('echo x > /sdk/rucgo.ts; rm /docs/capabilities.md');
  assert.match(r.stderr, /只读/);
  assert.match((await exec('head -1 /sdk/rucgo.ts')).stdout, /SDK/);
  assert.equal((await exec('cat /docs/capabilities.md')).exitCode, 0);
  assert.deepEqual(r.changed, {});
});

test('不开放的命令', async () => {
  const exec = studio(parcels());
  assert.notEqual((await exec('curl https://example.com')).exitCode, 0);
  assert.notEqual((await exec('npm i left-pad')).exitCode, 0);
});

test('没有的工具说清楚该用什么', async () => {
  const exec = studio(parcels());
  const py = await exec('python3 -c "print(1)"');
  assert.equal(py.exitCode, 127);
  assert.match(py.stderr, /rucgo run/);
  assert.doesNotMatch(py.stderr, /Node\.js/);
  assert.match((await exec('node -e 1')).stderr, /rucgo run/);
  assert.match((await exec('sleep 1')).stderr, /此刻的文件/);
});

test('rucgo run：--help 给用法，不写扩展名也认', async () => {
  const exec = studio(parcels());
  const help = await exec('rucgo run --help');
  assert.equal(help.exitCode, 0);
  assert.match(help.stdout, /用法/);
  const r = await exec("cat > probe.ts <<'EOF'\nconsole.log('hi')\nEOF\nrucgo run probe");
  assert.equal(r.exitCode, 0, r.stderr);
  assert.match(r.stdout, /hi/);
});

test('死循环被挡住', async () => {
  const exec = studio(parcels());
  const r = await exec('while true; do :; done');
  assert.notEqual(r.exitCode, 0);
});

test('rucgo check：编译错误带行号，正常时交给宿主', async () => {
  const exec = studio(parcels());
  const ok = await exec('rucgo check');
  assert.equal(ok.exitCode, 0, ok.stderr);
  assert.match(ok.stdout, /声明/);
  await exec("printf 'export default function App() {\\n  return <Page title=\"x\">\\n}\\n' > App.tsx");
  const bad = await exec('rucgo check');
  assert.equal(bad.exitCode, 1);
  assert.match(bad.stderr, /App\.tsx:\d+/);
});

test('rucgo test 跑 node:test 写的测试', async () => {
  const exec = studio(parcels());
  const r = await exec('rucgo test');
  assert.equal(r.exitCode, 0, r.stderr + r.stdout);
  assert.match(r.stdout, /✓ parse\.test\.ts/);
  assert.match(r.stdout, /通过/);
  await exec(`cat > bad.test.ts <<'X'
import { test } from 'node:test';
import assert from 'node:assert/strict';
test('一加一', () => assert.equal(1 + 1, 3));
X`);
  const f = await exec('rucgo test bad');
  assert.equal(f.exitCode, 1);
  assert.match(f.stderr, /✗ 一加一/);
  assert.match(f.stderr, /期望：3/);
});

test('rucgo run 显示输出', async () => {
  const exec = studio(parcels());
  await exec(`echo "import { parseSms } from './parse.ts'; console.log('hi', typeof parseSms);" > try.ts`);
  const r = await exec('rucgo run try.ts');
  assert.equal(r.exitCode, 0, r.stderr);
  assert.match(r.stdout, /hi/);
});

test('同一条命令里刚写的文件 rucgo run 认得；/app 以外（/tmp）与相对路径也行', async () => {
  const exec = studio(parcels());
  const same = await exec("cat > probe.ts <<'EOF'\nconsole.log('一' + 1);\nEOF\nrucgo run probe.ts");
  assert.equal(same.exitCode, 0, same.stderr);
  assert.match(same.stdout, /一1/);
  const tmp = await exec("mkdir -p /tmp && cat > /tmp/t.ts <<'EOF'\nconsole.log('tmp');\nEOF\nrucgo run /tmp/t.ts");
  assert.equal(tmp.exitCode, 0, tmp.stderr);
  assert.match(tmp.stdout, /tmp/);
  const sub = await exec("mkdir -p scratch && cd scratch && echo \"console.log('sub')\" > p.ts && rucgo run p.ts");
  assert.equal(sub.exitCode, 0, sub.stderr);
  assert.match(sub.stdout, /sub/);
  assert.match((await exec('rucgo run nope.ts')).stderr, /找不到 nope\.ts/);
});
