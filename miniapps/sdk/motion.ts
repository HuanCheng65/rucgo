// 动效与跟手。动画的每一帧都由 App 在界面线程里走，不回到应用这边，所以应用再忙也不掉帧。
//
// 三种写法，从简单到自由：
//   1. <Motion x={open ? 0 : 200}>：把数写成随数据变的，数一变就动过去。
//   2. const x = motion(0)：一个会动的数。x.to(100) 让它动，Gesture 的 drag 让它跟着手指，
//      x.map([0, 200], [1, 0]) 从它换算出别的数（透明度、角度、颜色）。
//   3. frame({ x, t: clock }, ({ x, t }) => …)：自己写每一帧怎么算。
//
// 会动的数能用在：Motion 的各个参数、Canvas 里图形的坐标与颜色、Text 的 text。

import type { Tone } from './ui';

const g = globalThis as any;
const rt = g.rucgo;

/** 怎么动过去。不写就是 App 统一的弹簧。 */
export interface Move {
  /** 弹簧：snappy 利落（默认）、gentle 慢而软、bouncy 会弹过头一点。写了 duration 就不用弹簧。 */
  spring?: 'snappy' | 'gentle' | 'bouncy';
  /** 毫秒。 */
  duration?: number;
  /** 配合 duration。enter 先快后慢（默认）、exit 先慢后快、inOut 两头慢、linear 匀速。 */
  curve?: 'enter' | 'exit' | 'inOut' | 'linear';
  /** 等多少毫秒再动。一列依次出现写 delay: i * 40。 */
  delay?: number;
  /** 再重复几遍；true 是一直重复。 */
  repeat?: number | true;
}

/** 算出来的会动的数（或颜色、文字）：跟着它的来源变，自己不能设。 */
export class Derived<T = number> {
  /** @internal */ declare readonly __type: T;

  /**
   * 按区间换算，超出两头就停在两头：x.map([0, 200], [1, 0])。
   * 可以写多段，也可以换算成颜色：x.map([-100, 0, 100], ['warning', 'surface', 'positive'])。
   */
  map(from: number[], to: number[], options?: { extend?: boolean }): Derived<number>;
  map(from: number[], to: Tone[]): Derived<Tone>;
  map(from: number[], to: (number | Tone)[], options?: { extend?: boolean }): Derived<any> {
    if (from.length < 2 || from.length !== to.length) throw new Error('map 的两个区间要一样长，至少两个数');
    for (let i = 1; i < from.length; i++) if (from[i] <= from[i - 1]) throw new Error('map 的第一个区间要从小到大');
    return wire({ $x: this, in: from, out: to, ...(options?.extend ? { extend: true } : {}) });
  }
}

/** 会动的数，由 motion() 建。 */
export class MotionValue extends Derived<number> {
  /** @internal */ readonly $m: string;
  /** @internal */ readonly v: number;

  constructor(id: string, initial: number) {
    super();
    this.$m = id;
    this.v = initial;
  }

  /**
   * 动到 target，接着现在的位置和速度走。给一串数就依次经过：x.to([0, -8, 8, 0], { duration: 300 })。
   * 到了交回 true；中途被别的 to、set 或手指接管交回 false。
   */
  to(target: number | number[], move?: Move): Promise<boolean> {
    return rt.call('ui.motion', { id: this.$m, v: this.v, to: target, ...move });
  }

  /** 直接换成这个数，不带动画。 */
  set(value: number): void {
    rt.call('ui.motion', { id: this.$m, v: this.v, set: value });
  }

  /** 此刻的数。 */
  get(): Promise<number> {
    return rt.call('ui.motion', { id: this.$m, v: this.v });
  }
}

/** 普通的数，或会动的数。 */
export type Num = number | Derived<number>;

function wire(fields: object): Derived<any> {
  return Object.assign(new (Derived as any)(), fields);
}

let nextId = 1;

