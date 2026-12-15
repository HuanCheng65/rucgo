// 打好的 shell.js 在一个干净的上下文里能用：bash、挂载与只读、rucgo check/run/test、文件读写，Remi 那一边。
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
const bundle = readFileSync(join(assets, 'shell.js'), 'utf8');

function tree(dir: string, out: Record<string, string> = {}, prefix = '') {
  for (const name of readdirSync(dir)) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) tree(p, out, `${prefix}${name}/`);
    else out[`${prefix}${name}`] = readFileSync(p, 'utf8');
  }
  return out;
}

/** 交给宿主的预览命令（open、dev），测试看它们原样转过去。 */
const calls: any[] = [];
let opened = '';

/** 宿主：run 跑代码收 console，check 跑检查模式；预览命令记下来。 */
async function host(call: any) {
  if (call.op === 'open' || call.op === 'dev' || call.op === 'web') {
    calls.push(call);
    if (call.op === 'open') opened = call.code;
    // 报错落在编出来的 parseSms 那行：草稿时换回源文件，看旧版时原样。
    if (call.op === 'dev' && call.args[0] === 'boom') {
      const line = opened.split('\n').findIndex((l: string) => /function parseSms/.test(l)) + 1;
      return { ok: false, text: `Error at app.js:${line}:1`, draft: call.args[1] !== 'old' };
    }
    return { ok: true, text: call.op === 'open' ? `重开了：${call.code.length > 0}` : `${call.name} ${JSON.stringify(call.args)}` };
  }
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

// 跑在本上下文里（vm 新上下文里 TextEncoder 等跨上下文对不上）。每次 __shellStart 都换一份新环境。
vm.runInThisContext(bundle);
const ctx: any = globalThis;
let next = 1;

/** 发起一件事，排空到它结束；路上的 host 调用交给 [host]。 */
async function ask(start: (id: number) => void) {
  const id = next++;
  start(id);
  for (;;) {
    await new Promise((r) => setTimeout(r, 0));
    for (const m of JSON.parse(ctx.__shellTake())) {
      if (m.type === 'host') ctx.__hostReply(m.id, JSON.stringify(await host(m.call)));
      if (m.type === 'done' && m.id === id) return m.result;
    }
  }
}

const exec = (cmd: string) => ask((id) => ctx.__shellExec(id, cmd));
const fs = (op: string, path: string, content?: string) => ask((id) => ctx.__shellFs(id, op, path, content));

function studio(project: Record<string, string>) {
  ctx.__shellStart(
    JSON.stringify({
      profile: 'studio',
      mounts: [
        { at: '/app', files: project },
        { at: '/sdk', files: tree(join(root, 'sdk')), readOnly: true },
        { at: '/docs', files: { 'capabilities.md': '# 能力\n' }, readOnly: true },
      ],
    }),
  );
  return exec;
}

const parcels = () => ({
  'App.tsx': readFileSync(join(root, 'examples', 'parcels', 'App.tsx'), 'utf8'),
  'parse.ts': readFileSync(join(root, 'examples', 'parcels', 'parse.ts'), 'utf8'),
  'parse.test.ts': readFileSync(join(root, 'examples', 'parcels', 'parse.test.ts'), 'utf8'),
  'app.json': readFileSync(join(root, 'examples', 'parcels', 'app.json'), 'utf8'),
});

test('bash 常用命令，写过的挂载点回报', async () => {
  studio(parcels());
  const ls = await exec('ls');
  assert.equal(ls.exitCode, 0);
  assert.match(ls.stdout, /App\.tsx/);
  const grep = await exec("grep -n 'stored(' App.tsx | head -3");
  assert.match(grep.stdout, /stored/);
  assert.deepEqual(grep.wrote, []);
  const edit = await exec("sed -i 's/取快递/拿快递/' app.json && echo '// x' > note.ts && rm parse.test.ts");
  assert.equal(edit.exitCode, 0);
  assert.deepEqual(edit.wrote, ['/app']);
  assert.match((await fs('read', '/app/app.json')).content, /拿快递/);
  assert.equal((await fs('read', '/app/note.ts')).content, '// x\n');
  assert.equal((await fs('read', '/app/parse.test.ts')).content, null);
  assert.match((await exec('cat /sdk/rucgo.ts | head -1')).stdout, /SDK/);
});

test('只读挂载写不进去，说清楚', async () => {
  studio(parcels());
  const redirect = await exec('echo x > /sdk/rucgo.ts');
  assert.notEqual(redirect.exitCode, 0);
  assert.match(redirect.stderr, /\/sdk 是只读的/);
  const rm = await exec('rm /docs/capabilities.md');
  assert.notEqual(rm.exitCode, 0);
  assert.match(rm.stderr, /\/docs 是只读的/);
  assert.match((await exec('head -1 /sdk/rucgo.ts')).stdout, /SDK/);
  assert.equal((await exec('cat /docs/capabilities.md')).exitCode, 0);
  assert.match((await fs('write', '/sdk/x.ts', '1')).error, /EROFS/);
});

test('文件工具和 bash 看到的是同一份', async () => {
  studio(parcels());
  assert.deepEqual(await fs('write', '/app/lib/util.ts', 'export const x = 1;\n'), {});
  assert.match((await exec('cat lib/util.ts')).stdout, /x = 1/);
  await exec("echo 'y' > /tmp/t.txt");
  assert.equal((await fs('read', '/tmp/t.txt')).content, 'y\n');
  assert.match((await fs('read', '/app/lib')).error, /EISDIR/);
});

test('Remi 那一边：没有 rucgo，挂载照用', async () => {
  ctx.__shellStart(
    JSON.stringify({
      profile: 'remi',
      cwd: '/work',
      mounts: [
        { at: '/work', files: {} },
        { at: '/skills', files: { 'visitor/SKILL.md': '# 访客入校\n' }, readOnly: true },
      ],
    }),
  );
  assert.match((await exec('cat /skills/visitor/SKILL.md')).stdout, /访客入校/);
  assert.equal((await exec('rucgo check')).exitCode, 127);
  assert.match((await exec('python3 -c 1')).stderr, /run_code/);
  const w = await exec("echo '1,2' > a.csv && pwd");
  assert.equal(w.stdout, '/work\n');
  assert.deepEqual(w.wrote, ['/work']);
  assert.equal((await fs('read', '/work/a.csv')).content, '1,2\n');
});

test('不开放的命令', async () => {
  studio(parcels());
  assert.notEqual((await exec('curl https://example.com')).exitCode, 0);
  assert.notEqual((await exec('npm i left-pad')).exitCode, 0);
});

test('没有的工具说清楚该用什么', async () => {
  studio(parcels());
  const py = await exec('python3 -c "print(1)"');
  assert.equal(py.exitCode, 127);
  assert.match(py.stderr, /rucgo run/);
  assert.doesNotMatch(py.stderr, /Node\.js/);
  assert.match((await exec('node -e 1')).stderr, /rucgo run/);
  assert.match((await exec('sleep 1')).stderr, /此刻的文件/);
});

test('rucgo run：--help 给用法，不写扩展名也认', async () => {
  studio(parcels());
  const help = await exec('rucgo run --help');
  assert.equal(help.exitCode, 0);
  assert.match(help.stdout, /用法/);
  const r = await exec("cat > probe.ts <<'EOF'\nconsole.log('hi')\nEOF\nrucgo run probe");
  assert.equal(r.exitCode, 0, r.stderr);
  assert.match(r.stdout, /hi/);
});

test('死循环被挡住', async () => {
  studio(parcels());
  const r = await exec('while true; do :; done');
  assert.notEqual(r.exitCode, 0);
});

test('rucgo check：编译错误带行号，正常时交给宿主', async () => {
  studio(parcels());
  const ok = await exec('rucgo check');
  assert.equal(ok.exitCode, 0, ok.stderr);
  assert.match(ok.stdout, /声明/);
  await exec("printf 'export default function App() {\\n  return <Page title=\"x\">\\n}\\n' > App.tsx");
  const bad = await exec('rucgo check');
  assert.equal(bad.exitCode, 1);
  assert.match(bad.stderr, /App\.tsx:\d+/);
});

test('rucgo test 跑 node:test 写的测试', async () => {
  studio(parcels());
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
  studio(parcels());
  await exec(`echo "import { parseSms } from './parse.ts'; console.log('hi', typeof parseSms);" > try.ts`);
  const r = await exec('rucgo run try.ts');
  assert.equal(r.exitCode, 0, r.stderr);
  assert.match(r.stdout, /hi/);
});

test('同一条命令里刚写的文件 rucgo run 认得；/app 以外（/tmp）与相对路径也行', async () => {
  studio(parcels());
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

test('预览命令转给宿主：open 先编译，其余原样带参数', async () => {
  studio(parcels());
  calls.length = 0;
  const open = await exec('rucgo open');
  assert.equal(open.exitCode, 0, open.stderr);
  assert.match(open.stdout, /重开了：true/);
  const tap = await exec('rucgo tap 12 actions.0');
  assert.equal(tap.exitCode, 0, tap.stderr);
  const set = await exec("rucgo set 7 '取 件'");
  assert.equal(set.exitCode, 0, set.stderr);
  assert.deepEqual(
    calls.map((c) => (c.op === 'dev' ? [c.name, c.args] : [c.op])),
    [['open'], ['tap', ['12', 'actions.0']], ['set', ['7', '取 件']]],
  );
  const failed = await exec('rucgo ui boom');
  assert.notEqual(failed.exitCode, 0);
  assert.doesNotMatch(failed.stderr, /app\.js/);
  assert.match(failed.stderr, /parse\.ts:\d+:1/);
  assert.match((await exec('rucgo ui boom old')).stderr, /app\.js:\d+/);
});

test('预览命令的用法：--help、rucgo help 里列出、拼错时说可用的', async () => {
  studio(parcels());
  calls.length = 0;
  assert.match((await exec('rucgo tap --help')).stdout, /rucgo tap <编号>/);
  assert.match((await exec('rucgo help')).stdout, /rucgo shot/);
  const wrong = await exec('rucgo toString');
  assert.equal(wrong.exitCode, 2);
  assert.match(wrong.stderr, /可用 check、run、test、open、web、ui/);
  assert.equal(calls.length, 0);
});

test('rucgo web：用法在外壳里，子命令原样交给宿主，不换算行号', async () => {
  studio(parcels());
  calls.length = 0;
  assert.match((await exec('rucgo web')).stderr, /rucgo web open <网址>/);
  assert.match((await exec('rucgo web click --help')).stdout, /--accept/);
  assert.equal((await exec('rucgo web toString')).exitCode, 2);
  assert.equal(calls.length, 0);
  await exec("rucgo web eval 'document.title' ");
  assert.deepEqual(calls.at(-1), { op: 'web', name: 'eval', args: ['document.title'] });
});
