// 别的应用的对外接口写成 TypeScript 声明，电脑上 npm run check 才认得 import … from 'app:<id>'。
// 手机上的制作环境用 lib/miniapp/studio/app_types.dart 生成同样的 /sdk/apps.d.ts，两边写法要一致。
//
// 直接跑（npm run check 之前）：按 test/fixtures/miniapps/ 里编好的清单写 .types/apps.d.ts。
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const identifier = /^[A-Za-z_$][A-Za-z0-9_$]*$/;
const doc = (s) => s.replaceAll('*/', '* /').replaceAll('\n', ' ');
const optional = (json) => (typeof json === 'string' && json.endsWith('?')) || (json && typeof json === 'object' && 'optional' in json);

function type(json, indent) {
  if (typeof json === 'string') {
    if (json.endsWith('?')) return `${type(json.slice(0, -1), indent)} | null`;
    return { string: 'string', number: 'number', boolean: 'boolean', date: 'string' }[json] ?? 'unknown';
  }
  if (!json || typeof json !== 'object' || Array.isArray(json)) return 'unknown';
  if ('optional' in json && Object.keys(json).length === 1) return `${type(json.optional, indent)} | null`;
  if ('oneOf' in json && Object.keys(json).length === 1 && Array.isArray(json.oneOf)) {
    return json.oneOf.map((c) => JSON.stringify(String(c))).join(' | ');
  }
  if ('list' in json && Object.keys(json).length === 1) {
    const t = type(json.list, indent);
    return !t.startsWith('{') && t.includes('|') ? `(${t})[]` : `${t}[]`;
  }
  const keys = Object.keys(json);
  if (keys.length === 1 && ['string', 'number', 'boolean', 'date'].includes(keys[0])) return type(keys[0], indent);
  if (!keys.length) return '{}';
  const inner = `${indent}  `;
  const lines = keys.map(
    (k) => `${inner}${identifier.test(k) ? k : JSON.stringify(k)}${optional(json[k]) ? '?' : ''}: ${type(json[k], inner)};`,
  );
  return `{\n${lines.join('\n')}\n${indent}}`;
}

/** apps：应用编号 → 清单里的 exports。 */
export function appTypings(apps) {
  const out = [
    '// 已安装应用的对外接口，由 App 按各应用的清单生成。',
    "// 用法：import { 名字 } from 'app:<应用编号>'，并在 app.json 的 scopes 里加上 \"app:<应用编号>\"。",
    '// view 是那个应用存下的数据（时间是 ISO 字符串），action 调用后由那个应用去做。',
  ];
  for (const id of Object.keys(apps).sort()) {
    const exports = apps[id];
    if (!exports || !Object.keys(exports).length) continue;
    out.push('', `declare module 'app:${id}' {`);
    for (const name of Object.keys(exports).sort()) {
      const e = exports[name];
      if (!e || typeof e !== 'object' || !identifier.test(name)) continue;
      const note = e.kind === 'action' && e.consequence === 'write' ? '（会改学校系统等别处的数据，调用前 App 会请用户确认）' : '';
      if (typeof e.describe === 'string' && e.describe.trim()) out.push(`  /** ${doc(e.describe.trim())}${note} */`);
      if (e.kind === 'view') out.push(`  export const ${name}: ${type(e.type, '  ')};`);
      else if (e.kind === 'action') {
        out.push(`  export const ${name}: (input: ${e.input == null ? 'void' : type(e.input, '  ')}) => Promise<${e.output == null ? 'void' : type(e.output, '  ')}>;`);
      }
    }
    out.push('}');
  }
  return out.join('\n') + '\n';
}

/** 按 [dir] 里的 *.manifest.json 写 miniapps/.types/apps.d.ts。 */
export function writeAppTypings(dir) {
  const apps = {};
  if (existsSync(dir)) {
    for (const f of readdirSync(dir).filter((f) => f.endsWith('.manifest.json'))) {
      const m = JSON.parse(readFileSync(join(dir, f), 'utf8'));
      apps[m.id] = m.exports ?? {};
    }
  }
  const types = join(dirname(fileURLToPath(import.meta.url)), '..', '.types');
  mkdirSync(types, { recursive: true });
  writeFileSync(join(types, 'apps.d.ts'), appTypings(apps));
  return Object.keys(apps).length;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const n = writeAppTypings(join(dirname(fileURLToPath(import.meta.url)), '..', '..', 'test', 'fixtures', 'miniapps'));
  console.log(`apps.d.ts ← ${n} 个应用的清单`);
}
