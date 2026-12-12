// 手机上跑测试用的 node:test（常用部分）：test(名字, fn)，fn 可以是 async。
// 所有 test 登记完后依次跑，结果打到 console；有失败时 globalThis.__testFailed 为真。
type Fn = () => unknown | Promise<unknown>;

const g = globalThis as any;
const queue: { name: string; fn: Fn; skip?: boolean; only?: boolean }[] = [];
let scheduled = false;

function describeError(e: any) {
  if (e && e.name === 'AssertionError' && 'expected' in e) {
    return `${e.message}\n    期望：${show(e.expected)}\n    实际：${show(e.actual)}`;
  }
  return String(e?.stack ?? e?.message ?? e);
}

function show(v: unknown) {
  try {
    return typeof v === 'string' ? JSON.stringify(v) : JSON.stringify(v) ?? String(v);
  } catch {
    return String(v);
  }
}

async function runAll() {
  const only = queue.some((t) => t.only);
  let passed = 0;
  let failed = 0;
  let skipped = 0;
  for (const t of queue) {
    if (t.skip || (only && !t.only)) {
      skipped++;
      continue;
    }
    try {
      await t.fn();
      passed++;
      console.log(`  ✓ ${t.name}`);
    } catch (e) {
      failed++;
      console.error(`  ✗ ${t.name}\n    ${describeError(e).split('\n').join('\n    ')}`);
    }
  }
  console.log(`${passed} 通过${failed ? `，${failed} 失败` : ''}${skipped ? `，${skipped} 跳过` : ''}`);
  g.__testFailed = failed > 0;
  g.__testDone = true;
}

function add(name: string, opts: any, fn?: Fn) {
  if (typeof opts === 'function') {
    fn = opts;
    opts = {};
  }
  queue.push({ name, fn: fn!, skip: !!opts?.skip, only: !!opts?.only });
  if (!scheduled) {
    scheduled = true;
    g.__testDone = false;
    Promise.resolve().then(runAll);
  }
}

export function test(name: string, fn: Fn): void;
export function test(name: string, opts: { skip?: boolean; only?: boolean }, fn: Fn): void;
export function test(name: string, opts: any, fn?: Fn) {
  add(name, opts, fn);
}
export const it = test;
/** 分组只当名字前缀用。 */
export function describe(name: string, fn: () => void) {
  const before = queue.length;
  fn();
  for (const t of queue.slice(before)) t.name = `${name} › ${t.name}`;
}
export default test;
