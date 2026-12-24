// 把共用外壳（shell/：just-bash + 挂载表）和制作环境（studio.ts：rucgo 命令、手机上的编译器）打成
// 一个文件 assets/miniapp/shell.js。Remi 用文件工具、App 里写应用时都在单独的 QuickJS 里加载它。
//
// just-bash 的浏览器版引了 node:zlib（gzip 命令用），这里换成一个会报错的桩：我们不开放 gzip。
import { build, transform } from 'esbuild';
import { sdkIndex } from './sdk-index.mjs';
import { uiProps } from './ui-props.mjs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';

const here = dirname(fileURLToPath(import.meta.url));
const outfile = join(here, '..', '..', 'assets', 'miniapp', 'shell.js');
await build({
  entryPoints: [join(here, '..', 'shell', 'main.ts')],
  bundle: true,
  format: 'iife',
  platform: 'browser',
  target: 'es2022',
  alias: { 'node:zlib': join(here, 'zlib-stub.js') },
  // QuickJS 里没有 performance（just-bash 计时用）。
  banner: { js: 'globalThis.performance ??= { now: () => Date.now() };' },
  minify: true,
  charset: 'utf8',
  legalComments: 'none',
  outfile,
});
console.log(`shell → assets/miniapp/shell.js（${Math.round(statSync(outfile).size / 1024)} KB）`);

// SDK 源码（含给测试用的 node:test / node:assert）：制作环境里挂在 /sdk 下，只读。
const sdk = {};
const walk = (dir, prefix) => {
  for (const name of readdirSync(dir).sort()) {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) walk(p, `${prefix}${name}/`);
    else sdk[`${prefix}${name}`] = readFileSync(p, 'utf8');
  }
};
walk(join(here, '..', 'sdk'), '');
writeFileSync(join(here, '..', '..', 'assets', 'miniapp', 'sdk.json'), JSON.stringify(sdk));
console.log(`sdk → assets/miniapp/sdk.json（${Object.keys(sdk).length} 个文件）`);

// 类型检查（tsc）：typescript.js + 驱动、ES2022 用到的 lib。先只给调试页测速用，看手机上要多久。
const tsLib = join(here, '..', 'node_modules', 'typescript', 'lib');
const tscOut = join(here, '..', '..', 'assets', 'miniapp', 'tsc');
mkdirSync(tscOut, { recursive: true });
// 压缩后安装包小 0.6 MB。按普通脚本处理，全局的 ts 与 __tscCheck 不会改名。
const tsc = await transform(
  readFileSync(join(tsLib, 'typescript.js'), 'utf8') + '\n' + readFileSync(join(here, 'tsc-driver.js'), 'utf8'),
  { minify: true, target: 'es2022', charset: 'utf8', legalComments: 'none' },
);
writeFileSync(join(tscOut, 'tsc.js'), tsc.code);
const libs = {};
const addLib = (name) => {
  const file = `/lib/lib.${name}.d.ts`;
  if (file in libs) return;
  libs[file] = readFileSync(join(tsLib, `lib.${name}.d.ts`), 'utf8');
  for (const m of libs[file].matchAll(/<reference lib="([^"]+)"/g)) addLib(m[1]);
};
addLib('es2022');
writeFileSync(join(tscOut, 'libs.json'), JSON.stringify(libs));
console.log(`tsc → assets/miniapp/tsc/（lib ${Object.keys(libs).length} 个）`);

// 调试页「写应用环境」用的示例项目：提示词里那个电费提醒。
const demo = {};
for (const name of readdirSync(join(here, 'example'))) demo[name] = readFileSync(join(here, 'example', name), 'utf8');
writeFileSync(join(here, '..', '..', 'assets', 'miniapp', 'studio-demo.json'), JSON.stringify(demo));

// 写应用的提示词：prompt.md 填上例子与 SDK 索引。索引另存一份，在制作环境里是 /docs/sdk.md。
const index = sdkIndex(join(here, '..', 'sdk'));
const prompt = readFileSync(join(here, 'prompt.md'), 'utf8')
  .replace('{{EXAMPLE_APP}}', readFileSync(join(here, 'example', 'App.tsx'), 'utf8').trimEnd())
  .replace('{{EXAMPLE_JSON}}', readFileSync(join(here, 'example', 'app.json'), 'utf8').trimEnd())
  .replace('{{SDK_INDEX}}', index.trimEnd());
writeFileSync(join(here, '..', '..', 'assets', 'miniapp', 'builder-prompt.md'), prompt);
writeFileSync(join(here, '..', '..', 'assets', 'miniapp', 'sdk-index.md'), `# SDK 索引\n\n${index}`);
// /docs/design.md：设计指南 + RUCGo 设计规范第七章（文案）全文。
const chapter7 = readFileSync(join(here, '..', '..', 'docs', 'design.md'), 'utf8').split(/^## 七、文案\s*$/m)[1];
if (!chapter7) throw new Error('docs/design.md 里找不到「## 七、文案」');
const guide = readFileSync(join(here, 'design.md'), 'utf8').trimEnd() +
  '\n\n## RUCGo 文案规范（全文）\n' + chapter7.split(/^## /m)[0].replace(/^### /gm, '#### ').trimEnd() + '\n';
writeFileSync(join(here, '..', '..', 'assets', 'miniapp', 'design-guide.md'), guide);
console.log(`提示词 → assets/miniapp/builder-prompt.md（${prompt.length} 字）`);

// 组件参数表：rucgo check 试画时查参数用（runtime.js 的 checkProps）。
const props = uiProps(join(here, '..', 'sdk', 'ui.ts'));
writeFileSync(join(here, '..', '..', 'assets', 'miniapp', 'ui-props.json'), JSON.stringify(props));
console.log(`组件参数 → assets/miniapp/ui-props.json（${Object.keys(props.props).length} 个组件）`);
