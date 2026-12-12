// 手机上编译迷你应用：把项目里的 .ts/.tsx 去类型、转 JSX、改成 CommonJS（sucrase），再串成一个
// 与电脑上 esbuild 产物同样用法的 IIFE：入口模块的导出挂到 globalThis.__app，默认导出是 App。
//
// 不做类型检查（那要 tsc）。import 能认的：
//   'rucgo' / 'rucgo/ui'   → /sdk 下的 SDK 源码，同样现编
//   'node:test'、'node:assert[/strict]' → /sdk/node 下的小实现（测试用）
//   'app:<id>'             → 按那个应用清单生成的一段（同 build.mjs）
//   './x'、'../x'          → 项目里的文件，可省 .ts/.tsx
import { transform } from 'sucrase';
import { reactivity } from './reactivity.ts';

export interface CompileProblem {
  file: string;
  line?: number;
  column?: number;
  message: string;
}

export interface AppExports {
  [name: string]: { kind: 'view' | 'action' };
}

export interface CompileInput {
  /** 路径 → 内容。项目文件放在 /app 下，SDK 在 /sdk 下。 */
  files: Record<string, string>;
  /** 入口，默认 /app/App.tsx。 */
  entry?: string;
  /** 已安装应用的对外接口，给 import … from 'app:<id>' 用。 */
  apps?: Record<string, AppExports>;
}

export type CompileResult =
  | { ok: true; code: string; modules: string[]; uses: string[]; lines: { file: string; start: number; end: number }[] }
  | { ok: false; problems: CompileProblem[] };

const SDK: Record<string, string> = {
  rucgo: '/sdk/rucgo.ts',
  'rucgo/ui': '/sdk/ui.ts',
  // 测试文件里的 node:test / node:assert 换成 SDK 里的同名小实现，电脑上 node --test 照样能跑。
  'node:test': '/sdk/node/test.ts',
  'node:assert': '/sdk/node/assert.ts',
  'node:assert/strict': '/sdk/node/assert.ts',
};

function dirOf(path: string) {
  return path.slice(0, path.lastIndexOf('/')) || '/';
}

function join(dir: string, rel: string) {
  const parts = dir.split('/').filter(Boolean);
  for (const p of rel.split('/')) {
    if (p === '' || p === '.') continue;
    if (p === '..') parts.pop();
    else parts.push(p);
  }
  return '/' + parts.join('/');
}

