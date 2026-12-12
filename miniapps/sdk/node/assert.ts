// 手机上跑测试用的 node:assert/strict（常用部分）。
export class AssertionError extends Error {
  name = 'AssertionError';
  constructor(message: string, public actual?: unknown, public expected?: unknown) {
    super(message);
  }
}

function same(a: any, b: any): boolean {
  if (Object.is(a, b)) return true;
  if (typeof a !== 'object' || typeof b !== 'object' || !a || !b) return false;
  if (Object.getPrototypeOf(a) !== Object.getPrototypeOf(b)) return false;
  if (a instanceof Date) return a.getTime() === b.getTime();
  if (a instanceof RegExp) return String(a) === String(b);
  if (a instanceof Map || a instanceof Set) {
    if (a.size !== b.size) return false;
    const ea = [...a.entries()];
    const eb = [...b.entries()];
    return ea.every((x, i) => same(x, eb[i]));
  }
  const ka = Object.keys(a);
  const kb = Object.keys(b);
  if (ka.length !== kb.length) return false;
  return ka.every((k) => Object.prototype.hasOwnProperty.call(b, k) && same(a[k], b[k]));
}

function fail(message: string | undefined, fallback: string, actual?: unknown, expected?: unknown): never {
  throw new AssertionError(message ?? fallback, actual, expected);
}

function assert(value: unknown, message?: string): asserts value {
  if (!value) fail(message, '值为假', value, true);
}

assert.ok = assert;
assert.equal = (actual: unknown, expected: unknown, message?: string) => {
  if (!Object.is(actual, expected)) fail(message, '不相等', actual, expected);
};
assert.strictEqual = assert.equal;
assert.notEqual = (actual: unknown, expected: unknown, message?: string) => {
  if (Object.is(actual, expected)) fail(message, '不应相等', actual, expected);
};
assert.notStrictEqual = assert.notEqual;
assert.deepEqual = (actual: unknown, expected: unknown, message?: string) => {
  if (!same(actual, expected)) fail(message, '内容不相等', actual, expected);
};
assert.deepStrictEqual = assert.deepEqual;
assert.notDeepEqual = (actual: unknown, expected: unknown, message?: string) => {
  if (same(actual, expected)) fail(message, '内容不应相等', actual, expected);
};
assert.notDeepStrictEqual = assert.notDeepEqual;
assert.match = (s: string, re: RegExp, message?: string) => {
  if (!re.test(s)) fail(message, `不匹配 ${re}`, s, String(re));
};
assert.doesNotMatch = (s: string, re: RegExp, message?: string) => {
  if (re.test(s)) fail(message, `不应匹配 ${re}`, s, String(re));
};
assert.fail = (message?: string): never => fail(message, '失败');
assert.throws = (fn: () => unknown, expected?: RegExp | Function, message?: string) => {
  try {
    fn();
  } catch (e: any) {
    if (expected instanceof RegExp && !expected.test(String(e?.message ?? e))) fail(message, `错误信息不匹配 ${expected}`, e?.message, String(expected));
    return;
  }
  fail(message, '没有抛出错误');
};
assert.rejects = async (p: Promise<unknown> | (() => Promise<unknown>), expected?: RegExp, message?: string) => {
  try {
    await (typeof p === 'function' ? p() : p);
  } catch (e: any) {
    if (expected instanceof RegExp && !expected.test(String(e?.message ?? e))) fail(message, `错误信息不匹配 ${expected}`, e?.message, String(expected));
    return;
  }
  fail(message, '没有拒绝');
};
assert.AssertionError = AssertionError;
assert.strict = assert;

export default assert;
export const { ok, equal, notEqual, deepEqual, notDeepEqual, match, throws, rejects, strictEqual, deepStrictEqual } = assert;
