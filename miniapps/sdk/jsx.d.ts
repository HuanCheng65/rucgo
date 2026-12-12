// JSX 的类型：编译成运行时的 h()。组件都是函数，参数由各组件的类型检查。
export {};

// 别的应用的对外接口：import { waiting } from 'app:parcels'。打包时按那个应用的清单换成真的。
declare module 'app:*' {
  const exports: any;
  export = exports;
}

declare global {
  /** 应用开着时才走；到点调 fn。返回编号，给 clearTimeout。 */
  function setTimeout<A extends unknown[]>(fn: (...args: A) => void, ms?: number, ...args: A): number;
  /** 每隔 ms 毫秒调一次 fn（最短 50）。应用开着时才走。 */
  function setInterval<A extends unknown[]>(fn: (...args: A) => void, ms?: number, ...args: A): number;
  function clearTimeout(id: number | undefined): void;
  function clearInterval(id: number | undefined): void;

  interface RucElement {
    type: unknown;
    props: Record<string, unknown>;
    children: RucElement[];
  }

  namespace JSX {
    type Element = RucElement;
    // eslint-disable-next-line @typescript-eslint/no-empty-interface
    interface IntrinsicElements {}
    interface ElementChildrenAttribute {
      children: unknown;
    }
    interface IntrinsicAttributes {
      key?: string | number;
    }
  }

  /** 组件可以放进去的孩子。 */
  type Child = RucElement | string | number | null | undefined | false | true | Child[];

  /** 运行时的日志，开发时在 App 的调试输出里看。 */
  const console: { log(...a: unknown[]): void; warn(...a: unknown[]): void; error(...a: unknown[]): void };

  function h(type: unknown, props: Record<string, unknown> | null, ...children: Child[]): RucElement;
  function Fragment(props: { children?: Child }): Child;
  /** JSX 编译成它（与 h 同一个），应用里叫 h 的变量挡不住它。 */
  function __h(type: unknown, props: Record<string, unknown> | null, ...children: Child[]): RucElement;
  function __Fragment(props: { children?: Child }): Child;
}