/** 建一个会动的数，initial 是一开始的值。写在组件里就是这个组件自己的，写在模块顶层是整个应用共用的。 */
export function motion(initial: number): MotionValue;
export function motion(initial: number, site?: string): MotionValue {
  return rt.keep(() => new MotionValue('m' + nextId++, initial), site);
}

/**
 * 跟着一个普通的数：value 变了就动过去，不直接跳。画布、换算里要用随数据变的数时这么写：
 *
 *   const level = follow(done / total, { spring: 'gentle' })
 *
 * 只在组件里用。第一次就是 value 本身。
 */
export function follow(value: number, move?: Move): MotionValue;
export function follow(value: number, ...rest: any[]): MotionValue {
  const move = rest[0] !== null && typeof rest[0] === 'object' ? (rest[0] as Move) : undefined;
  const kept = rt.keep(() => ({ m: new MotionValue('m' + nextId++, value), at: value }), rt.site(rest, 0));
  if (kept.at !== value) {
    kept.at = value;
    kept.m.to(value, move);
  }
  return kept.m;
}

/** 一直在走的秒数，从界面打开时算起。用它的地方不在屏幕上时停。 */
export const clock: Derived<number> = wire({ $clock: 0 });

/** 每 seconds 秒从 0 走到 1，反复：loop(2).map([0, 0.5, 1], [1, 1.1, 1]) 是一呼一吸。 */
export function loop(seconds: number): Derived<number> {
  if (!(seconds > 0)) throw new Error('loop 的秒数要大于 0');
  return wire({ $clock: seconds });
}

/**
 * 自己写每一帧怎么算。inputs 里写要用到的数（会动的或普通的），fn 每一帧拿到它们此刻的值，交回一个数，
 * 或一段文字（Text 的 text、Path 的 d）：
 *
 *   <Circle cx={frame({ t: clock, i }, ({ t, i }) => 160 + Math.sin(t * 2 + i) * 60)} cy={80} r={4} />
 *
 * fn 单独在界面线程里跑：只能用 inputs 给的值和 Math，用不了外面的变量、函数和能力。要快，所有的加起来
 * 每帧不超过 4 毫秒，超了就停在最后一次的值。
 */
export function frame<A extends Record<string, Num>, R extends number | string>(
  inputs: A,
  fn: (values: { [K in keyof A]: number }) => R,
): Derived<R extends number ? number : string> {
  const src = String(fn);
  let run = compiled.get(src);
  if (!run) {
    // 脱离原来的位置重新编译：用了外面的变量，这里就会报出来，不用等到画的时候。
    run = new Function('__memo', '__lazy', '"use strict"; return (' + src + ')')((_: unknown, __: unknown, f: unknown) => f) as (v: object) => unknown;
    compiled.set(src, run);
  }
  const now: Record<string, unknown> = {};
  for (const k in inputs) now[k] = peek(inputs[k]);
  let v: unknown;
  try {
    v = run(now);
  } catch (e: any) {
    const name = e?.name === 'ReferenceError' ? /^'?([\w$]+)'? is not defined/.exec(e.message)?.[1] : undefined;
    throw name ? new Error(`frame 的函数用不了外面的 ${name}：把它写进第一个参数，如 frame({ …, ${name} }, …)`) : e;
  }
  if (typeof v !== 'number' && typeof v !== 'string') throw new Error('frame 的函数要交回数字或文字');
  return wire({ $f: src, a: inputs, v });
}
const compiled = new Map<string, (v: object) => unknown>();

/** 还没动时的值。 */
function peek(x: any): unknown {
  if (x === null || typeof x !== 'object') return x;
  if ('v' in x) return x.v;
  if (!x.$x) return 0;
  const at = peek(x.$x) as number;
  const { in: from, out: to } = x;
  let i = 1;
  while (i < from.length - 1 && at > from[i]) i++;
  let t = (at - from[i - 1]) / (from[i] - from[i - 1]);
  if (!x.extend) t = Math.min(1, Math.max(0, t));
  return typeof to[i] === 'number' ? to[i - 1] + (to[i] - to[i - 1]) * t : to[t < 0.5 ? i - 1 : i];
}
