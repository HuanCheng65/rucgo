// 制作环境：共用外壳（shell/shell.ts）加 rucgo 命令。
//
// 挂载由宿主给：/app 是应用的草稿目录（手机上是真实文件夹，经 rucgo.fs 读写），/sdk、/docs 只读，
// /apps/<id> 是装上的应用（只读）。外壳不再存项目的副本：要用的时候现读 /app。
//
// rucgo 子命令里要宿主做的（试画、跑代码要另起一个带运行时的 QuickJS、调能力）经 host() 交出去，
// 宿主做完用 __hostReply 回。宿主是手机上的 Dart，也可以是电脑上的 node CLI。
import { defineCommand } from 'just-bash/browser';
import { normalize, Shell, type MountSpec } from '../shell/shell.ts';
import { compile, mapPositions, type AppExports, type CompileProblem } from './compile.ts';

export type HostCall =
  | { op: 'check'; code: string; files: Record<string, string> }
  | { op: 'run'; code: string; file: string }
  /** 用最新的草稿重开预览；settings 时接着打开设置页。 */
  | { op: 'open'; code: string; settings?: boolean }
  /** 操作预览：ui、tap、set、back、logs、store、call、hook、page、shot。 */
  | { op: 'dev'; name: string; args: string[] }
  /** 浏览器：open、back、snapshot、click、fill、press、source、eval、net、shot。 */
  | { op: 'web'; name: string; args: string[] };

export interface HostReply {
  /** 给模型看的文字。 */
  text: string;
  ok: boolean;
  /** 预览跑的是最新草稿（报错的行号能换回源文件）。 */
  draft?: boolean;
}

type Lines = { file: string; start: number; end: number }[];

/** 操作预览的子命令与用法（open 另算，它要先编译）。 */
const DEV: Record<string, string> = {
  ui: 'rucgo ui            预览正在看的那一页的大纲，能操作的节点后面有编号 #12',
  tap: 'rucgo tap <编号> [处理函数]  点一下；有多处能点时写 onRefresh、actions.0（顶栏第一个按钮）这类',
  set: 'rucgo set <编号> <值>  给输入框、开关、滑块、选项设值（调它的 onChange），选项写值或显示的字',
  back: 'rucgo back          退回上一页（调这一页的 onBack，和用户点返回一样）',
  logs: 'rucgo logs [条数]   这次打开以来的日志，默认最后 50 条',
  store: 'rucgo store [键]    预览存下的数据',
  call: "rucgo call <接口> [参数 JSON]  调应用的 view（看现在的值）或 action（跑一次）",
  hook: "rucgo hook [服务名] [JSON]  拿预览里存下的数据试跑 after、before、provide，看改了什么、拦不拦；JSON 换掉给它的数据",
  page: 'rucgo page [包装点] [--tap <编号> [值]] [--shot]  在后台打开真的 App 页面，看 wrap 加的东西出现了几处；--tap 点应用自己加的，--shot 附上图',
  shot: 'rucgo shot          截正在看的那一页的第一屏，图附在结果后面（花得多，排版、配色要看时再用）',
};

/** 浏览器的子命令与用法。 */
const WEB: Record<string, string> = {
  open: 'rucgo web open <网址>     在浏览器里打开网页（第一次用时开浏览器，这一轮做完就关）',
  back: 'rucgo web back           后退一页',
  snapshot: 'rucgo web snapshot [@编号|CSS 选择器]  页面上的文字、表格和能操作的元素（带编号 @e3）；给了编号或选择器只看那一块',
  click: 'rucgo web click <@编号> [--accept]  点一下；弹出确认框时默认点取消，加 --accept 点确定',
  fill: 'rucgo web fill <@编号> <文字>  在输入框里打字（替换原有内容）；下拉框写选项的字或值，勾选框写 on 或 off',
  press: 'rucgo web press <按键> [--accept]  按一个键：Enter、Tab、Escape、Backspace、ArrowDown 等',
  source: 'rucgo web source [@编号|CSS 选择器]  网页现在的 HTML；整页很长，重定向到文件再 grep',
  eval: "rucgo web eval '<脚本>'   在页面里跑一段 JS，打印最后一个表达式的值（可以 await）",
  net: 'rucgo web net [--all] [网址片段]  网页发过的请求（默认只列页面、XHR、fetch）；rucgo web net <n编号> 看请求与响应，rucgo web net <n编号> body 只输出响应正文',
  shot: 'rucgo web shot           截浏览器现在这一屏，图附在结果后面',
};