export function compile(input: CompileInput): CompileResult {
  const { files, apps = {} } = input;
  const entry = input.entry ?? '/app/App.tsx';
  const problems: CompileProblem[] = [];
  const modules = new Map<string, string>(); // 模块编号（路径或 app:id）→ 函数体
  const deps = new Map<string, Record<string, string>>(); // 模块 → { 写法 → 模块编号 }
  const uses = new Set<string>();

  const resolve = (from: string, spec: string): string | null => {
    if (spec in SDK) return SDK[spec];
    if (spec.startsWith('app:')) return spec;
    if (!spec.startsWith('.') && !spec.startsWith('/')) return null;
    const base = spec.startsWith('/') ? spec : join(dirOf(from), spec);
    for (const p of [base, base + '.ts', base + '.tsx', base + '/index.ts', base + '/index.tsx']) {
      if (p in files) return p;
    }
    return null;
  };

  const visit = (id: string) => {
    if (modules.has(id)) return;
    modules.set(id, '');
    if (id.startsWith('app:')) {
      const name = id.slice(4);
      uses.add(name);
      const ex = apps[name];
      if (!ex) {
        problems.push({ file: id, message: `没有应用 ${name}，或者它没有对外接口` });
        return;
      }
      const lines = [
        `var rucgo = require('rucgo');`,
        `var app = rucgo.remoteApp(${JSON.stringify(name)});`,
        ...Object.entries(ex).map(
          ([n, e]) => `exports[${JSON.stringify(n)}] = app.${e.kind === 'view' ? 'view' : 'action'}(${JSON.stringify(n)});`,
        ),
      ];
      deps.set(id, { rucgo: SDK.rucgo });
      modules.set(id, lines.join('\n'));
      visit(SDK.rucgo);
      return;
    }
    const source = files[id];
    if (source == null) {
      problems.push({ file: id, message: '找不到文件' });
      return;
    }
    let code: string;
    try {
      // 应用自己的文件先过一道回调缓存、推迟读取、状态位置的变换（SDK 不过）。
      const input = id.startsWith('/sdk/') || !/\.[jt]sx?$/.test(id) ? source : reactivity(source, id).code;
      code = transform(input, {
        transforms: id.endsWith('.tsx') || id.endsWith('.jsx') ? ['typescript', 'jsx', 'imports'] : ['typescript', 'imports'],
        jsxPragma: '__h',
        jsxFragmentPragma: '__Fragment',
        production: true,
        disableESTransforms: true,
        filePath: id,
      }).code;
    } catch (e: any) {
      const m = /\((\d+):(\d+)\)/.exec(String(e?.message));
      problems.push({
        file: id,
        line: m ? Number(m[1]) : undefined,
        column: m ? Number(m[2]) : undefined,
        message: String(e?.message ?? e).replace(/\s*\(\d+:\d+\)\s*$/, ''),
      });
      return;
    }
    const table: Record<string, string> = {};
    // sucrase 把 import 改成了 require('…')：逐个找出来解析。
    for (const m of code.matchAll(/\brequire\((['"])([^'"]+)\1\)/g)) {
      const spec = m[2];
      const target = resolve(id, spec);
      if (!target) {
        const line = source.split('\n').findIndex((l) => l.includes(`'${spec}'`) || l.includes(`"${spec}"`));
        problems.push({
          file: id,
          line: line >= 0 ? line + 1 : undefined,
          message: spec.startsWith('.')
            ? `找不到 ${spec}`
            : `不能引入 ${spec}：只能引入 rucgo、rucgo/ui、app:<应用>、node:test、node:assert 和项目里的文件`,
        });
        continue;
      }
      table[spec] = target;
    }
    deps.set(id, table);
    modules.set(id, code);
    for (const t of Object.values(table)) visit(t);
  };

  visit(entry);
  if (problems.length) return { ok: false, problems };

  const parts = ['(function () {', 'var __defs = {}, __cache = {};'];
  // 每个模块在产物里从第几行起（sucrase 保持行号不变），报错位置据此换回源文件的行号。
  const lines: { file: string; start: number; end: number }[] = [];
  let at = 3; // 模块开头那行（__defs[…] = …）所在的行号
  for (const [id, body] of modules) {
    const n = body.split('\n').length;
    lines.push({ file: id, start: at + 1, end: at + n });
    at += n + 2;
    // 入口可以写顶层 await（试跑的脚本常这样写）：包成 async 函数。没有 await 时照样同步跑完，
    // 导出在加载完就有；出错交给 console.error，宿主据此判失败。
    const fn = id === entry ? 'async function' : 'function';
    parts.push(
      `__defs[${JSON.stringify(id)}] = [${JSON.stringify(deps.get(id) ?? {})}, ${fn} (require, module, exports) {\n${body}\n}];`,
    );
  }
  parts.push(
    `function __load(id) {
  if (__cache[id]) return __cache[id].exports;
  var def = __defs[id], module = { exports: {} };
  __cache[id] = module;
  var r = def[1](function (spec) { return __load(def[0][spec]); }, module, module.exports);
  if (r && typeof r.then === 'function') r.then(null, function (e) { console.error(e && e.stack ? e.message + '\\n' + e.stack : String(e)); });
  return module.exports;
}`,
    `globalThis.__app = __load(${JSON.stringify(entry)});`,
    `globalThis.App = globalThis.__app.default;`,
    '})();',
  );
  return { ok: true, code: parts.join('\n'), modules: [...modules.keys()], uses: [...uses], lines };
}

/** 把产物里的位置（app.js:行:列）换回源文件，如 App.tsx:12:5。 */
export function mapPositions(text: string, lines: { file: string; start: number; end: number }[]) {
  const mapped = text.replace(/app\.js:(\d+)(?::(\d+))?/g, (all, l, c) => {
    const line = Number(l);
    const m = lines.find((x) => line >= x.start && line <= x.end);
    if (!m) return all;
    return `${m.file.replace(/^\/app\//, '')}:${line - m.start + 1}${c ? `:${c}` : ''}`;
  });
  // 换不回去的是模块装载器自己的帧，对写应用没用。
  return mapped
    .split('\n')
    .filter((l) => !/^\s*at .*app\.js:\d+/.test(l))
    .join('\n');
}
