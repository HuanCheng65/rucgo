// 制作环境：给写应用的模型一个 bash（just-bash，内存文件系统），外加 rucgo 命令。
//
// 文件系统：/app 是应用项目（可写），/sdk、/docs 只读（写了会被还原并报错）。
// 每次 exec 之后把 /app 的改动交回宿主存进草稿。
//
// rucgo 子命令里要宿主做的（试画、跑代码要另起一个带运行时的 QuickJS、调能力）经 host() 交出去，
// 宿主做完用 __hostReply 回。宿主是手机上的 Dart，也可以是电脑上的 node CLI。
import { Bash, defineCommand } from 'just-bash/browser';
import { compile, mapPositions, type AppExports, type CompileProblem } from './compile.ts';

export type HostCall =
  | { op: 'check'; code: string; files: Record<string, string> }
  | { op: 'run'; code: string; file: string };

export interface HostReply {
  /** 给模型看的文字。 */
  text: string;
  ok: boolean;
}

type Host = (call: HostCall) => Promise<HostReply>;

const COMMANDS = [
  'echo', 'cat', 'printf', 'ls', 'mkdir', 'rmdir', 'touch', 'rm', 'cp', 'mv', 'pwd', 'head', 'tail', 'wc', 'stat',
  'grep', 'egrep', 'fgrep', 'rg', 'sed', 'awk', 'sort', 'uniq', 'cut', 'paste', 'tr', 'nl', 'tee', 'find', 'basename',
  'dirname', 'tree', 'xargs', 'true', 'false', 'jq', 'diff', 'seq', 'expr', 'date', 'which', 'help', 'tac', 'column',
] as const;

const RUN_HINT = '要试一段代码，写成 .ts 文件再 rucgo run <文件>（console.log 的输出会显示出来）；要算哈希或比文件用 diff。';
const MISSING: [string, string][] = [
  ['python3', RUN_HINT],
  ['python', RUN_HINT],
  ['node', RUN_HINT],
  ['npm', '依赖不用装，SDK 已经在 /sdk 里。'],
  ['npx', '类型检查用 rucgo check。'],
  ['tsc', '类型检查用 rucgo check。'],
  ['md5sum', '比较两个文件用 diff。'],
  ['sleep', '不需要等：rucgo 和其他命令读到的都是此刻的文件。'],
  ['curl', '不能上网，学校数据通过 SDK 的能力取。'],
  ['wget', '不能上网，学校数据通过 SDK 的能力取。'],
];

/** 输出最多给模型看多少（与 pi 相同的思路：截断并说明）。 */
const MAX_LINES = 400;
const MAX_CHARS = 30000;

function clip(s: string) {
  let lines = s.split('\n');
  let note = '';
  if (lines.length > MAX_LINES) {
    note = `\n[输出共 ${lines.length} 行，只显示前 ${MAX_LINES} 行]`;
    lines = lines.slice(0, MAX_LINES);
  }
  let out = lines.join('\n');
  if (out.length > MAX_CHARS) {
    out = out.slice(0, MAX_CHARS);
    note = `\n[输出过长，只显示前 ${MAX_CHARS} 个字符]`;
  }
  return out + note;
}

function formatProblems(problems: CompileProblem[]) {
  return problems
    .map((p) => `${p.file.replace(/^\/app\//, '')}${p.line ? `:${p.line}${p.column ? `:${p.column}` : ''}` : ''}  ${p.message}`)
    .join('\n');
}

export interface StudioOptions {
  /** /app 下的项目文件，路径相对 /app。 */
  project: Record<string, string>;
  /** /sdk 下的 SDK（类型与源码），路径相对 /sdk。 */
  sdk: Record<string, string>;
  /** /docs 下的说明（能力目录等），路径相对 /docs。 */
  docs?: Record<string, string>;
  /** 已安装应用的对外接口。 */
  apps?: Record<string, AppExports>;
  host: Host;
}

export class Studio {
  private bash: Bash;
  private readonly fixed: Record<string, string>;
  private snapshot: Record<string, string>;

  constructor(private readonly opts: StudioOptions) {
    const files: Record<string, string> = {};
    for (const [p, c] of Object.entries(opts.sdk)) files[`/sdk/${p}`] = c;
    for (const [p, c] of Object.entries(opts.docs ?? {})) files[`/docs/${p}`] = c;
    this.fixed = { ...files };
    for (const [p, c] of Object.entries(opts.project)) files[`/app/${p}`] = c;
    this.snapshot = { ...opts.project };
    const rucgo = defineCommand('rucgo', (args, ctx) => this.rucgo(args, ctx.cwd));
    // 模型常顺手去找的工具：说清楚没有，以及该用什么。
    const missing = MISSING.map(([name, hint]) =>
      defineCommand(name, async () => ({ stdout: '', stderr: `${name}：这个环境没有 ${name}。${hint}\n`, exitCode: 127 })),
    );
    this.bash = new Bash({
      files,
      cwd: '/app',
      commands: [...COMMANDS],
      customCommands: [rucgo, ...missing],
      // 死循环靠它挡住；每条命令在 QuickJS 里约 0.1 ms。
      executionLimits: { maxCommandCount: 20000, maxLoopIterations: 20000 },
      env: { HOME: '/app', PATH: '/bin' },
    });
  }