type Host = (call: HostCall) => Promise<HostReply>;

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
  ['curl', '没有 curl。要看网页和它发的请求用 rucgo web open <网址>、rucgo web net；应用里取数据用 SDK 的能力或 fetch。'],
  ['wget', '没有 wget。要看网页和它发的请求用 rucgo web open <网址>、rucgo web net；应用里取数据用 SDK 的能力或 fetch。'],
];

function formatProblems(problems: CompileProblem[]) {
  return problems
    .map((p) => `${p.file.replace(/^\/app\//, '')}${p.line ? `:${p.line}${p.column ? `:${p.column}` : ''}` : ''}  ${p.message}`)
    .join('\n');
}

export interface StudioOptions {
  /** 挂载表。要有 /app；/sdk 须是内存挂载（编译要用它的文件）。 */
  mounts: MountSpec[];
  /** 已安装应用的对外接口。 */
  apps?: Record<string, AppExports>;
  host: Host;
}

export class Studio {
  readonly shell: Shell;
  private readonly fixed: Record<string, string> = {};
  /** 最近一次编出的草稿（App.tsx 入口）的行号表：预览的报错按它换回源文件。 */
  private lines: Lines = [];

  constructor(private readonly opts: StudioOptions) {
    for (const m of opts.mounts) {
      if ((m.at === '/sdk' || m.at === '/docs') && 'files' in m) {
        for (const [p, c] of Object.entries(m.files)) this.fixed[`${m.at}/${p}`] = c;
      }
    }
    const rucgo = defineCommand('rucgo', (args, ctx) => this.rucgo(args, ctx.cwd));
    this.shell = new Shell({ mounts: opts.mounts, cwd: '/app', commands: [rucgo], missing: MISSING });
  }

  /** 项目当前的文件（相对 /app）。 */
  files() {
    return this.shell.tree('/app');
  }

  /** 编译项目，入口默认 App.tsx。[project] 是 /app 下的文件，默认现读；[extra] 是 /app 以外
   *  要一起编的文件（绝对路径，如 /tmp/t.ts）。入口在 /app 下的写相对路径。 */
  async compile(entry = 'App.tsx', project?: Record<string, string>, extra: Record<string, string> = {}) {
    const r = this.compileWith(entry, project ?? (await this.files()), extra);
    if (r.ok && !project && entry === 'App.tsx') this.lines = r.lines;
    return r;
  }

  private compileWith(entry: string, project: Record<string, string>, extra: Record<string, string> = {}) {
    const files: Record<string, string> = { ...extra };
    for (const [p, c] of Object.entries(this.fixed)) files[p] = c;
    for (const [p, c] of Object.entries(project)) files[`/app/${p}`] = c;
    return compile({ files, entry: entry.startsWith('/') ? entry : `/app/${entry}`, apps: this.opts.apps });
  }

