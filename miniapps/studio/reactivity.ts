// 编译前的一道变换：只改写法不改语义，帮运行时（assets/miniapp/runtime.js）少重跑组件。手机上
// （compile.ts）和电脑上（build.mjs 的 esbuild 插件）用同一份，在去类型、转 JSX 之前做。
//
// 做三件事：
//   1. 组件里的函数按捕获的变量缓存：`() => toggle(it.id)` → `__memo("App.tsx:3", [it], () => toggle(it.id))`。
//      代码相同、捕获的值相同，两个函数行为就相同，运行时交回上次那个，子组件的参数比较才能相等。
//      捕获的变量在声明以外被重新赋值过、函数里用了 this/arguments 的不包。
//   2. 传给组件的纯路径读取推迟到子组件里读：`<Row done={it.done}>` → `<Row $lazy={__LZ0} done={__lazy(it, "done")}>`。
//      只认没有副作用的路径（a.b、a?.b、a[i]、a['x']），起点是声明过、没被重新赋值的变量。起点不是响应式
//      数据时运行时比较前会读出值来比，所以结果总是对的，只是省不了事。带展开属性（{...x}）的元素不处理。
//   3. state / computed / resource / effect 调用处加上位置（最后一个参数，以 \u0001 开头），组件重跑时
//      按位置认回同一个状态，写在 if、循环里也认得准。
//
// 插入的文字都在原来那一行里，行号不变（报错位置照样对得上）。
import { parse } from 'sucrase/dist/parser/index.js';
import { TokenType as tt } from 'sucrase/dist/parser/tokenizer/types.js';

/** 加位置的函数名（从 rucgo 引入的）。 */
const SITED = new Set(['state', 'computed', 'resource', 'effect']);

// sucrase 的 IdentifierRole：0 读取，2–7 各种声明，8 对象简写 {a}，9 import，10 对象键。
const ACCESS = 0;
const SHORTHAND = 8;
const IMPORT = 9;
const DECL = new Set([2, 3, 4, 5, 6, 7, 9]);
const ASSIGN = new Set(['=', '+=', '-=', '*=', '/=', '%=', '**=', '<<=', '>>=', '>>>=', '&=', '|=', '^=', '&&=', '||=', '??=']);

interface Edit {
  at: number;
  /** 替换掉多少个字符（0 表示只插入）。 */
  del: number;
  text: string;
  /** 同一位置先后：数小的排在前面。 */
  order: number;
}

export interface ReactivityResult {
  code: string;
  memo: number;
  lazy: number;
  sited: number;
}