  private tmpReady = false;

  /** 跑一条命令。changed：/app 下变了的文件（null = 删了）。 */
  async exec(command: string): Promise<{
    stdout: string;
    stderr: string;
    exitCode: number;
    changed: Record<string, string | null>;
  }> {
    // 草稿、试跑的文件可以放 /tmp：开头建好（files 里只能给文件，建不出空目录）。
    if (!this.tmpReady) {
      await this.bash.fs.mkdir('/tmp', { recursive: true });
      this.tmpReady = true;
    }
    const r = await this.bash.exec(command);
    let stderr = r.stderr;
    // 只读目录被改了：还原，告诉模型。
    const touched: string[] = [];
    for (const dir of ['/sdk', '/docs']) {
      const now = await this.read(dir);
      for (const [p, c] of Object.entries(now)) {
        const full = `${dir}/${p}`;
        if (this.fixed[full] !== c) {
          touched.push(full);
          if (this.fixed[full] == null) await this.bash.fs.rm(full);
          else await this.bash.fs.writeFile(full, this.fixed[full]);
        }
      }
      for (const full of Object.keys(this.fixed)) {
        if (full.startsWith(dir + '/') && !(full.slice(dir.length + 1) in now)) {
          touched.push(full);
          await this.bash.fs.mkdir(full.slice(0, full.lastIndexOf('/')), { recursive: true });
          await this.bash.fs.writeFile(full, this.fixed[full]);
        }
      }
    }
    if (touched.length) stderr += `${touched.join('、')} 是只读的，改动已还原\n`;
    const now = await this.read('/app');
    const changed: Record<string, string | null> = {};
    for (const [p, c] of Object.entries(now)) if (this.snapshot[p] !== c) changed[p] = c;
    for (const p of Object.keys(this.snapshot)) if (!(p in now)) changed[p] = null;
    this.snapshot = now;
    return { stdout: clip(r.stdout), stderr: clip(stderr), exitCode: r.exitCode, changed };
  }

  /** 项目当前的文件（相对 /app）。 */
  files() {
    return { ...this.snapshot };
  }

  /** 宿主直接改了文件（模型的 write/edit 工具）：同步进来。 */
  async put(path: string, content: string | null) {
    const full = `/app/${path}`;
    if (content == null) await this.bash.fs.rm(full, { force: true });
    else {
      await this.bash.fs.mkdir(full.slice(0, full.lastIndexOf('/')), { recursive: true });
      await this.bash.fs.writeFile(full, content);
    }
    if (content == null) delete this.snapshot[path];
    else this.snapshot[path] = content;
  }

  /** 编译项目，入口默认 App.tsx。[project] 是 /app 下的文件，默认取上一条命令结束时的；[extra] 是
   *  /app 以外要一起编的文件（绝对路径，如 /tmp/t.ts）。入口在 /app 下的写相对路径。 */
  compile(entry = 'App.tsx', project = this.snapshot, extra: Record<string, string> = {}) {
    const files: Record<string, string> = { ...extra };
    for (const [p, c] of Object.entries(this.fixed)) files[p] = c;
    for (const [p, c] of Object.entries(project)) files[`/app/${p}`] = c;
    return compile({ files, entry: entry.startsWith('/') ? entry : `/app/${entry}`, apps: this.opts.apps });
  }

  private async read(dir: string): Promise<Record<string, string>> {
    const out: Record<string, string> = {};
    const walk = async (d: string) => {
      if (!(await this.bash.fs.exists(d))) return;
      for (const name of await this.bash.fs.readdir(d)) {
        const p = `${d}/${name}`;
        if ((await this.bash.fs.stat(p)).isDirectory) await walk(p);
        else out[p.slice(dir.length + 1)] = await this.bash.fs.readFile(p);
      }
    };
    await walk(dir);
    return out;
  }

