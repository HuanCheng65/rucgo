// 从 sdk/ui.ts 的类型生成各组件参数的简表，rucgo check 试画时按它查参数（见 runtime.js 的 checkProps）。
// 类型检查已经能查出大多数问题；这一层兜住 any、as 之类绕过类型的写法，以及没跑类型检查的时候。
//
// 一项的写法：
//   't'    'string' | 'number' | 'boolean' | 'fn' | 'object'（不是列表的对象）| 'any'
//   'enum' 可选的几个文字
//   'list' 列表，元素按这一项查
//   'obj'  对象：{ 名字: 项 }，'req' 是必填的名字
//   'or'   几种之一
//   'null' 可以是 null
import ts from 'typescript';

const SKIP = new Set(['children', 'key', 'ref']);

export function uiProps(file) {
  const program = ts.createProgram([file], { strict: true, target: ts.ScriptTarget.ES2022, jsx: ts.JsxEmit.Preserve, noEmit: true });
  const checker = program.getTypeChecker();
  const source = program.getSourceFile(file);
  const moduleSymbol = checker.getSymbolAtLocation(source);
  const out = {};
  const wrappers = [];

  function spec(type, depth) {
    if (depth > 4) return { t: 'any' };
    if (type.flags & (ts.TypeFlags.Any | ts.TypeFlags.Unknown | ts.TypeFlags.TypeParameter)) return { t: 'any' };
    if (type.isUnion()) {
      let nullable = false;
      const parts = [];
      for (const p of type.types) {
        if (p.flags & (ts.TypeFlags.Undefined | ts.TypeFlags.Void)) continue;
        if (p.flags & ts.TypeFlags.Null) { nullable = true; continue; }
        if (p.flags & ts.TypeFlags.BooleanLiteral && checker.typeToString(p) === 'false' && type.types.some((q) => checker.typeToString(q) === 'true')) {
          // true | false 合成 boolean；只有 false（Maybe<T> 里的 false）照样当 boolean 放过。
          parts.push({ t: 'boolean' });
          continue;
        }
        if (p.flags & ts.TypeFlags.BooleanLiteral) { parts.push({ t: 'boolean' }); continue; }
        parts.push(spec(p, depth));
      }
      const enums = parts.filter((p) => p.enum);
      const rest = parts.filter((p) => !p.enum);
      const merged = enums.length ? [{ enum: enums.flatMap((e) => e.enum) }, ...rest] : rest;
      const uniq = merged.filter((p, i) => merged.findIndex((q) => JSON.stringify(q) === JSON.stringify(p)) === i);
      if (uniq.some((p) => p.t === 'any')) return { t: 'any' };
      const one = uniq.length === 1 ? uniq[0] : { or: uniq };
      return nullable ? { ...one, null: true } : one;
    }
    if (type.flags & ts.TypeFlags.StringLiteral) return { enum: [type.value] };
    if (type.flags & ts.TypeFlags.String) return { t: 'string' };
    if (type.flags & (ts.TypeFlags.Number | ts.TypeFlags.NumberLiteral)) return { t: 'number' };
    if (type.flags & (ts.TypeFlags.Boolean | ts.TypeFlags.BooleanLiteral)) return { t: 'boolean' };
    if (type.getCallSignatures().length) return { t: 'fn' };
    if (checker.isArrayType(type)) return { list: spec(checker.getTypeArguments(type)[0], depth + 1) };
    if (type.flags & ts.TypeFlags.Object || type.isIntersection()) {
      const name = checker.typeToString(type);
      if (name === 'MotionValue') return { t: 'motion', base: true };
      if (name.startsWith('Derived')) return { t: 'motion' };
      if (name.startsWith('JSX.') || name === 'Element' || name === 'RucElement' || name === 'Date') return { t: 'any' };
      // { 名字: 值 } 这种随便取名的对象：只查是不是对象。
      if (checker.getIndexInfosOfType(type).length) return { t: 'object' };
      return object(type, depth + 1);
    }
    return { t: 'any' };
  }

  function object(type, depth) {
    const obj = {};
    const req = [];
    for (const p of checker.getPropertiesOfType(type)) {
      if (SKIP.has(p.name)) continue;
      const t = checker.getTypeOfSymbol(p);
      obj[p.name] = spec(t, depth);
      if (!(p.flags & ts.SymbolFlags.Optional)) req.push(p.name);
    }
    return { obj, req };
  }

  // 参数类型是几种对象之一（Field）：合成一个，名字取并集、必填取交集。
  function props(type) {
    const parts = type.isUnion() ? type.types : [type];
    const specs = parts.map((p) => object(p, 1));
    if (specs.length === 1) return specs[0];
    const obj = {};
    for (const s of specs) {
      for (const [k, v] of Object.entries(s.obj)) obj[k] = obj[k] ? mergeOr(obj[k], v) : v;
    }
    const req = specs[0].req.filter((k) => specs.every((s) => s.req.includes(k)));
    return { obj, req };
  }
  const mergeOr = (a, b) => {
    if (JSON.stringify(a) === JSON.stringify(b)) return a;
    if (a.enum && b.enum) return { enum: [...new Set([...a.enum, ...b.enum])] };
    const all = [...(a.or ?? [a]), ...(b.or ?? [b])];
    return { or: all.filter((p, i) => all.findIndex((q) => JSON.stringify(q) === JSON.stringify(p)) === i) };
  };

  for (const sym of checker.getExportsOfModule(moduleSymbol)) {
    const decl = sym.valueDeclaration;
    if (!decl || !/^[A-Z]/.test(sym.name)) continue;
    const type = checker.getTypeOfSymbolAtLocation(sym, decl);
    const sig = type.getCallSignatures()[0];
    if (!sig || sig.parameters.length !== 1) continue;
    const param = checker.getTypeOfSymbolAtLocation(sig.parameters[0], decl);
    out[sym.name] = props(param);
    if (ts.isFunctionDeclaration(decl)) wrappers.push(sym.name);
  }
  return { props: out, wrappers };
}
