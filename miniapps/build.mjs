// 把示例应用（miniapps/examples/<id>/App.tsx）编译成一个 JS 文件，放到 test/fixtures/miniapps/<id>.js，
// 再生成它的清单 <id>.manifest.json。示例应用不进 App（没有内置应用），只给测试用：取快递、研讨间
// 覆盖了短信、通知按钮、对外接口、定时后台等运行时功能。
//
// JSX 编译成 __h()（运行时在 assets/miniapp/runtime.js 里定义），应用导出的 App 挂到全局。
// target es2020：QuickJS 认得到这一版。
//
// 清单 = 手写的 app.json（编号、名字、图标、介绍）+ 检查模式跑一遍应用顶层收集到的声明
// （渠道、短信条件、有没有磁贴、对外接口的说明与类型）。
import { build } from 'esbuild';
import { readdirSync, existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import { writeAppTypings } from './studio/app-types.mjs';
import { reactivity } from './studio/reactivity.ts';

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '..', 'test', 'fixtures', 'miniapps');
const src = join(here, 'examples');
mkdirSync(out, { recursive: true });
const runtime = readFileSync(join(here, '..', 'assets', 'miniapp', 'runtime.js'), 'utf8');
const entry = (d) => ['App.tsx', 'App.jsx'].map((f) => join(src, d, f)).find(existsSync);
const apps = readdirSync(src).filter((d) => entry(d));

// 应用里写 import … from 'rucgo' / 'rucgo/ui'，指到 sdk/ 下。
// import … from 'app:parcels' 换成按那个应用清单生成的一段：view 读存下来的数据，action 叫它跑。
const sdk = {
  name: 'rucgo-sdk',
  setup(b) {
    b.onResolve({ filter: /^rucgo(\/ui)?$/ }, (a) => ({ path: join(here, 'sdk', a.path === 'rucgo' ? 'rucgo.ts' : 'ui.ts') }));
    b.onResolve({ filter: /^app:/ }, (a) => ({ path: a.path.slice(4), namespace: 'app' }));
    // 应用自己的文件先过一道变换（和手机上 compile.ts 同一份）：回调缓存、推迟读取、状态位置。
    b.onLoad({ filter: /\.[jt]sx?$/ }, (a) => {
      if (!a.path.startsWith(src + '/')) return undefined;
      const code = reactivity(readFileSync(a.path, 'utf8'), a.path).code;
      return { contents: code, loader: a.path.endsWith('x') ? a.path.slice(-3) : a.path.slice(-2) };
    });
    b.onLoad({ filter: /.*/, namespace: 'app' }, (a) => {
      const file = join(out, `${a.path}.manifest.json`);
      if (!existsSync(file)) return { errors: [{ text: `没有应用 ${a.path}（或者它还没编译）` }] };
      const { exports = {} } = JSON.parse(readFileSync(file, 'utf8'));
      const lines = [`import { remoteApp } from 'rucgo';`, `const app = remoteApp(${JSON.stringify(a.path)});`];
      for (const [name, e] of Object.entries(exports)) {
        lines.push(`export const ${name} = app.${e.kind === 'view' ? 'view' : 'action'}(${JSON.stringify(name)});`);
      }
      return { contents: lines.join('\n'), loader: 'js', resolveDir: here };
    });
  },
};

/** 检查模式：在 node 里跑一遍应用顶层，能力调用都挂着不回，只收集声明。 */
function inspect(bundle) {
  const ctx = { console: { log() {}, warn() {}, error() {} } };
  ctx.globalThis = ctx;
  vm.createContext(ctx);
  vm.runInContext(runtime, ctx);
  vm.runInContext(bundle, ctx);
  const declared = ctx.__rucgoDeclarations ?? { sms: [], tile: false };
  const exports = {};
  for (const [name, v] of Object.entries(ctx.__app ?? {})) {
    if (v?.kind === 'view') exports[name] = { kind: 'view', describe: v.describe, type: v.type.json, ...(v.card ? { card: v.card } : {}) };
    if (v?.kind === 'action') {
      exports[name] = { kind: 'action', describe: v.describe, input: v.input.json, ...(v.output ? { output: v.output.json } : {}), consequence: v.consequence, ...(v.always ? { always: true } : {}), ...(v.card ? { card: v.card } : {}), replies: true };
    }
  }
  return { declared, exports, home: typeof ctx.App === 'function' };
}

// 被别的应用 import 的先编（它的清单要先有）：没有依赖的排前面。
// 只看 import 语句（行首的），注释里提到的不算。
const deps = (id) =>
  [...readFileSync(entry(id), 'utf8').matchAll(/^import[^\n]*from\s+['"]app:([\w-]+)['"]/gm)]
    .map((m) => m[1])
    .filter((d) => d !== id);
const order = [];
const visiting = new Set();
const visit = (id) => {
  if (order.includes(id)) return;
  if (visiting.has(id)) throw new Error(`应用互相 import 成了一个圈：${[...visiting, id].join(' → ')}`);
  visiting.add(id);
  deps(id).forEach(visit);
  visiting.delete(id);
  order.push(id);
};
apps.forEach(visit);

for (const id of order) {
  const outfile = join(out, `${id}.js`);
  await build({
    entryPoints: [entry(id)],
    bundle: true,
    plugins: [sdk],
    format: 'iife',
    globalName: '__app',
    footer: { js: 'globalThis.App = (__app || {}).default;' },
    // 用不常见的名字：应用里常有叫 h 的变量（磁贴的 ({ w, h })），挡住了 h() 就全错。
    jsxFactory: '__h',
    jsxFragment: '__Fragment',
    target: 'es2020',
    charset: 'utf8',
    legalComments: 'none',
    outfile,
  });
  const hand = join(src, id, 'app.json');
  if (!existsSync(hand)) throw new Error(`${id} 缺 app.json（编号、名字、图标、介绍）`);
  const meta = JSON.parse(readFileSync(hand, 'utf8'));
  if (meta.id !== id) throw new Error(`${id}/app.json 里的 id 是 ${meta.id}，要和文件夹同名`);
  const { declared, exports, home } = inspect(readFileSync(outfile, 'utf8'));
  const manifest = {
    ...meta,
    uses: deps(id),
    ...(declared.channels ? { channels: declared.channels } : {}),
    ...(declared.sms.length ? { sms: { contains: [...new Set(declared.sms.flat())] } } : {}),
    ...(declared.mail?.length ? { mail: declared.mail } : {}),
    ...(declared.events?.length ? { events: [...new Set(declared.events)] } : {}),
    tile: declared.tile,
    ...(declared.settings ? { settings: true, ...(home ? {} : { home: false }) } : {}),
    ...(declared.every ? { every: declared.every } : {}),
    ...(declared.wraps?.length ? { wraps: [...new Set(declared.wraps)] } : {}),
    ...(declared.hooks?.length ? { hooks: declared.hooks } : {}),
    ...(declared.replaces?.length ? { replaces: [...new Set(declared.replaces)] } : {}),
    ...(declared.skills?.length ? { skills: declared.skills } : {}),
    exports,
  };
  writeFileSync(join(out, `${id}.manifest.json`), JSON.stringify(manifest, null, 2) + '\n');
  console.log(`${id} → test/fixtures/miniapps/${id}.js、${id}.manifest.json`);
}

// 电脑上 npm run check 认 app:<id> 用的声明（.types/apps.d.ts，不进仓库）。
writeAppTypings(out);