  private async rucgo(args: string[], cwd = '/app') {
    // 按命令跑到这里时的文件算：同一条命令里刚写的（cat > x <<EOF; rucgo run x）也要认得。
    const live = await this.read('/app');
    const ok = (text: string) => ({ stdout: text.endsWith('\n') ? text : text + '\n', stderr: '', exitCode: 0 });
    const fail = (text: string, code = 1) => ({ stdout: '', stderr: text.endsWith('\n') ? text : text + '\n', exitCode: code });
    const [sub, ...rest] = args;
    switch (sub) {
      case 'check': {
        const r = this.compile('App.tsx', live);
        if (!r.ok) return fail(`编译失败：\n${formatProblems(r.problems)}`);
        const reply = await this.opts.host({ op: 'check', code: r.code, files: live });
        const text = mapPositions(reply.text, r.lines);
        return reply.ok ? ok(text) : fail(text);
      }
      case 'run': {
        let file = rest[0];
        if (!file || file === '--help' || file === '-h') {
          return (file ? ok : (t: string) => fail(t, 2))(
            '用法：rucgo run <文件>\n运行一个 .ts/.tsx 文件（可以在 /app 里，也可以在 /tmp 这类地方），显示 console 的输出。\n'
              + '文件里可以直接 import SDK、import 项目里的其他文件，顶层可以 await；能力只读，写操作会被拦下并列出。',
          );
        }
        // 没写扩展名时按 .ts、.tsx 找。
        if (!/\.[a-z]+$/.test(file)) {
          for (const ext of ['.ts', '.tsx']) {
            const p = resolvePath(file.startsWith('/') ? file + ext : `${cwd}/${file}${ext}`);
            if ((p.startsWith('/app/') && p.slice(5) in live) || (!p.startsWith('/app/') && (await this.bash.fs.exists(p)))) {
              file += ext;
              break;
            }
          }
        }
        const full = resolvePath(file.startsWith('/') ? file : `${cwd}/${file}`);
        const extra: Record<string, string> = {};
        const entry = full.startsWith('/app/') ? full.slice(5) : full;
        if (full.startsWith('/app/')) {
          if (!(entry in live)) return fail(`找不到 ${file}`);
        } else {
          if (!(await this.bash.fs.exists(full)) || (await this.bash.fs.stat(full)).isDirectory) return fail(`找不到 ${file}`);
          extra[full] = await this.bash.fs.readFile(full);
        }
        const rel = entry;
        const r = this.compile(entry, live, extra);
        if (!r.ok) return fail(`编译失败：\n${formatProblems(r.problems)}`);
        const reply = await this.opts.host({ op: 'run', code: r.code, file: rel });
        const text = mapPositions(reply.text, r.lines);
        return reply.ok ? ok(text) : fail(text);
      }
      case 'test': {
        const files = Object.keys(live).filter((p) => /\.test\.tsx?$/.test(p) && (!rest.length || rest.some((f) => p.includes(f))));
        if (!files.length) return fail('没有测试文件（*.test.ts）');
        let out = '';
        let failed = 0;
        for (const f of files) {
          const r = this.compile(f, live);
          if (!r.ok) {
            failed++;
            out += `✗ ${f}\n编译失败：\n${formatProblems(r.problems)}\n`;
            continue;
          }
          const reply = await this.opts.host({ op: 'run', code: r.code, file: f });
          if (!reply.ok) failed++;
          out += `${reply.ok ? '✓' : '✗'} ${f}\n${mapPositions(reply.text, r.lines)}\n`;
        }
        return failed ? fail(out) : ok(out);
      }
      case undefined:
      case 'help':
      case '--help':
        return ok(
          [
            'rucgo check        编译、类型检查、试画首页，列出问题和界面大纲',
            'rucgo run <文件>   运行一个文件，显示 console 输出；能力只读，写操作会被拦下',
            'rucgo test [名字]  运行 *.test.ts（node:test 与 node:assert 的常用写法）',
          ].join('\n'),
        );
      default:
        return fail(`rucgo: 没有 ${sub} 子命令，可用 check、run、test`, 2);
    }
  }
}

// ---------------------------------------------------------------- 给 QuickJS 里的宿主用
//
// Dart 那边：__studioStart(json) 建环境；__studioExec(id, 命令) 发起一次执行；之后反复排空异步任务、
// 读 __studioTake() 拿到要宿主做的事（host 调用）与执行结果；host 做完调 __hostReply(编号, json)。

const pendingHost = new Map<number, (r: HostReply) => void>();
const outbox: unknown[] = [];
let nextHost = 1;
let studio: Studio | null = null;

const g = globalThis as any;
g.__studioStart = (json: string) => {
  const o = JSON.parse(json);
  studio = new Studio({
    ...o,
    host: (call: HostCall) =>
      new Promise<HostReply>((resolve) => {
        const id = nextHost++;
        pendingHost.set(id, resolve);
        outbox.push({ type: 'host', id, call });
      }),
  });
};
g.__studioExec = (id: number, command: string) => {
  studio!.exec(command).then(
    (r) => outbox.push({ type: 'done', id, result: r }),
    (e) => outbox.push({ type: 'done', id, result: { stdout: '', stderr: `${e?.message ?? e}\n`, exitCode: 1, changed: {} } }),
  );
};
g.__studioPut = (path: string, content: string | null) => {
  studio!.put(path, content).catch(() => {});
};
g.__studioCompile = (entry?: string) => JSON.stringify(studio!.compile(entry));
g.__hostReply = (id: number, json: string) => {
  const resolve = pendingHost.get(id);
  pendingHost.delete(id);
  resolve?.(JSON.parse(json));
};
g.__studioTake = () => JSON.stringify(outbox.splice(0));
g.RucgoStudio = { Studio, compile };

/** 去掉路径里的 . 与 ..。 */
function resolvePath(path: string) {
  const out: string[] = [];
  for (const part of path.split('/')) {
    if (part === '' || part === '.') continue;
    if (part === '..') out.pop();
    else out.push(part);
  }
  return '/' + out.join('/');
}