export function reactivity(src: string, file: string): ReactivityResult {
  const jsx = /\.[jt]sx$/.test(file);
  let parsed;
  try {
    parsed = parse(src, jsx, /\.tsx?$/.test(file), false);
  } catch {
    // 语法错误交给后面的编译报（带行号）。
    return { code: src, memo: 0, lazy: 0, sited: 0 };
  }
  const { tokens, scopes } = parsed;
  const name = file.split('/').pop()!;
  const text = (i: number) => src.slice(tokens[i].start, tokens[i].end);

  // ---- 作用域树：每个作用域的父亲和深度；每个记号所在的最内层作用域。
  const order = scopes.map((_, i) => i).sort(
    (a, b) => scopes[a].startTokenIndex - scopes[b].startTokenIndex || scopes[b].endTokenIndex - scopes[a].endTokenIndex,
  );
  const parent = new Array<number>(scopes.length).fill(-1);
  const depth = new Array<number>(scopes.length).fill(0);
  const stack: number[] = [];
  for (const k of order) {
    while (stack.length && scopes[stack[stack.length - 1]].endTokenIndex <= scopes[k].startTokenIndex) stack.pop();
    parent[k] = stack.length ? stack[stack.length - 1] : -1;
    depth[k] = stack.length;
    stack.push(k);
  }
  const inner = new Int32Array(tokens.length).fill(-1);
  for (const k of order) for (let i = scopes[k].startTokenIndex; i < scopes[k].endTokenIndex && i < tokens.length; i++) inner[i] = k;
  const contains = (k: number, i: number) => scopes[k].startTokenIndex <= i && i < scopes[k].endTokenIndex;

  // ---- 声明：名字 → 所在作用域。
  interface Decl {
    owner: number;
    index: number;
    import: boolean;
  }
  const decls = new Map<string, Decl[]>();
  tokens.forEach((t, i) => {
    if (t.type !== tt.name || t.isType || t.identifierRole == null || !DECL.has(t.identifierRole)) return;
    let k = inner[i];
    while (k >= 0 && depth[k] > t.scopeDepth) k = parent[k];
    const list = decls.get(text(i)) ?? [];
    list.push({ owner: k, index: i, import: t.identifierRole === IMPORT });
    decls.set(text(i), list);
  });
  const resolve = (n: string, i: number): Decl | null => {
    let best: Decl | null = null;
    for (const d of decls.get(n) ?? []) {
      if (d.owner < 0 || !contains(d.owner, i)) continue;
      if (!best || depth[d.owner] > depth[best.owner]) best = d;
    }
    return best;
  };
  const moduleLevel = (d: Decl) => depth[d.owner] === 0;

  // 声明以外被赋值过的绑定。
  const reassigned = new Set<Decl>();
  tokens.forEach((t, i) => {
    if (t.type !== tt.name || t.identifierRole !== ACCESS) return;
    const next = tokens[i + 1] ? text(i + 1) : '';
    const prev = tokens[i - 1] ? text(i - 1) : '';
    if (ASSIGN.has(next) || next === '++' || next === '--' || prev === '++' || prev === '--') {
      const d = resolve(text(i), i);
      if (d) reassigned.add(d);
    }
  });

  // ---- 组件：模块顶层、名字大写开头的函数（function X、const X = () => / function），以及 export default function。
  const components: number[] = [];
  scopes.forEach((s, k) => {
    if (!s.isFunctionScope || depth[k] !== 1) return;
    const first = s.startTokenIndex;
    let p = first - 1;
    let fnName: string | null = null;
    let anonymousDefault = false;
    if (tokens[p]?.type === tt.name && tokens[p - 1]?.type === tt._function) {
      fnName = text(p);
    } else if (tokens[p]?.type === tt._function) {
      anonymousDefault = tokens[p - 1]?.type === tt._default;
    } else {
      // const X = (…) => / const X = function (…) / const X = async (…) =>
      if (tokens[p]?.type === tt._function) p--;
      if (tokens[p] && text(p) === 'async') p--;
      if (tokens[p]?.type === tt.eq && tokens[p - 1]?.type === tt.name) fnName = text(p - 1);
      else {
        // 带类型注解：const X: Component<P> = (…) =>
        for (let q = p; q > 0 && q > p - 40; q--) {
          if (tokens[q].type === tt.eq && !tokens[q].isType) {
            let r = q - 1;
            while (r > 0 && tokens[r].isType) r--;
            if (tokens[r]?.type === tt.colon) r--;
            if (tokens[r]?.type === tt.name) fnName = text(r);
            break;
          }
          if (!tokens[q].isType && tokens[q].type !== tt.parenL && tokens[q].type !== tt._function && text(q) !== 'async') break;
        }
      }
    }
    if (anonymousDefault || (fnName && /^[A-Z]/.test(fnName))) components.push(k);
  });
  const inComponent = (i: number) => components.some((k) => contains(k, i));
  // 组件的参数：声明在组件这一层、位置在函数体的 { 之前。
  const bodyStart = new Map<number, number>();
  for (const k of components) {
    let i = scopes[k].startTokenIndex;
    let d = 0;
    for (; i < scopes[k].endTokenIndex; i++) {
      const t = tokens[i].type;
      if (t === tt.parenL) d++;
      else if (t === tt.parenR) d--;
      else if (d === 0 && (t === tt.braceL || t === tt.arrow)) break;
    }
    bodyStart.set(k, i);
  }
  const componentParam = (d: Decl) => bodyStart.has(d.owner) && d.index < bodyStart.get(d.owner)!;

  const edits: Edit[] = [];
  const hoisted: string[] = [];
  const hoist = (code: string) => {
    hoisted.push(code);
    return `__LZ${hoisted.length - 1}`;
  };
  let site = 0;
  let memo = 0;
  let lazy = 0;
  let sited = 0;

  // 引入时的原名（import { resource as load } 里 load 的原名是 resource）。
  const imported = (d: Decl) => (tokens[d.index - 1] && text(d.index - 1) === 'as' ? text(d.index - 2) : text(d.index));
  const sitedCall = (i: number) => {
    const d = resolve(text(i), i);
    return !!d && d.import && SITED.has(imported(d));
  };

  // ---- 1. 组件里的函数表达式按捕获缓存。
  scopes.forEach((s, k) => {
    if (!s.isFunctionScope || depth[k] < 2 || !inComponent(s.startTokenIndex) || components.includes(k)) return;
    const first = s.startTokenIndex;
    const last = s.endTokenIndex - 1;
    if (last < first || !tokens[last]) return;
    let start = first;
    let arrow = false;
    for (let i = first; i <= last; i++) {
      if (tokens[i].type === tt.arrow && tokens[i].scopeDepth === tokens[first].scopeDepth) {
        arrow = true;
        break;
      }
    }
    if (arrow) {
      if (tokens[start - 1] && text(start - 1) === 'async' && !tokens[start - 1].isType) start--;
      // 泛型箭头函数 <T,>(…) => 不处理
      if (tokens[start - 1]?.type === tt.greaterThan && tokens[start - 1].isType) return;
    } else {
      let p = first - 1;
      if (tokens[p]?.type === tt.name) p--;
      if (tokens[p]?.type !== tt._function) return; // 方法、getter 等
      // 函数声明（语句开头）不包，只包表达式。
      const before = tokens[p - 1];
      if (!before || before.type === tt.semi || before.type === tt.braceL || before.type === tt.braceR) return;
      if (before.type === tt._export || before.type === tt._default) return;
      if (text(p - 1) === 'async') {
        const b2 = tokens[p - 2];
        if (!b2 || b2.type === tt.semi || b2.type === tt.braceL || b2.type === tt.braceR) return;
        start = p - 1;
      } else start = p;
    }
    // state(() => …) / computed(fn) / effect(fn) 的函数只在第一次用，不用缓存。
    if (tokens[start - 1]?.type === tt.parenL && tokens[start - 2]?.type === tt.name && sitedCall(start - 2)) return;
    const caps: string[] = [];
    let unsafe = false;
    for (let i = first; i <= last; i++) {
      const t = tokens[i];
      if (t.type === tt._this) unsafe = true;
      if (t.isType) continue;
      if (t.type !== tt.name && t.type !== tt.jsxName) continue;
      if (t.identifierRole !== ACCESS && t.identifierRole !== SHORTHAND) continue;
      const n = text(i);
      if (n === 'arguments' && !arrow) unsafe = true;
      if (t.type === tt.jsxName && !/^[A-Za-z_$][\w$]*$/.test(n)) continue;
      const d = resolve(n, i);
      if (!d || moduleLevel(d)) continue;
      if (d.index >= first && d.index <= last) continue; // 函数自己里面的
      if (reassigned.has(d)) unsafe = true;
      // 在函数后面才声明的（函数声明会提升，不算）：建函数时还没有值，交回旧函数会读到上次的值。
      if (d.index > first && tokens[d.index - 1]?.type !== tt._function) unsafe = true;
      if (!caps.includes(n)) caps.push(n);
    }
    if (unsafe) return;
    edits.push({ at: tokens[start].start, del: 0, text: `__memo(${JSON.stringify(`${name}:${site++}`)}, [${caps.join(', ')}], `, order: 2 });
    edits.push({ at: tokens[last].end, del: 0, text: ')', order: 1 });
    memo++;
  });

  // ---- 2. 传给组件的纯路径属性推迟读取。
  const pathSegs = (from: number, to: number): string[] | null => {
    // tokens[from] 是起点变量；返回各段的代码（字符串字面量或变量名）
    const segs: string[] = [];
    let q = from + 1;
    while (q < to) {
      const t = tokens[q];
      if (t.type === tt.dot && tokens[q + 1]?.type === tt.name) {
        segs.push(JSON.stringify(text(q + 1)));
        q += 2;
      } else if (t.type === tt.questionDot && tokens[q + 1]?.type === tt.name) {
        segs.push(JSON.stringify('?' + text(q + 1)));
        q += 2;
      } else if (t.type === tt.bracketL && tokens[q + 2]?.type === tt.bracketR && q + 2 < to) {
        const k = tokens[q + 1];
        if (k.type === tt.string) segs.push(JSON.stringify(JSON.parse(src.slice(k.start, k.end).replace(/^'|'$/g, '"'))));
        else if (k.type === tt.num) segs.push(text(q + 1));
        else if (k.type === tt.name && k.identifierRole === ACCESS) segs.push(text(q + 1));
        else return null;
        q += 3;
      } else return null;
    }
    return segs.length ? segs : null;
  };

  if (jsx) {
    for (let i = 0; i < tokens.length; i++) {
      if (tokens[i].type !== tt.jsxTagStart) continue;
      const tag = tokens[i + 1];
      if (!tag || tag.type !== tt.jsxName || !/^[A-Z]/.test(text(i + 1))) continue;
      // 找到这个开始标签的结尾，先看有没有展开属性。
      let end = i + 2;
      let spread = false;
      let d = 0;
      for (; end < tokens.length; end++) {
        const t = tokens[end];
        if (t.type === tt.braceL || t.type === tt.dollarBraceL) {
          d++;
          if (tokens[end + 1]?.type === tt.ellipsis && d === 1) spread = true;
        } else if (t.type === tt.braceR) d--;
        else if (d === 0 && (t.type === tt.jsxTagEnd || (t.type === tt.slash && tokens[end + 1]?.type === tt.jsxTagEnd))) break;
      }
      if (spread) continue;
      const names: string[] = [];
      for (let j = i + 2; j < end; j++) {
        if (!(tokens[j].type === tt.jsxName && tokens[j + 1]?.type === tt.eq && tokens[j + 2]?.type === tt.braceL)) continue;
        const attr = text(j);
        let dd = 0;
        let k = j + 2;
        for (; k < end; k++) {
          if (tokens[k].type === tt.braceL || tokens[k].type === tt.dollarBraceL) dd++;
          else if (tokens[k].type === tt.braceR && --dd === 0) break;
        }
        const from = j + 3;
        const to = k;
        j = k;
        if (attr === 'key' || attr === 'children' || attr === 'ref' || /^on[A-Z]/.test(attr)) continue;
        const root = tokens[from];
        if (!root || root.type !== tt.name || root.identifierRole !== ACCESS || to - from < 3) continue;
        const decl = resolve(text(from), from);
        if (!decl || reassigned.has(decl)) continue;
        // 组件自己的参数是父组件交来的普通对象，推迟了也省不了事。
        if (componentParam(decl)) continue;
        const segs = pathSegs(from, to);
        if (!segs) continue;
        let dynOk = true;
        for (let q = from + 1; q < to; q++) {
          if (tokens[q].type === tt.name && tokens[q].identifierRole === ACCESS) {
            const dq = resolve(text(q), q);
            if (dq && reassigned.has(dq)) dynOk = false;
          }
        }
        if (!dynOk) continue;
        const allConst = segs.every((s) => s.startsWith('"') || /^\d/.test(s));
        const key = segs.length === 1 ? segs[0] : allConst ? hoist(`[${segs.join(', ')}]`) : `[${segs.join(', ')}]`;
        edits.push({
          at: tokens[from].start,
          del: tokens[to - 1].end - tokens[from].start,
          text: `__lazy(${text(from)}, ${key})`,
          order: 0,
        });
        names.push(attr);
        lazy++;
      }
      if (names.length) edits.push({ at: tag.end, del: 0, text: ` $lazy={${hoist(JSON.stringify(names))}}`, order: 0 });
    }
  }

  // ---- 3. state / computed / resource / effect 加位置。
  const lineStarts = [0];
  for (let i = 0; i < src.length; i++) if (src.charCodeAt(i) === 10) lineStarts.push(i + 1);
  const where = (pos: number) => {
    let lo = 0;
    let hi = lineStarts.length - 1;
    while (lo < hi) {
      const mid = (lo + hi + 1) >> 1;
      if (lineStarts[mid] <= pos) lo = mid;
      else hi = mid - 1;
    }
    return `${lo + 1}:${pos - lineStarts[lo] + 1}`;
  };
  tokens.forEach((t, i) => {
    if (t.type !== tt.name || t.identifierRole !== ACCESS) return;
    if (tokens[i + 1]?.type !== tt.parenL || tokens[i - 1]?.type === tt.dot) return;
    if (!sitedCall(i)) return;
    let dd = 0;
    let k = i + 1;
    for (; k < tokens.length; k++) {
      const x = tokens[k].type;
      if (x === tt.parenL) dd++;
      else if (x === tt.parenR && --dd === 0) break;
    }
    if (k >= tokens.length || k === i + 2) return; // 没有参数
    const trailingComma = tokens[k - 1].type === tt.comma;
    edits.push({
      at: tokens[k].start,
      del: 0,
      text: `${trailingComma ? '' : ', '}${JSON.stringify(`\u0001${name}:${where(t.start)}`)}`,
      order: 0,
    });
    sited++;
  });

  if (!edits.length) return { code: src, memo, lazy, sited };
  // 从后往前改；同一位置按 order 排（数小的最后改，落在最前面）。
  edits.sort((a, b) => b.at - a.at || a.order - b.order);
  let out = src;
  for (const e of edits) out = out.slice(0, e.at) + e.text + out.slice(e.at + e.del);
  if (hoisted.length) out = hoisted.map((c, n) => `const __LZ${n} = ${c};`).join(' ') + ' ' + out;
  return { code: out, memo, lazy, sited };
}
