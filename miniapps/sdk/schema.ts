// 数据的形状：给对外接口（view / action）用。一份写法同时是三样东西：给人和 Remi 看的
// 描述、运行时的校验、TypeScript 的类型。
//
//   s.list({ code: s.string(), place: s.string(), deadline: s.date().optional() })
//   s.string('取件码')            参数说明写在括号里
//   s.oneOf('快递', '外卖')        几个文字选一个

export interface Schema<T> {
  /** 生成清单时写进 manifest 的样子。 */
  readonly json: unknown;
  /** 不对就抛错，返回整理过的值（日期从字符串转回 Date）。 */
  parse(v: unknown, path?: string): T;
  /** 可以没有（null 或 undefined）。 */
  optional(): Schema<T | null | undefined>;
}

export type Infer<S> = S extends Schema<infer T> ? T : never;

function make<T>(json: unknown, parse: (v: unknown, path: string) => T): Schema<T> {
  return {
    json,
    parse: (v, path = '值') => parse(v, path),
    optional: () =>
      make<T | null | undefined>(
        typeof json === 'string' ? `${json}?` : { optional: json },
        (v, path) => (v == null ? undefined : parse(v, path)),
      ),
  };
}

const fail = (path: string, want: string): never => {
  const e = new Error(`${path}应该是${want}`) as Error & { code: string };
  e.code = 'invalid';
  throw e;
};

const label = (kind: string, describe?: string) => (describe ? { [kind]: describe } : kind);

export const s = {
  string: (describe?: string) =>
    make<string>(label('string', describe), (v, p) => (typeof v === 'string' ? v : fail(p, '文字'))),
  number: (describe?: string) =>
    make<number>(label('number', describe), (v, p) => (typeof v === 'number' && isFinite(v) ? v : fail(p, '数字'))),
  boolean: (describe?: string) =>
    make<boolean>(label('boolean', describe), (v, p) => (typeof v === 'boolean' ? v : fail(p, '是或否'))),
  date: (describe?: string) =>
    make<Date>(label('date', describe), (v, p) => {
      const d = v instanceof Date ? v : typeof v === 'string' || typeof v === 'number' ? new Date(v) : null;
      return d && !isNaN(+d) ? d : fail(p, '时间');
    }),
  /** 几个文字选一个：s.oneOf('快递', '外卖', '其他')。 */
  oneOf: <const C extends readonly string[]>(...choices: C) =>
    make<C[number]>({ oneOf: [...choices] }, (v, p) =>
      typeof v === 'string' && choices.includes(v) ? (v as C[number]) : fail(p, choices.join('、') + '之一'),
    ),
  object: <F extends Record<string, Schema<any>>>(fields: F) =>
    make<{ [K in keyof F]: Infer<F[K]> }>(
      Object.fromEntries(Object.entries(fields).map(([k, f]) => [k, f.json])),
      (v, p) => {
        if (v == null || typeof v !== 'object') return fail(p, '对象');
        const out: Record<string, unknown> = {};
        for (const [k, f] of Object.entries(fields)) out[k] = f.parse((v as any)[k], `${p}.${k}`);
        return out as any;
      },
    ),
  list: <F extends Record<string, Schema<any>> | Schema<any>>(item: F) => {
    const one: Schema<any> = 'parse' in item ? (item as Schema<any>) : s.object(item as Record<string, Schema<any>>);
    return make<(F extends Schema<infer T> ? T : { [K in keyof F]: Infer<F[K]> })[]>({ list: one.json }, (v, p) =>
      Array.isArray(v) ? v.map((x, i) => one.parse(x, `${p}[${i}]`)) : fail(p, '列表'),
    );
  },
};
