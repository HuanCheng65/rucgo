// 把每个应用（miniapps/<id>/App.jsx）编译成一个 JS 文件，放到 assets/miniapp/apps/<id>.js。
// JSX 编译成 __h()（运行时在 assets/miniapp/runtime.js 里定义），应用导出的 App 挂到全局。
// target es2020：QuickJS 认得到这一版。
import { build } from 'esbuild';
import { readdirSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '..', 'assets', 'miniapp', 'apps');
const entry = (d) => ['App.tsx', 'App.jsx'].map((f) => join(here, d, f)).find(existsSync);
const apps = readdirSync(here).filter((d) => d !== 'node_modules' && entry(d));

// 应用里写 import … from 'rucgo' / 'rucgo/ui'，指到 sdk/ 下。
const sdk = {
  name: 'rucgo-sdk',
  setup(b) {
    b.onResolve({ filter: /^rucgo(\/ui)?$/ }, (a) => ({ path: join(here, 'sdk', a.path === 'rucgo' ? 'rucgo.ts' : 'ui.ts') }));
  },
};

for (const id of apps) {
  await build({
    entryPoints: [entry(id)],
    bundle: true,
    plugins: [sdk],
    format: 'iife',
    globalName: '__app',
    footer: { js: 'globalThis.App = __app.default;' },
    // 用不常见的名字：应用里常有叫 h 的变量（磁贴的 ({ w, h })），挡住了 h() 就全错。
    jsxFactory: '__h',
    jsxFragment: '__Fragment',
    target: 'es2020',
    charset: 'utf8',
    legalComments: 'none',
    outfile: join(out, `${id}.js`),
  });
  console.log(`${id} → assets/miniapp/apps/${id}.js`);
}