  private async rucgo(args: string[], cwd = '/app') {
    // 按命令跑到这里时的文件算：同一条命令里刚写的（cat > x <<EOF; rucgo run x）也要认得。
    const live = await this.files();
    const fs = this.shell.fs;
    const ok = (text: string) => ({ stdout: text.endsWith('\n') ? text : text + '\n', stderr: '', exitCode: 0 });
    const fail = (text: string, code = 1) => ({ stdout: '', stderr: text.endsWith('\n') ? text : text + '\n', exitCode: code });
    const [sub, ...rest] = args;
    switch (sub) {
      case 'check': {
        const r = this.compileWith('App.tsx', live);
        if (!r.ok) return fail(`编译失败：\n${formatProblems(r.problems)}`);
        const reply = await this.opts.host({ op: 'check', code: r.code, files: live });
        if (reply.ok) this.lines = r.lines;
        const text = mapPositions(reply.text, r.lines);
        return reply.ok ? ok(text) : fail(text);
      }
      case 'open': {
        if (rest[0] && rest[0] !== 'settings') return fail('用法：rucgo open [settings]', 2);
        const r = this.compileWith('App.tsx', live);
        if (!r.ok) return fail(`编译失败：\n${formatProblems(r.problems)}`);
        this.lines = r.lines;
        const reply = await this.opts.host({ op: 'open', code: r.code, ...(rest[0] ? { settings: true } : {}) });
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
            const p = normalize(file.startsWith('/') ? file + ext : `${cwd}/${file}${ext}`);
            if ((p.startsWith('/app/') && p.slice(5) in live) || (!p.startsWith('/app/') && (await fs.exists(p)))) {
              file += ext;
              break;
            }
          }
        }
        const full = normalize(file.startsWith('/') ? file : `${cwd}/${file}`);
        const extra: Record<string, string> = {};
        const entry = full.startsWith('/app/') ? full.slice(5) : full;
        if (full.startsWith('/app/')) {
          if (!(entry in live)) return fail(`找不到 ${file}`);
        } else {
          if (!(await fs.exists(full)) || (await fs.stat(full)).isDirectory) return fail(`找不到 ${file}`);
          extra[full] = await fs.readFile(full);
        }
        const rel = entry;
        const r = this.compileWith(entry, live, extra);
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
          const r = this.compileWith(f, live);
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
      case 'web': {
        const [name, ...more] = rest;
        if (!name || name === 'help' || name === '--help' || name === '-h') {
          return (name ? ok : (t: string) => fail(t, 2))(
            ['看网页（学校系统、外部网站）长什么样、发了哪些请求，好照着写 fetch。只有一页，登录状态和 App 共用。', ...Object.values(WEB)].join('\n'),
          );
        }
        if (!Object.hasOwn(WEB, name)) return fail(`rucgo web: 没有 ${name} 子命令，可用 ${Object.keys(WEB).join('、')}`, 2);
        if (more[0] === '--help' || more[0] === '-h') return ok(WEB[name]);
        const reply = await this.opts.host({ op: 'web', name, args: more });
        return reply.ok ? ok(reply.text) : fail(reply.text);
      }
      case undefined:
      case 'help':
      case '--help':
        return ok(
          [
            'rucgo check        编译、类型检查、试画首页，列出问题和界面大纲；通过了预览也换成这一版',
            'rucgo run <文件>   运行一个文件，显示 console 输出；能力只读，写操作会被拦下',
            'rucgo test [名字]  运行 *.test.ts（node:test 与 node:assert 的常用写法）',
            '',
            '操作预览（用户在制作页的预览里看着同一个应用；能力只读，写操作会被拦下）：',
            'rucgo open [settings]  用最新代码重开预览，从首页（或设置页）开始，存储保留',
            ...Object.values(DEV),
            '',
            'rucgo web ...       浏览器：看网页、点、填，看网页发的请求（rucgo web help 看全部）',
          ].join('\n'),
        );
      default: {
        if (!Object.hasOwn(DEV, sub)) return fail(`rucgo: 没有 ${sub} 子命令，可用 check、run、test、open、web、${Object.keys(DEV).join('、')}`, 2);
        if (rest[0] === '--help' || rest[0] === '-h') return ok(DEV[sub]);
        const reply = await this.opts.host({ op: 'dev', name: sub, args: rest });
        const text = reply.draft === false ? reply.text : mapPositions(reply.text, this.lines);
        return reply.ok ? ok(text) : fail(text);
      }
    }
  }
}
