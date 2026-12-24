// RUCGo 迷你应用的 JS 运行时。跑在 QuickJS 里（后台 isolate），宿主只通过下面几个
// 以 __ 开头的函数与它说话，每个都返回一段 JSON 文本，交代这一步之后要做的事：
//   {patch: {roots: {界面: 根编号}, nodes, drop} | null, calls: [[编号, 能力名, 参数]], logs: [...], error}
//
// 界面：应用由函数组件组成（JSX 编译成 __h()）。状态都是响应式对象（SDK 的 state、stored），
// 读到哪个字段就依赖哪个字段，改了只重跑读过它的组件。父组件重跑时，参数没变的子组件跳过；
// 编译器（miniapps/studio/reactivity.ts）帮了两件事：组件里的函数按捕获的变量缓存（__memo），
// 传给组件的纯路径读取推迟到子组件里读（__lazy）。
// 宿主节点平铺成 {i, t, p, c:[子编号]} 交回去：节点按在组件里的位置沿用编号，属性、孩子都没变的
// 不再发，所以一步只交真变了的节点。
//
// 能力：rucgo.call(名字, 参数) 返回 Promise。调用先记在发件箱里，这一步结束时一起交给
// 宿主；宿主办完调 __resolve，Promise 在那时兑现。
(function (global) {
  'use strict';

  var nextId = 1;
  var handlers = {};
  // 交给宿主的 {$h: 编号}：同一编号用同一个对象，比较时按身份就够了。
  var marks = {};
  var out = null, drop = null;
  var dirty = [];
  var current = null;
  var effects = [];
  var outbox = [], logs = [];
  var pending = {};
  var nextCall = 1;
  var fatal = null;
  var afterHooks = [];
  var suspended = new Set();

  // ---- 元素 ----

  // 推迟读取：编译器把传给组件的纯路径读取 it.done 编成 __lazy(it, "done")（多段时路径是常量数组，
  // 段名以 ? 开头表示 ?.），别的没有副作用的表达式编成 __lazy(() => (表达式))，并给元素加上
  // $lazy: [这些属性名]（常量）。父组件里它只是个记号，比较时
  // 比起点和路径；子组件开始渲染时在子组件里读一次，依赖就记在子组件上。
  function Lazy(r, k) { this.r = r; this.k = k; }
  global.__lazy = function (r, k) { return new Lazy(r, k); };

  function step1(o, k) {
    if (typeof k === 'string' && k.charCodeAt(0) === 63) return o == null ? undefined : o[k.slice(1)];
    return o[k];
  }

  // 算一个值，不把依赖记到正在渲染的组件或观察者上。
  function untracked(fn) {
    var c = current, o = observer;
    current = null; observer = null;
    try { return fn(); } finally { current = c; observer = o; }
  }

  function readLazy(m) {
    var k = m.k, o = m.r;
    if (k === undefined) return o();
    if (!Array.isArray(k)) {
      // 常见情况：响应式对象上一个字段、值是基本类型：直接读原对象、登记依赖，不走 Proxy。
      if (typeof k === 'string' && k.charCodeAt(0) !== 63 && o && typeof o === 'object') {
        var raw = rawOf.get(o);
        if (raw !== undefined) {
          var v = raw[k];
          if (v === null || typeof v !== 'object') { if (v !== undefined || k in raw) { track(raw, k); return v; } }
        }
      }
      return step1(o, k);
    }
    for (var i = 0; i < k.length; i++) {
      if (o == null && i > 0 && typeof k[i - 1] === 'string' && k[i - 1].charCodeAt(0) === 63) return undefined;
      o = step1(o, k[i]);
    }
    return o;
  }

  function h(type, props) {
    var lz = null;
    if (props && props.$lazy) {
      var names = props.$lazy;
      if (typeof type !== 'function') {
        for (var n = 0; n < names.length; n++) props[names[n]] = readLazy(props[names[n]]);
        props.$lazy = undefined;
      } else {
        lz = [];
        for (var n2 = 0; n2 < names.length; n2++) lz.push(props[names[n2]]);
        lz.names = names;
      }
    }
    if (global.__uiProps && !lz) checkProps(type, props);
    var children = [];
    for (var i = 2; i < arguments.length; i++) {
      var c = arguments[i];
      if (c !== null && typeof c === 'object' && !Array.isArray(c)) children.push(c); else flat(c, children);
    }
    return { type: type, props: props || {}, children: children, lz: lz };
  }

  // 交给组件函数的参数：推迟的属性就地读好（记号另存在 lz 里，下次比较用）。
  function given(props, lz) {
    if (!lz) return props;
    var ns = lz.names;
    for (var i = 0; i < ns.length; i++) props[ns[i]] = readLazy(lz[i]);
    props.$lazy = undefined;
    return props;
  }

  function Fragment(props) { return props.children; }

  // ---- 查组件参数：只在制作环境试画时（rucgo check 先设好 __uiProps，表由 sdk/ui.ts 的类型生成）----
  // 查出来的以 ['props', 说明] 记进 logs，同一句只记一次。

  var propsSeen = {};

  function checkProps(type, props) {
    var table = global.__uiProps;
    var name = typeof type === 'string' ? type : type && type.$ui;
    if (!name || !table.props[name]) return;
    // 包了一层的组件（Row 等）里面再出同名的原生节点，参数已换过样子，不查。
    if (typeof type === 'string' && table.wrappers.indexOf(name) >= 0) return;
    var spec = table.props[name], p = props || {}, tag = '<' + name + '>';
    for (var k in p) {
      if (k === 'key' || k === 'children' || k === 'ref' || p[k] === undefined) continue;
      if (!(k in spec.obj)) { reportProp(tag + ' 没有参数 ' + k + '，可用的有：' + Object.keys(spec.obj).join('、')); continue; }
      // null 当没给：必填的在下面报缺。
      if (p[k] === null) continue;
      var why = mismatch(spec.obj[k], p[k], '');
      if (why) reportProp(tag + ' 的 ' + k + why);
    }
    for (var i = 0; i < spec.req.length; i++) {
      var r = spec.req[i];
      if (p[r] === undefined || p[r] === null) reportProp(tag + ' 缺参数 ' + r + (p[r] === null ? '（现在是 null）' : ''));
    }
  }

  function reportProp(text) {
    if (propsSeen[text]) return;
    propsSeen[text] = true;
    logs.push(['props', text]);
  }

  // 对得上返回 null，否则返回「路径 + 哪里不对」。
  function mismatch(spec, v, path) {
    if (v === undefined || spec.t === 'any') return null;
    if (spec.t === 'motion') return isMotion(v) && (!spec.base || v.$m) ? null : path + ' 应该是' + describe(spec) + '，现在是' + show(v);
    if (isMotion(v) && !spec.or) return path + ' 这里不能用会动的数，要' + describe(spec);
    if (v === null) return spec.null ? null : path + ' 不能是 null';
    if (spec.or) {
      for (var i = 0; i < spec.or.length; i++) if (!mismatch(spec.or[i], v, '')) return null;
      // 只有一种是对象、值也是对象时，说清楚对象里哪里不对。
      var objs = spec.or.filter(function (o) { return o.obj; });
      if (objs.length === 1 && isRecord(v)) return mismatch(objs[0], v, path);
      return path + ' 应该是' + spec.or.map(describe).join('或') + '，现在是' + show(v);
    }
    if (spec.enum) {
      if (typeof v === 'string' && spec.enum.indexOf(v) >= 0) return null;
      var opts = spec.enum.length > 16 ? spec.enum.slice(0, 16).join('、') + ' 等' : spec.enum.join('、');
      return path + ' 不能是 ' + show(v) + '，可选：' + opts;
    }
    if (spec.list) {
      if (!Array.isArray(v)) return path + ' 应该是列表，现在是' + show(v);
      for (var j = 0; j < v.length && j < 50; j++) {
        var bad = mismatch(spec.list, v[j], path + '[' + j + ']');
        if (bad) return bad;
      }
      return null;
    }
    if (spec.obj) {
      if (!isRecord(v)) return path + ' 应该是' + describe(spec) + '，现在是' + show(v);
      for (var k in v) {
        if (v[k] === undefined) continue;
        if (!(k in spec.obj)) return path + ' 里没有字段 ' + k + '，可用的有：' + Object.keys(spec.obj).join('、');
        var inner = mismatch(spec.obj[k], v[k], path + '.' + k);
        if (inner) return inner;
      }
      for (var n = 0; n < spec.req.length; n++) {
        if (v[spec.req[n]] === undefined) return path + ' 缺字段 ' + spec.req[n];
      }
      return null;
    }
    var ok = spec.t === 'any' ||
      (spec.t === 'string' && typeof v === 'string') ||
      (spec.t === 'number' && typeof v === 'number' && isFinite(v)) ||
      (spec.t === 'boolean' && typeof v === 'boolean') ||
      (spec.t === 'fn' && typeof v === 'function') ||
      (spec.t === 'object' && isRecord(v));
    return ok ? null : path + ' 应该是' + describe(spec) + '，现在是' + show(v);
  }

  function isMotion(v) { return !!v && typeof v === 'object' && ('$m' in v || '$x' in v || '$clock' in v || '$f' in v); }

  function isRecord(v) { return v !== null && typeof v === 'object' && !Array.isArray(v); }

  function describe(spec) {
    if (spec.enum) return '「' + spec.enum.slice(0, 6).join('、') + (spec.enum.length > 6 ? ' 等' : '') + '」之一';
    if (spec.list) return '列表';
    if (spec.obj) return '对象 {' + Object.keys(spec.obj).join(', ') + '}';
    if (spec.or) return spec.or.map(describe).join('或');
    if (spec.t === 'motion') return spec.base ? ' motion() 建的数' : '会动的数';
    return { string: '文字', number: '数字', boolean: 'true/false', fn: '函数', object: '对象' }[spec.t] || '其他值';
  }

  function show(v) {
    if (typeof v === 'string') return '文字 ' + JSON.stringify(v.length > 20 ? v.slice(0, 20) + '…' : v);
    if (typeof v === 'number') return '数字 ' + v;
    if (typeof v === 'boolean') return String(v);
    if (typeof v === 'function') return '函数';
    if (isMotion(v)) return '会动的数';
    if (Array.isArray(v)) return '列表';
    if (v && typeof v === 'object') return '对象';
    return String(v);
  }

  function flat(x, into) {
    if (x === null || x === undefined || x === false || x === true) return;
    if (Array.isArray(x)) {
      for (var i = 0; i < x.length; i++) {
        var y = x[i];
        if (y !== null && typeof y === 'object' && !Array.isArray(y)) into.push(y); else flat(y, into);
      }
      return;
    }
    if (typeof x === 'string' || typeof x === 'number') { into.push(h('Text', { text: String(x) })); return; }
    into.push(x);
  }

  // ---- 组件里的位 ----
  // state、computed、resource、effect 在组件里调用时各占一个位，组件重跑时拿回同一个。编译器给每个
  // 调用处加了位置（最后一个参数，以 \u0001 开头），同一位置在这次渲染里第几次调用就是第几个位，所以
  // 写在 if、循环里也认得准。没经过编译（测试里直接跑）时退回按调用顺序认。这次渲染没用到的位在渲染
  // 完后清掉（effect 收尾、resource 作废）。
  function slot(site, create) {
    var inst = current;
    if (!inst) return null;
    var key;
    if (site) {
      var sc = inst.siteCount || (inst.siteCount = {});
      var n = sc[site] = (sc[site] || 0) + 1;
      key = n > 1 ? site + '#' + n : site;
    } else key = '#' + (inst.hookIndex++);
    var slots = inst.slots || (inst.slots = {});
    var s = slots[key];
    if (!s) s = slots[key] = { value: create(), gen: 0 };
    s.gen = inst.gen;
    return s;
  }

  function dropSlots(inst, all) {
    for (var k in inst.slots) {
      var s = inst.slots[k];
      if (!all && s.gen === inst.gen) continue;
      delete inst.slots[k];
      if (s.value && typeof s.value.dispose === 'function') { try { s.value.dispose(); } catch (e) { report(e); } }
    }
  }

  // 组件重跑拿回同一个对象（SDK 的 motion）；在模块顶层就是新建一个。
  function keep(create, site) {
    var s = slot(site, create);
    return s ? s.value : create();
  }

  function siteOf(args, at) {
    var v = args[args.length - 1];
    return args.length > at && typeof v === 'string' && v.charCodeAt(0) === 1 ? v : null;
  }

  function markDirty(inst) {
    if (!inst.dirty && inst.alive) { inst.dirty = true; dirty.push(inst); }
  }

  // ---- 渲染 ----

  // 参数比较：函数、响应式数据按身份（组件里的函数编译器已按捕获的变量缓存），普通对象、数组、
  // JSX 元素按内容，推迟读取的记号比起点和路径。
  function same(a, b, depth) {
    if (a === b) return true;
    if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || depth > 6) return false;
    if (a.constructor === Lazy) return b.constructor === Lazy && a.r === b.r && a.k === b.k;
    if (Array.isArray(a)) {
      if (!Array.isArray(b) || a.length !== b.length) return false;
      for (var i = 0; i < a.length; i++) if (a[i] !== b[i] && !same(a[i], b[i], depth + 1)) return false;
      return true;
    }
    if (a.props !== undefined && a.children !== undefined && a.type !== undefined) {
      return a.type === b.type && b.props !== undefined && sameProps(a.props, a.lz, b.props, b.lz, depth + 1) &&
        same(a.children, b.children, depth + 1);
    }
    if (rawOf.has(a) || rawOf.has(b)) return false;
    var pa = Object.getPrototypeOf(a);
    if (pa !== Object.getPrototypeOf(b) || (pa !== Object.prototype && pa !== null)) return false;
    var n = 0;
    for (var k in a) { n++; var x = a[k], y = b[k]; if (x !== y && ((y === undefined && !(k in b)) || !same(x, y, depth + 1))) return false; }
    for (var k2 in b) n--;
    return n === 0;
  }

  // a/la：上次的参数（推迟的属性已读成值）和记号；b/lb：这次的。
  function sameProps(a, la, b, lb, depth) {
    var names = lb ? lb.names : null;
    if ((la ? la.names : null) !== names) return false;
    if (lb) for (var i = 0; i < lb.length; i++) {
      var x = la[i], y = lb[i];
      if (x === y) continue;
      if (y.k === undefined) { if (x.k !== undefined) return false; continue; }
      if (x.r !== y.r || x.k !== y.k) return false;
      // 起点不是响应式数据：改了也没人通知，只能现在读出来比。
      if (!rawOf.has(y.r) && !same(a[names[i]], readLazy(y), depth)) return false;
    }
    if (lb) for (var i2 = 0; i2 < lb.length; i2++) {
      // 包成函数的表达式：每次都是新函数，只能算出值来比（不记依赖，子组件画的时候自己会记）。
      var y2 = lb[i2];
      if (y2.k === undefined && !same(a[names[i2]], untracked(y2.r), depth)) return false;
    }
    var n = 0;
    for (var k in b) {
      if (k === '$lazy') continue;
      n++;
      if (names && names.indexOf(k) >= 0) continue;
      var v = b[k], w = a[k];
      if (v !== w && ((w === undefined && !(k in a)) || !same(w, v, depth))) return false;
    }
    for (var k2 in a) if (k2 !== '$lazy') n--;
    return n === 0;
  }

  // 还没画过的组件：位、孩子、节点表都按需再建。
  var NONE = Object.freeze({});

  function newInst(type, props, lz, depth, parent) {
    return { id: nextId++, type: type, props: props, lz: lz, hookIndex: 0, slots: null, siteCount: null, gen: 0,
      memo: null, deps: null, depth: depth, parent: parent || null, kids: null, host: NONE, hmap: NONE, rootId: 0,
      dirty: false, alive: true };
  }

  // 节点按「在这个组件里的位置」认：同一位置、同一类型沿用编号，属性和孩子都没变就不再发。
  // 回调按「位置+属性名」给固定编号，每次渲染把编号指到最新的函数。
  var newHost = null, newH = null;

  function renderInst(inst) {
    inst.dirty = false;
    untrack(inst);
    inst.gen++;
    inst.hookIndex = 0;
    inst.siteCount = null;
    var oldRoot = inst.rootId;
    var oldKids = inst.kids, oldHost = inst.host, oldH = inst.hmap;
    inst.kids = null;
    var prev = current, prevHost = newHost, prevH = newH;
    current = inst;
    var el, done = false;
    suspended.delete(inst);
    try {
      var args = given(inst.props, inst.lz);
      if (inst.lz && global.__uiProps) checkProps(inst.type, args);
      el = inst.type(args);
      done = true;
    } catch (e) {
      // 组件要的数据还没到（比如 stored 在读存储）：抛出的是 Promise。先画空，到了再重画。
      if (!e || typeof e.then !== 'function') throw e;
      e.then(function () { markDirty(inst); }, function () { markDirty(inst); });
      suspended.add(inst);
      el = null;
    } finally { current = prev; }
    if (done) dropSlots(inst, false);
    var list;
    if (el !== null && typeof el === 'object' && !Array.isArray(el)) list = [el];
    else { list = []; flat(el, list); }
    // 什么都不画的组件交一个 Empty，宿主不占位置。
    if (list.length === 0) list = [h('Empty')];
    // 交回多个节点（Fragment）的组件包一层 Group，宿主把它的孩子摊进父节点，像没有这层一样。
    else if (list.length !== 1) list = [h('Group', {}, list)];
    newHost = {}; newH = {};
    try {
      inst.rootId = emit(inst, list[0], oldKids, oldHost, oldH, 'r', true);
    } finally {
      var host = newHost, hm = newH;
      newHost = prevHost; newH = prevH;
      for (var pk in oldHost) if (!host[pk] || host[pk].id !== oldHost[pk].id) drop.push(oldHost[pk].id);
      for (var hk in oldH) if (!(hk in hm)) { delete handlers[oldH[hk]]; delete marks[oldH[hk]]; }
      inst.host = host; inst.hmap = hm;
    }
    for (var k in oldKids) unmount(oldKids[k]);
    // 最外层节点换了编号（比如挂起时画的 Empty 换成了别的组件）：父组件要重新指过来。
    if (oldRoot && oldRoot !== inst.rootId && inst.parent) markDirty(inst.parent);
  }

  function emit(inst, el, oldKids, oldHost, oldH, path, isRoot) {
    if (typeof el.type === 'function') {
      var key = el.props.key !== undefined ? 'k' + el.props.key : path + ':' + (el.type.name || 'c');
      var props = el.props;
      if (el.children.length) {
        props = {};
        for (var pn in el.props) props[pn] = el.props[pn];
        props.children = el.children;
      }
      var kid = oldKids && oldKids[key];
      if (kid && kid.type === el.type) {
        delete oldKids[key];
        if (kid.dirty || !sameProps(kid.props, kid.lz, props, el.lz, 0)) { kid.props = props; kid.lz = el.lz; renderInst(kid); }
      } else {
        kid = newInst(el.type, props, el.lz, inst.depth + 1, inst);
        renderInst(kid);
      }
      (inst.kids || (inst.kids = {}))[key] = kid;
      return kid.rootId;
    }
    var old = oldHost[path];
    var id = isRoot ? inst.id : (old && old.t === el.type ? old.id : nextId++);
    var p = {}, changed = !old || old.id !== id;
    var op = old ? old.p : null, np = 0;
    for (var name in el.props) {
      var v = el.props[name];
      if (v === undefined || name === 'children' || name === '$lazy') continue;
      np++;
      if (typeof v !== 'object' && typeof v !== 'function') {
        // 常见情况：字符串、数字、布尔，不用换回调。
        p[name] = v;
        if (!changed && op[name] !== v) changed = true;
        continue;
      }
      var w = p[name] = wire(v, oldH, path + '#' + name);
      if (!changed && !sameWired(op[name], w)) changed = true;
    }
    if (!changed && np !== old.n) changed = true;
    var c = [];
    for (var i = 0; i < el.children.length; i++) {
      var child = el.children[i];
      var ck = child.props.key !== undefined ? 'k' + child.props.key : String(i);
      c.push(emit(inst, child, oldKids, oldHost, oldH, path + '/' + ck, false));
    }
    if (!changed) {
      var oc = old.c;
      if (oc.length !== c.length) changed = true;
      else for (var j = 0; j < c.length; j++) if (oc[j] !== c[j]) { changed = true; break; }
    }
    newHost[path] = { id: id, t: el.type, p: p, n: np, c: c };
    if (changed) {
      var node = { i: id, t: el.type, p: p };
      if (c.length) node.c = c;
      out.push(node);
    }
    return id;
  }

  // 交给宿主的属性值（回调已换成 {$h}）是否和上次一样。
  function sameWired(a, b) {
    if (a === b) return true;
    if (!a || !b || typeof a !== 'object' || typeof b !== 'object') return false;
    if (Array.isArray(a)) {
      if (!Array.isArray(b) || a.length !== b.length) return false;
      for (var i = 0; i < a.length; i++) if (!sameWired(a[i], b[i])) return false;
      return true;
    }
    if (Array.isArray(b)) return false;
    var n = 0;
    for (var k in a) { n++; if (!sameWired(a[k], b[k])) return false; }
    for (var k2 in b) n--;
    return n === 0;
  }

  // 参数里的函数（包括数组、对象里的，如菜单项的 onPress）换成 {$h: 编号}，编号按位置固定。
  function wire(v, oldH, hk) {
    if (typeof v === 'function') {
      var hid = oldH[hk];
      if (hid === undefined) hid = nextId++;
      handlers[hid] = v;
      newH[hk] = hid;
      return marks[hid] || (marks[hid] = { $h: hid });
    }
    if (Array.isArray(v)) {
      var a = null;
      for (var i = 0; i < v.length; i++) {
        var x = v[i];
        var w = x !== null && (typeof x === 'object' || typeof x === 'function') ? wire(x, oldH, hk + '.' + i) : x;
        if (w !== x && !a) a = v.slice(0, i);
        if (a) a.push(w);
      }
      return a || v;
    }
    if (v && typeof v === 'object' && Object.getPrototypeOf(v) === Object.prototype) {
      var o = null;
      for (var k in v) {
        var y = v[k];
        if (y === null || (typeof y !== 'object' && typeof y !== 'function')) continue;
        var z = wire(y, oldH, hk + '.' + k);
        if (z !== y) { if (!o) o = Object.assign({}, v); o[k] = z; }
      }
      return o || v;
    }
    return v;
  }

  function unmount(inst) {
    inst.alive = false;
    untrack(inst);
    suspended.delete(inst);
    for (var pk in inst.host) drop.push(inst.host[pk].id);
    for (var hk in inst.hmap) { delete handlers[inst.hmap[hk]]; delete marks[inst.hmap[hk]]; }
    dropSlots(inst, true);
    for (var k in inst.kids) unmount(inst.kids[k]);
  }

  // 编译器把组件里的函数包成 __memo(位置, [捕获的值], 函数)：渲染中，同一位置、捕获的值逐个相同，
  // 就交回上次那个函数（代码相同、捕获相同，行为就相同），子组件的参数比较才能相等。不在渲染中
  // （事件处理里）原样返回。同一位置在循环里出现多次，按第一个捕获的值分开找。
  global.__memo = function (site, caps, fn) {
    var inst = current;
    if (!inst) return fn;
    var m = inst.memo || (inst.memo = {});
    var e = m[site];
    if (!e) e = m[site] = { gen: inst.gen, prev: null, cur: new Map() };
    else if (e.gen !== inst.gen) { e.prev = e.cur; e.cur = new Map(); e.gen = inst.gen; }
    var key = caps.length ? caps[0] : null;
    var list = e.prev && e.prev.get(key), hit = null;
    if (list) {
      for (var i = 0; i < list.length; i++) {
        var c = list[i].caps, ok = true;
        for (var j = 1; j < caps.length; j++) if (c[j] !== caps[j]) { ok = false; break; }
        if (ok) { hit = list[i]; list.splice(i, 1); break; }
      }
    }
    var entry = hit || { caps: caps, fn: fn };
    var now = e.cur.get(key);
    if (now) now.push(entry); else e.cur.set(key, [entry]);
    return entry.fn;
  };

  // 内置长列表：只渲染屏幕附近 100 行。宿主建到这段边上时发 onRange，这段挪到以它为中心。
  function VirtualList(props) {
    var s = slot(null, function () { return reactive({ start: 0 }).proxy; }).value;
    var items = props.items, size = 100;
    var from = Math.max(0, Math.min(s.start, items.length - size));
    var to = Math.min(items.length, from + size);
    var rows = [];
    for (var i = from; i < to; i++) rows.push(props.renderItem(items[i], i));
    return h('VList', { count: items.length, from: from,
      onRange: function (i) { s.start = Math.max(0, i - 50); } }, rows);
  }

  // ---- 响应式数据 ----
  // reactive(初始值, {gate, onChange}) 给一个深层响应式的对象/数组：直接改，读过它的组件和
  // 观察者（observe）自动重跑。依赖按「对象+字段」记：读了哪个字段，只在那个字段改了时重跑；
  // 列举键（for…in、Object.keys、展开）单独记，增删字段时重跑。gate 在读根时调用，返回 Promise
  // 就表示还没准备好（比如还在读存储），组件就挂起。onChange 在每次改动后调用（SDK 用它安排写存储）。

  var proxyOf = new WeakMap(), rawOf = new WeakMap();
  var observer = null;
  var ITER = '\u0000keys';
  // 依赖表挂在原对象上（不可枚举的符号属性，JSON、展开、Object.keys 都看不到）；对象不可扩展时放 WeakMap。
  var SUBS = Symbol('rucgo.subs'), subsOf = new WeakMap();

  function isPlain(v) {
    if (!v || typeof v !== 'object') return false;
    var p = Object.getPrototypeOf(v);
    return Array.isArray(v) || p === Object.prototype || p === null;
  }

  function subsTable(t, make) {
    var m = t[SUBS];
    if (m) return m;
    m = subsOf.get(t);
    if (m || !make) return m;
    m = Object.create(null);
    if (Object.isExtensible(t)) Object.defineProperty(t, SUBS, { value: m });
    else subsOf.set(t, m);
    return m;
  }

  // 读：把正在渲染的组件或正在跑的观察者记到 (对象, 字段) 上，它自己也记下这张表，重跑前撤掉。
  function track(t, k) {
    var who = observer || current;
    if (!who) return;
    var m = subsTable(t, true);
    var b = m[k];
    if (!b) b = m[k] = new Set();
    if (!b.has(who)) { b.add(who); (who.deps || (who.deps = [])).push(b); }
  }

  function untrack(who) {
    var d = who.deps;
    if (!d) return;
    for (var i = 0; i < d.length; i++) d[i].delete(who);
    who.deps = null;
  }

  function notify(set) {
    set.forEach(function (s) {
      if (typeof s.invalidate === 'function') s.invalidate();
      else if (s.alive) markDirty(s);
      else set.delete(s);
    });
  }

  // 写：叫醒读过这个字段的；shape 为真（加了、删了字段，数组长度变了）时也叫醒列举过键的。
  function trigger(t, k, shape) {
    var m = subsTable(t, false);
    if (!m) return;
    var s = m[k];
    if (s) notify(s);
    if (shape) {
      var it = m[ITER];
      if (it) notify(it);
      if (Array.isArray(t) && k !== 'length') { var l = m.length; if (l) notify(l); }
    }
  }

  // 存进来的新列表、新对象里夹着响应式的东西（data.list = [...rest, first]）：换成它们原来的对象，
  // 免得代理外面再包代理。已经在用的对象不动。
  function unwrap(v, depth) {
    var raw = rawOf.get(v);
    if (raw) return raw;
    if (depth > 8 || !isPlain(v) || proxyOf.has(v) || Object.isFrozen(v)) return v;
    for (var k in v) {
      var x = v[k];
      if (x !== null && typeof x === 'object') { var y = unwrap(x, depth + 1); if (y !== x) v[k] = y; }
    }
    return v;
  }

  function wrap(st, target, isRoot) {
    var hit = proxyOf.get(target);
    if (hit) return hit;
    var p = new Proxy(target, {
      get: function (t, k, r) {
        if (isRoot && st.gate) { var w = st.gate(); if (w) throw w; }
        if (typeof k !== 'symbol') track(t, k);
        var v = Reflect.get(t, k, r);
        return isPlain(v) && !rawOf.has(v) ? wrap(st, v, false) : v;
      },
      has: function (t, k) { if (typeof k !== 'symbol') track(t, k); return Reflect.has(t, k); },
      ownKeys: function (t) { track(t, ITER); return Reflect.ownKeys(t); },
      set: function (t, k, v) {
        var raw = v !== null && typeof v === 'object' ? unwrap(v, 0) : v;
        if (t[k] === raw && k !== 'length') return true;
        var isArr = Array.isArray(t);
        var had = Object.prototype.hasOwnProperty.call(t, k), len = isArr ? t.length : 0;
        t[k] = raw;
        trigger(t, k, !had || (isArr && (k === 'length' || t.length !== len)));
        if (st.onChange) st.onChange();
        return true;
      },
      deleteProperty: function (t, k) {
        if (!(k in t)) return true;
        delete t[k];
        trigger(t, k, true);
        if (st.onChange) st.onChange();
        return true;
      }
    });
    proxyOf.set(target, p);
    rawOf.set(p, target);
    return p;
  }

  function reactive(initial, opts) {
    var st = { gate: opts && opts.gate, onChange: opts && opts.onChange };
    var proxy = wrap(st, initial, true);
    return {
      proxy: proxy,
      raw: initial,
      // 整体换内容（读完存储时），对象身份不变。读过下层的一定先读过根上的字段，叫醒根上的就够了。
      replace: function (v) {
        var keys = {};
        for (var k0 in initial) keys[k0] = true;
        if (Array.isArray(initial)) { initial.length = 0; Array.prototype.push.apply(initial, v); }
        else { for (var k in initial) delete initial[k]; Object.assign(initial, v); }
        for (var k1 in initial) keys[k1] = true;
        for (var k2 in keys) trigger(initial, k2, false);
        trigger(initial, 'length', true);
      }
    };
  }

  // 观察者：跑一段函数，记下它读了什么；读过的一改就作废（只叫一次），由 onInvalidate 决定怎么重跑。
  function Observer(onInvalidate) { this.live = true; this.deps = null; this.on = onInvalidate; }
  Observer.prototype.invalidate = function () {
    if (!this.live) return;
    this.live = false;
    untrack(this);
    this.on();
  };
  Observer.prototype.stop = function () { this.live = false; untrack(this); };

  function runObserved(obs, fn) {
    var prev = observer, prevCur = current;
    observer = obs; current = null;
    try { return fn(); } finally { observer = prev; current = prevCur; }
  }

  // 跑 fn，记下它读了哪些响应式数据；那些数据一改就调 onInvalidate。fn 里读到没准备好的数据
  // 会抛 Promise，由调用方处理。
  function observe(fn, onInvalidate) { return runObserved(new Observer(onInvalidate), fn); }

  function isThenable(e) { return e && typeof e.then === 'function'; }

  // ---- state / computed / resource / effect ----
  // SDK 的同名函数调这里。组件里调用时占一个位（见 slot），组件重跑拿回同一个；在模块顶层调用就是
  // 整个应用共用的一份。

  function state(init, site) {
    var s = slot(site, function () { return reactive(typeof init === 'function' ? init() : init).proxy; });
    if (s) return s.value;
    return reactive(typeof init === 'function' ? init() : init).proxy;
  }

  // 算出来的值：用到时才算，读过的数据变了才重算；交回一个取值函数。
  function makeComputed(fn) {
    var cell = {}, c = { value: undefined, stale: true, obs: null };
    function get() {
      track(cell, 'v');
      if (c.stale) {
        if (c.obs) c.obs.stop();
        var obs = c.obs = new Observer(function () { c.stale = true; trigger(cell, 'v', false); });
        c.stale = false;
        try { c.value = runObserved(obs, fn); } catch (e) { c.stale = true; throw e; }
      }
      return c.value;
    }
    get.dispose = function () { if (c.obs) c.obs.stop(); c.stale = true; };
    return get;
  }

  function computed(fn, site) {
    var s = slot(site, function () { return makeComputed(function () { return s.fn(); }); });
    if (s) { s.fn = fn; return s.value; }
    return makeComputed(fn);
  }

  // 异步取来的值：{data, error, loading, reload}。第一次被读时开始取；取的函数里（第一个 await 之前）
  // 读到的数据变了就重取。重取时保留上一次的 data，界面不闪空。
  function makeResource(fn, describeError) {
    var r = { run: 0, obs: null, started: false, alive: true, queued: false };
    var cell = reactive({ data: null, error: null, loading: true, reload: function () { schedule(); } }, {
      gate: function () { if (!r.started) { r.started = true; schedule(); } return null; }
    });
    var data = cell.proxy;
    function schedule() {
      if (!r.alive || r.queued) return;
      r.queued = true;
      effects.push(function () { r.queued = false; start(); });
    }
    function start() {
      if (!r.alive) return;
      var id = ++r.run;
      if (r.obs) r.obs.stop();
      r.obs = new Observer(schedule);
      data.loading = true;
      data.error = null;
      var p;
      try { p = runObserved(r.obs, r.fn); } catch (e) {
        if (isThenable(e)) { e.then(schedule, schedule); return; }
        p = Promise.reject(e);
      }
      Promise.resolve(p).then(function (v) {
        if (id !== r.run || !r.alive) return;
        data.data = v; data.loading = false;
      }, function (e) {
        if (id !== r.run || !r.alive) return;
        data.error = describeError ? describeError(e) : String(e && e.message || e);
        data.loading = false;
      });
    }
    r.fn = fn;
    return { data: data, r: r, dispose: function () { r.alive = false; if (r.obs) r.obs.stop(); } };
  }

  function resource(fn, describeError, site) {
    var s = slot(site, function () { return makeResource(fn, describeError); });
    if (s) { s.value.r.fn = fn; return s.value.data; }
    return makeResource(fn, describeError).data;
  }

  // 副作用：渲染完后跑；读过的数据变了再跑（先调上次返回的收尾函数）。组件里的随组件卸载收尾。
  function makeEffect(fn) {
    var e = { fn: fn, cleanup: null, alive: true, queued: false, obs: null };
    function schedule() {
      if (!e.alive || e.queued) return;
      e.queued = true;
      effects.push(run);
    }
    function clean() {
      var c = e.cleanup;
      e.cleanup = null;
      if (typeof c === 'function') { try { c(); } catch (x) { report(x); } }
    }
    function run() {
      e.queued = false;
      if (!e.alive) return;
      clean();
      if (e.obs) e.obs.stop();
      e.obs = new Observer(schedule);
      try { e.cleanup = runObserved(e.obs, e.fn); } catch (x) {
        if (isThenable(x)) x.then(schedule, schedule); else report(x);
      }
    }
    schedule();
    return { e: e, dispose: function () { e.alive = false; if (e.obs) e.obs.stop(); clean(); } };
  }

  function effect(fn, site) {
    var s = slot(site, function () { return makeEffect(fn); });
    if (s) { s.value.e.fn = fn; return; }
    makeEffect(fn);
  }

  // 组件函数拿到的参数（给自己展开元素的地方用，比如磁贴）：推迟的属性读好、孩子放进 children。
  function propsOf(el) {
    var p = {};
    for (var k in el.props) if (k !== '$lazy') p[k] = el.props[k];
    if (el.lz) for (var i = 0; i < el.lz.names.length; i++) p[el.lz.names[i]] = readLazy(el.lz[i]);
    if (el.children.length) p.children = el.children;
    return p;
  }

  // ---- 页面栈 ----
  // 根组件画一个 Pages，第一个孩子是首页，后面是一层层压上去的页（从底部弹出的面板包一层
  // Sheet），最后是浮层：排在最前的一个对话框（Dialog）、还没显示的底部提示（Toast）。
  // open(组件, 参数) 压一层，back() / close(值) 退一层，压的时候给的 Promise 收到退出时的值；
  // 用户在 App 里返回、下滑关面板时宿主调 onBack(第几层)。
  //
  // 一个应用可以同时有几处界面：它自己（app），和它接管的 App 页面（wrap 了 page.* 的，见 SDK 的
  // wrap），各有各的页面栈、对话框、提示，数据是同一份。open、confirm 这些落在用户最近操作的
  // 那一处（here）。
  var roots = { app: newRoot('app') };
  var here = roots.app;
  // 用户点了应用放在 App 页面里的按钮：open、confirm 落在这一处，它自己什么都不画。
  var pages = { wrap: function () { return null; } };

  function newRoot(name) { return { name: name, inst: null, stack: [], dialogs: [], toasts: [] }; }
  function redraw(r) { if (r.inst) markDirty(r.inst); }

  function Pages(props) {
    var r = props.root;
    var kids = r.stack.map(function (e) {
      var page = h(e.C, Object.assign({ key: 'page' + e.id }, e.props));
      return e.sheet ? h('Sheet', { key: 'sheet' + e.id }, page) : page;
    });
    var d = r.dialogs[0];
    if (d) {
      kids.push(h('Dialog', {
        key: 'dialog' + d.id, title: d.title, message: d.message, confirm: d.confirm, cancel: d.cancel,
        destructive: d.destructive,
        onConfirm: function () { answer(r, d, true); },
        onCancel: d.cancel == null ? undefined : function () { answer(r, d, false); }
      }));
    }
    r.toasts.forEach(function (t) {
      kids.push(h('Toast', {
        key: 'toast' + t.id, text: t.text, action: t.action, onAction: t.onAction,
        onDone: function () { dropToast(r, t); }
      }));
    });
    return h('Pages', { onBack: function (index) { if (index > 0) pop(r, index, undefined); } }, kids);
  }

  // 退到只剩 index 层：退掉的各层按从上往下收到 value（只有最上面那层是 close 给的值）。
  function pop(r, index, value) {
    while (r.stack.length > index) {
      var e = r.stack.pop();
      if (e.done) e.done(r.stack.length === index ? value : undefined);
    }
    redraw(r);
  }

  function push(C, props, sheet) {
    if (typeof C !== 'function') throw new Error((sheet ? 'sheet' : 'open') + ' 要传页面组件');
    var r = here;
    return new Promise(function (resolve) {
      r.stack.push({ C: C, props: props || {}, id: nextId++, sheet: sheet, done: resolve });
      redraw(r);
    });
  }

  function open(C, props) { return push(C, props, false); }
  function sheet(C, props) { return push(C, props, true); }

  function back() { if (here.stack.length > 1) pop(here, here.stack.length - 1, undefined); }
  function close(value) { if (here.stack.length > 1) pop(here, here.stack.length - 1, value); }

  function dialog(spec) {
    var r = here;
    return new Promise(function (resolve) {
      r.dialogs.push(Object.assign({ id: nextId++, done: resolve }, spec));
      redraw(r);
    });
  }

  function answer(r, d, yes) {
    r.dialogs = r.dialogs.filter(function (x) { return x !== d; });
    d.done(yes);
    redraw(r);
  }

  // 提示条收起时（宿主交 onDone）才从树上拿掉，「撤销」这类按钮在那之前一直点得到。宿主
  // 没画出来（预览没在看）也不会一直留着：过一会儿自己拿掉。
  function toast(text, action, onAction) {
    var r = here;
    var t = { id: nextId++, text: String(text), action: action, onAction: onAction };
    r.toasts.push(t);
    global.setTimeout(function () { dropToast(r, t); }, 10000);
    redraw(r);
  }

  function dropToast(r, t) {
    if (r.toasts.indexOf(t) < 0) return;
    r.toasts = r.toasts.filter(function (x) { return x !== t; });
    redraw(r);
  }

  // 收掉一处界面：压着的页都退掉，还开着的对话框当作取消。
  function closeRoot(r) {
    while (r.stack.length) { var e = r.stack.pop(); if (e.done) e.done(undefined); }
    r.dialogs.forEach(function (d) { d.done(false); });
    r.dialogs = [];
    r.toasts = [];
    if (r.inst) unmount(r.inst);
    r.inst = null;
  }

  // ---- 能力 ----

  // onEmit：能力途中送来的每一段（ai.generate 流式的字）。
  function call(name, args, onEmit) {
    return new Promise(function (resolve, reject) {
      var id = nextCall++;
      pending[id] = { resolve: resolve, reject: reject, onEmit: onEmit };
      outbox.push([id, name, args === undefined ? null : args]);
    });
  }

  // ---- 计时器 ----
  // 由宿主计时（Dart 的 Timer），到点调 __timer(编号) 跑一步。应用关掉时宿主全部撤掉。
  // 开、撤都随这一步的结果交给宿主（timers）。
  var timers = {};
  var timerOps = [];
  var nextTimer = 1;

  function addTimer(fn, ms, args, repeat) {
    if (typeof fn !== 'function') throw new Error((repeat ? 'setInterval' : 'setTimeout') + ' 要传函数');
    var id = nextTimer++;
    var delay = Math.max(repeat ? 50 : 0, Number(ms) || 0);
    timers[id] = { fn: fn, args: args, repeat: repeat };
    timerOps.push([id, delay, repeat]);
    return id;
  }

  function clearTimer(id) {
    if (!timers[id]) return;
    delete timers[id];
    timerOps.push([id, -1, false]);
  }

  global.setTimeout = function (fn, ms) { return addTimer(fn, ms, Array.prototype.slice.call(arguments, 2), false); };
  global.setInterval = function (fn, ms) { return addTimer(fn, ms, Array.prototype.slice.call(arguments, 2), true); };
  global.clearTimeout = clearTimer;
  global.clearInterval = clearTimer;

  // 只调回调；宿主随后排空异步任务（await 等计时器的那段接着跑）再 __settle 收尾。
  // 回调出错照浏览器的做法只记日志，不让整个应用停掉。
  global.__timer = function (id) {
    var t = timers[id];
    if (!t) return;
    if (!t.repeat) delete timers[id];
    try { t.fn.apply(null, t.args); } catch (e) { report(e); }
  };

  function RucgoError(code, message, permission) {
    var e = new Error(message || code);
    e.code = code;
    if (permission) e.permission = permission;
    return e;
  }

  // ---- 每一步收尾 ----

  function report(e) {
    logs.push(['error', String(e && e.stack ? e.message + '\n' + e.stack : e)]);
  }

  function step(fn) {
    out = []; drop = [];
    try {
      fn();
      // 渲染与副作用交替到稳定：副作用里设状态会再标脏。限 20 轮，防止死循环。
      for (var round = 0; round < 20; round++) {
        if (dirty.length) {
          var list = dirty.sort(function (a, b) { return a.depth - b.depth; });
          dirty = [];
          for (var i = 0; i < list.length; i++) if (list[i].dirty && list[i].alive) renderInst(list[i]);
        }
        if (effects.length) {
          var run = effects; effects = [];
          for (var j = 0; j < run.length; j++) { try { run[j](); } catch (e) { report(e); } }
          continue;
        }
        if (dirty.length) continue;
        // 界面稳定了：给 SDK 收尾（对通知、写存储）。收尾里改了状态就再来一轮。
        for (var a = 0; a < afterHooks.length; a++) { try { afterHooks[a](); } catch (e) { report(e); } }
        if (!dirty.length && !effects.length) break;
      }
    } catch (e) {
      report(e);
      fatal = String(e && e.message || e);
    }
    var result = { patch: out.length || drop.length ? { roots: rootIds(), nodes: out, drop: drop } : null,
      calls: outbox, logs: logs };
    if (timerOps.length) result.timers = timerOps;
    if (fatal) result.error = fatal;
    out = null; drop = null; outbox = []; logs = []; fatal = null; timerOps = [];
    return JSON.stringify(result);
  }

  function rootIds() {
    var ids = {};
    for (var name in roots) if (roots[name].inst) ids[name] = roots[name].inst.rootId;
    return ids;
  }

  // 画一处界面：不给名字是应用自己；page.* 是它接管的那个 App 页面，data 是页面交给它的数据；settings 是设置页。
  // 应用自己的 data 给 "settings" 时，首页上面先压好设置页（制作时的 rucgo open settings）。
  global.__mount = function (name, dataJson) {
    name = name || 'app';
    return step(function () {
      // 没有自己页面的应用，打开就是它的设置页。
      var C = name === 'app' ? global.App || pages.settings : pages[name];
      if (typeof C !== 'function') throw new Error(name === 'app' ? '应用没有 export default 首页' : name === 'settings' ? '应用没有设置页' : '应用没有接管 ' + name);
      var r = roots[name];
      if (r) closeRoot(r); else r = roots[name] = newRoot(name);
      here = r;
      var data = JSON.parse(dataJson || 'null');
      r.stack = [{ C: C, props: name === 'app' ? {} : { data: data }, id: nextId++ }];
      if (name === 'app' && data === 'settings' && C !== pages.settings) {
        if (!pages.settings) throw new Error('应用没有设置页');
        r.stack.push({ C: pages.settings, props: {}, id: nextId++ });
      }
      r.inst = newInst(Pages, { root: r }, null, 0);
      renderInst(r.inst);
    });
  };

  // 页面交给应用的数据变了。
  global.__pageData = function (name, dataJson) {
    return step(function () {
      var r = roots[name];
      if (!r || !r.inst) return;
      r.stack[0].props = { data: JSON.parse(dataJson) };
      redraw(r);
    });
  };

  // 这处界面不显示了。应用还开着（别处还在用）。
  global.__unmount = function (name) {
    return step(function () {
      var r = roots[name];
      if (!r) return;
      closeRoot(r);
      if (here !== r) return;
      for (var other in roots) if (roots[other].inst) here = roots[other];
    });
  };

  // name：在哪处界面上操作的。
  global.__event = function (id, valueJson, name) {
    return step(function () {
      var r = roots[name || 'app'];
      if (r && r.inst) here = r;
      var fn = handlers[id];
      if (fn) fn(valueJson === undefined ? undefined : JSON.parse(valueJson));
    });
  };

  // 宿主办完一个能力调用。Promise 的回调要等宿主执行待办任务时才跑，所以宿主调完这个
  // 还要调 __settle 收尾。
  global.__resolve = function (id, ok, json) {
    var p = pending[id];
    if (!p) return;
    delete pending[id];
    var v = json === undefined ? null : JSON.parse(json);
    if (ok) p.resolve(v); else p.reject(RucgoError(v.code, v.message, v.permission));
  };

  // 能力途中送来的一段。宿主调完这个会跑待办任务再 __settle 收尾（监听里常有 await）。
  global.__emit = function (id, json) {
    var p = pending[id];
    if (p && p.onEmit) { try { p.onEmit(JSON.parse(json)); } catch (e) { report(e); } }
  };

  global.__settle = function () { return step(function () {}); };

  // 宿主跑完待办任务后问一声：还有没交出去的东西吗（Promise 回调里发的能力调用、设的状态、
  // 日志、计时器）。有就再 __settle 一次。
  global.__busy = function () {
    return outbox.length || dirty.length || effects.length || logs.length || timerOps.length ? 1 : 0;
  };

  // 通知上的按钮。应用还没注册监听（比如还在读存储）时先排着，注册时补交。
  var actionListeners = [];
  var actionQueue = [];
  function onNotificationAction(fn) {
    actionListeners.push(fn);
    var queued = actionQueue; actionQueue = [];
    for (var i = 0; i < queued.length; i++) { try { fn(queued[i]); } catch (e) { report(e); } }
    return function () { actionListeners = actionListeners.filter(function (f) { return f !== fn; }); };
  }
  global.__action = function (id) {
    return step(function () {
      if (!actionListeners.length) { actionQueue.push(id); return; }
      for (var i = 0; i < actionListeners.length; i++) actionListeners[i](id);
    });
  };

  // 不挂界面地跑（App 没开着时收到短信、点了通知按钮）：只执行应用的顶层代码（短信监听、
  // 通知）和每步收尾，不画组件。
  global.__boot = function () { return step(function () {}); };

  // 宿主叫醒：有新短信等。开着的应用也会收到。
  var wakeListeners = [];
  global.__wake = function () {
    return step(function () {
      for (var i = 0; i < wakeListeners.length; i++) wakeListeners[i]();
    });
  };

  // ---- fetch ----
  // 标准的 fetch，请求交给 net.fetch 能力去发（宿主管声明过的域名、学校登录、Cookie）。
  // 两处与浏览器不同：没声明的域名、要登录、要二次验证时抛带 code 的错误（RucgoError），
  // 不是 TypeError；响应体不分块流式给，整个到了才交。
  var NULL_BODY = { 101: 1, 103: 1, 204: 1, 205: 1, 304: 1 };

  function bytesToBase64(bytes) {
    var s = '';
    for (var i = 0; i < bytes.length; i += 0x8000) {
      s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    }
    return btoa(s);
  }

  function base64ToBytes(b64) {
    var s = atob(b64), out = new Uint8Array(s.length);
    for (var i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  }

  function abortError(signal) {
    return signal.reason !== undefined ? signal.reason : new DOMException('The operation was aborted.', 'AbortError');
  }

  function fetch(input, init) {
    return new Promise(function (resolve, reject) {
      var request = new Request(input, init);
      var signal = request.signal;
      if (signal.aborted) { reject(abortError(signal)); return; }
      var done = false;
      function onAbort() { if (!done) { done = true; reject(abortError(signal)); } }
      signal.addEventListener('abort', onAbort);
      var hasBody = request.body !== null;
      (hasBody ? request.arrayBuffer() : Promise.resolve(null)).then(function (buf) {
        var headers = [];
        request.headers.forEach(function (value, name) { headers.push([name, value]); });
        return call('net.fetch@1', {
          url: request.url,
          method: request.method,
          headers: headers,
          body: buf === null ? null : bytesToBase64(new Uint8Array(buf)),
          redirect: request.redirect
        });
      }).then(function (r) {
        if (done) return;
        done = true;
        signal.removeEventListener('abort', onAbort);
        if (request.redirect === 'error' && r.status >= 300 && r.status < 400) {
          reject(new TypeError('Failed to fetch: 跳转到了 ' + r.url + '（redirect: "error"）'));
          return;
        }
        var empty = NULL_BODY[r.status] || request.method === 'HEAD';
        var body = empty ? null : r.text !== undefined ? r.text : base64ToBytes(r.base64 || '');
        var hadType = r.headers.some(function (h) { return h[0] === 'content-type'; });
        var response = new Response(body, { status: r.status, statusText: r.statusText, headers: r.headers });
        if (!hadType) response.headers.delete('content-type');
        defineFetched(response, r.url, r.redirected);
        resolve(response);
      }).catch(function (e) {
        if (done) return;
        done = true;
        signal.removeEventListener('abort', onAbort);
        // 连不上、参数不对照标准是 TypeError；其余（没声明、要登录）保留错误码。
        if (e && (e.code === 'network' || e.code === 'invalid')) {
          var t = new TypeError('Failed to fetch: ' + e.message);
          t.code = e.code;
          reject(t);
        } else reject(e);
      });
    });
  }

  // Response 的 url、redirected 只能由 fetch 设：挂在实例上，clone 时带过去。
  function defineFetched(response, url, redirected) {
    Object.defineProperty(response, 'url', { value: url, enumerable: false });
    Object.defineProperty(response, 'redirected', { value: !!redirected, enumerable: false });
    var clone = response.clone;
    Object.defineProperty(response, 'clone', {
      value: function () { var c = clone.call(response); defineFetched(c, url, redirected); return c; },
      enumerable: false
    });
  }

  // TextDecoder 加上 GBK（gbk、gb2312、gb18030 及其别名都按 GB18030 解），交给 Dart 解码。
  var GB_LABELS = { 'chinese': 1, 'csgb2312': 1, 'csiso58gb231280': 1, 'gb2312': 1, 'gb_2312': 1, 'gb_2312-80': 1,
    'gbk': 1, 'iso-ir-58': 1, 'x-gbk': 1, 'gb18030': 2 };
  if (typeof global.TextDecoder === 'function' && typeof global.sendMessage === 'function') {
    var Utf8Decoder = global.TextDecoder;
    var hostSend = global.sendMessage;
    var GbDecoder = class TextDecoder extends Utf8Decoder {
      constructor(label, options) {
        var key = label === undefined ? 'utf-8' : String(label).trim().toLowerCase();
        var kind = GB_LABELS[key];
        super(kind ? 'utf-8' : label, options);
        if (!kind) return;
        var fatal = !!(options && options.fatal);
        var pending = new Uint8Array(0);
        Object.defineProperties(this, {
          encoding: { value: kind === 2 ? 'gb18030' : 'gbk' },
          decode: {
            value: function (input, opts) {
              var bytes = input === undefined ? new Uint8Array(0)
                : ArrayBuffer.isView(input) ? new Uint8Array(input.buffer, input.byteOffset, input.byteLength)
                  : new Uint8Array(input);
              var stream = !!(opts && opts.stream);
              if (pending.length) {
                var joined = new Uint8Array(pending.length + bytes.length);
                joined.set(pending); joined.set(bytes, pending.length);
                bytes = joined;
              }
              var r = hostSend('rucgo.gb18030', [bytes, stream, fatal]);
              if (r === null || r === undefined) {
                pending = new Uint8Array(0);
                throw new TypeError('The encoded data was not valid for encoding ' + this.encoding);
              }
              pending = r[1] ? bytes.slice(bytes.length - r[1]) : new Uint8Array(0);
              return r[0];
            }
          }
        });
      }
    };
    global.TextDecoder = GbDecoder;
  }

  if (typeof global.Request === 'function') global.fetch = fetch;

  // DOMParser：网页在 Dart 那边解析（rucgo.dom），这里拿到的是只读节点。每个节点有个编号，
  // 查询时元素的标签和属性一起带回来，文字、innerHTML 等用到时才取。节点不互相强引用（父节点
  // 用编号找回），文档和它的节点都没人用了，就通知 Dart 那边释放。
  if (typeof global.sendMessage === 'function') (function () {
    var send = global.sendMessage;
    function call(args) {
      var r = send('rucgo.dom', args);
      if (r !== null && typeof r === 'object' && !Array.isArray(r) && r.e) {
        if (r.e === 'SyntaxError' && typeof global.DOMException === 'function') throw new global.DOMException(r.m, 'SyntaxError');
        if (r.e === 'RangeError') throw new RangeError(r.m);
        throw new TypeError(r.m);
      }
      return r;
    }
    var registry = typeof FinalizationRegistry === 'function'
      ? new FinalizationRegistry(function (id) { try { send('rucgo.dom', ['free', id]); } catch (e) { } })
      : null;
    var hasWeakRef = typeof WeakRef === 'function';
    // 解析过的文档：[编号, WeakRef(core)]。core 没人引用了，就通知 Dart 那边释放。QuickJS 只在
    // 回收时才清掉 WeakRef，所以超了上限时请 Dart 那边先回收一次（gc），再清点。
    var live = [];
    function sweep(collect) {
      if (collect) send('rucgo.dom', ['gc']);
      var freed = false;
      live = live.filter(function (entry) {
        if (entry[1].deref()) return true;
        send('rucgo.dom', ['free', entry[0]]);
        freed = true;
        return false;
      });
      return freed;
    }

    function Core(id) { this.id = id; this.refs = new Map(); }
    Core.prototype.wrap = function (rec) {
      if (rec === null || rec === undefined) return null;
      var ref = this.refs.get(rec[0]);
      var hit = ref && (hasWeakRef ? ref.deref() : ref);
      if (hit) return hit;
      var node = makeNode(this, rec);
      this.refs.set(rec[0], hasWeakRef ? new WeakRef(node) : node);
      return node;
    };
    Core.prototype.list = function (recs) {
      var out = [];
      for (var i = 0; i < recs.length; i++) out.push(this.wrap(recs[i]));
      return nodeList(out);
    };

    var K = { core: Symbol('core'), id: Symbol('id'), kids: Symbol('kids'), up: Symbol('up'), text: Symbol('text'),
      attrs: Symbol('attrs'), tag: Symbol('tag'), local: Symbol('local'), data: Symbol('data') };

    function nodeList(arr) {
      Object.defineProperty(arr, 'item', { value: function (i) { return this[i] === undefined ? null : this[i]; } });
      return arr;
    }
    function readOnly() { throw new TypeError('迷你应用里解析出来的网页是只读的，不能修改'); }
    function cssIdent(s) {
      return String(s).replace(/[^a-zA-Z0-9_ -￿-]/g, function (c) { return '\\' + c.charCodeAt(0).toString(16) + ' '; })
        .replace(/^(-?)(\d)/, function (m, dash, d) { return dash + '\\3' + d + ' '; });
    }

    function makeNode(core, rec) {
      var n;
      switch (rec[1]) {
        case 1: n = Object.create(Element.prototype); n[K.tag] = rec[2]; n[K.local] = rec[3]; n[K.attrs] = rec[4];
          if (rec[5] !== null && rec[5] !== undefined) n[K.text] = rec[5];
          break;
        case 3: n = Object.create(Text.prototype); n[K.data] = rec[2]; break;
        case 8: n = Object.create(Comment.prototype); n[K.data] = rec[2]; break;
        case 9: n = Object.create(Document.prototype); break;
        case 10: n = Object.create(DocumentType.prototype); n[K.data] = rec[2]; break;
        default: n = Object.create(Node.prototype);
      }
      n[K.core] = core; n[K.id] = rec[0];
      return n;
    }

    function recOf(n) {
      return n.nodeType === 1 ? [n[K.id], 1, n[K.tag], n[K.local], n[K.attrs], n[K.text]] : [n[K.id], n.nodeType, n[K.data]];
    }
    function kids(n) {
      if (!n[K.kids]) {
        var list = n[K.core].list(call(['kids', n[K.id]]));
        var self = recOf(n);
        for (var i = 0; i < list.length; i++) if (list[i][K.up] === undefined) list[i][K.up] = self;
        n[K.kids] = list;
      }
      return n[K.kids];
    }
    function elementKids(n) { return nodeList(kids(n).filter(function (k) { return k.nodeType === 1; })); }
    function sibling(n, step, elementsOnly) {
      var p = n.parentNode;
      if (!p) return null;
      var list = kids(p);
      for (var i = list.indexOf(n) + step; i >= 0 && i < list.length; i += step) {
        if (!elementsOnly || list[i].nodeType === 1) return list[i];
      }
      return null;
    }
    function attr(n, name) {
      var a = n[K.attrs], want = String(name);
      if (n[K.tag] !== n[K.local]) want = want.toLowerCase();
      for (var i = 0; i < a.length; i += 2) if (a[i] === want) return a[i + 1];
      return null;
    }
    function query(n, selector, all) {
      var r = call(['q', n[K.id], String(selector), all]);
      return all ? n[K.core].list(r) : n[K.core].wrap(r);
    }

    class Node {
      constructor() { throw new TypeError('Illegal constructor'); }
      get nodeType() { return 0; }
      get nodeName() { return ''; }
      get nodeValue() { return null; }
      get textContent() { return null; }
      get ownerDocument() { return this.nodeType === 9 ? null : this[K.core].wrap([this[K.core].id, 9]); }
      get parentNode() {
        if (this.nodeType === 9) return null;
        var up = this[K.up];
        if (up === undefined) {
          var rec = call(['up', this[K.id]]);
          var p = this[K.core].wrap(rec);
          this[K.up] = rec ? rec : null;
          return p;
        }
        return this[K.core].wrap(up);
      }
      get parentElement() { var p = this.parentNode; return p && p.nodeType === 1 ? p : null; }
      get childNodes() { return kids(this); }
      get firstChild() { var k = kids(this); return k.length ? k[0] : null; }
      get lastChild() { var k = kids(this); return k.length ? k[k.length - 1] : null; }
      get previousSibling() { return sibling(this, -1, false); }
      get nextSibling() { return sibling(this, 1, false); }
      get isConnected() { return true; }
      hasChildNodes() { return kids(this).length > 0; }
      contains(other) {
        for (var p = other; p; p = p.parentNode) if (p === this) return true;
        return false;
      }
      appendChild() { readOnly(); }
      insertBefore() { readOnly(); }
      removeChild() { readOnly(); }
      replaceChild() { readOnly(); }
      cloneNode() { readOnly(); }
    }
    var NODE_TYPES = { ELEMENT_NODE: 1, ATTRIBUTE_NODE: 2, TEXT_NODE: 3, CDATA_SECTION_NODE: 4, PROCESSING_INSTRUCTION_NODE: 7,
      COMMENT_NODE: 8, DOCUMENT_NODE: 9, DOCUMENT_TYPE_NODE: 10, DOCUMENT_FRAGMENT_NODE: 11 };
    for (var key in NODE_TYPES) {
      Object.defineProperty(Node, key, { value: NODE_TYPES[key] });
      Object.defineProperty(Node.prototype, key, { value: NODE_TYPES[key] });
    }

    class CharacterData extends Node {
      get data() { return this[K.data]; }
      get length() { return this[K.data].length; }
      get nodeValue() { return this[K.data]; }
      get textContent() { return this[K.data]; }
      get previousElementSibling() { return sibling(this, -1, true); }
      get nextElementSibling() { return sibling(this, 1, true); }
      remove() { readOnly(); }
    }
    class Text extends CharacterData {
      get nodeType() { return 3; }
      get nodeName() { return '#text'; }
      get wholeText() { return this[K.data]; }
    }
    class Comment extends CharacterData {
      get nodeType() { return 8; }
      get nodeName() { return '#comment'; }
    }
    class DocumentType extends Node {
      get nodeType() { return 10; }
      get nodeName() { return this[K.data]; }
      get name() { return this[K.data]; }
    }

    // 查询、找子元素：元素和文档都有。
    var parentNodeMixin = {
      get children() { return elementKids(this); },
      get childElementCount() { return elementKids(this).length; },
      get firstElementChild() { var k = elementKids(this); return k.length ? k[0] : null; },
      get lastElementChild() { var k = elementKids(this); return k.length ? k[k.length - 1] : null; },
      querySelector: function (selector) { return query(this, selector, false); },
      querySelectorAll: function (selector) { return query(this, selector, true); },
      getElementsByTagName: function (name) {
        name = String(name);
        return name === '*' ? query(this, '*', true) : query(this, cssIdent(name.toLowerCase()), true);
      },
      getElementsByClassName: function (names) {
        var parts = String(names).split(/[ \t\n\f\r]+/).filter(Boolean);
        if (!parts.length) return nodeList([]);
        return query(this, parts.map(function (c) { return '.' + cssIdent(c); }).join(''), true);
      },
      append: readOnly, prepend: readOnly, replaceChildren: readOnly
    };

    class Element extends Node {
      get nodeType() { return 1; }
      get nodeName() { return this[K.tag]; }
      get tagName() { return this[K.tag]; }
      get localName() { return this[K.local]; }
      get id() { return attr(this, 'id') || ''; }
      get className() { return attr(this, 'class') || ''; }
      get classList() {
        var tokens = this.className.split(/[ \t\n\f\r]+/).filter(Boolean);
        var seen = [];
        tokens.forEach(function (t) { if (seen.indexOf(t) < 0) seen.push(t); });
        var value = this.className;
        Object.defineProperties(seen, {
          value: { value: value },
          contains: { value: function (t) { return this.indexOf(String(t)) >= 0; } },
          item: { value: function (i) { return this[i] === undefined ? null : this[i]; } },
          toString: { value: function () { return value; } },
          add: { value: readOnly }, remove: { value: readOnly }, toggle: { value: readOnly }, replace: { value: readOnly }
        });
        return seen;
      }
      get attributes() {
        var a = this[K.attrs], out = [];
        for (var i = 0; i < a.length; i += 2) out.push({ name: a[i], localName: a[i], value: a[i + 1] });
        return nodeList(out);
      }
      getAttribute(name) { return attr(this, name); }
      hasAttribute(name) { return attr(this, name) !== null; }
      getAttributeNames() { var a = this[K.attrs], out = []; for (var i = 0; i < a.length; i += 2) out.push(a[i]); return out; }
      hasAttributes() { return this[K.attrs].length > 0; }
      get dataset() {
        var a = this[K.attrs], out = {};
        for (var i = 0; i < a.length; i += 2) {
          if (a[i].indexOf('data-') !== 0) continue;
          out[a[i].slice(5).replace(/-([a-z])/g, function (m, c) { return c.toUpperCase(); })] = a[i + 1];
        }
        return out;
      }
      get textContent() {
        if (this[K.text] === undefined) this[K.text] = call(['text', this[K.id]]);
        return this[K.text];
      }
      get innerText() { return call(['itext', this[K.id]]); }
      get outerText() { return this.innerText; }
      get innerHTML() { return call(['html', this[K.id], false]); }
      get outerHTML() { return call(['html', this[K.id], true]); }
      get previousElementSibling() { return sibling(this, -1, true); }
      get nextElementSibling() { return sibling(this, 1, true); }
      matches(selector) { return call(['m', this[K.id], String(selector)]); }
      webkitMatchesSelector(selector) { return this.matches(selector); }
      closest(selector) { return this[K.core].wrap(call(['closest', this[K.id], String(selector)])); }

      // 常用的元素属性：没有就是空串，和浏览器一样。链接不按网页地址补全，要补全用
      // new URL(a.getAttribute('href'), res.url)。
      get href() { return attr(this, 'href') || ''; }
      get src() { return attr(this, 'src') || ''; }
      get action() { return attr(this, 'action') || ''; }
      get method() { return (attr(this, 'method') || 'get').toLowerCase(); }
      get name() { return attr(this, 'name') || ''; }
      get title() { return attr(this, 'title') || ''; }
      get alt() { return attr(this, 'alt') || ''; }
      get type() {
        var t = attr(this, 'type');
        if (this[K.local] === 'input') return t ? t.toLowerCase() : 'text';
        if (this[K.local] === 'button') return t ? t.toLowerCase() : 'submit';
        if (this[K.local] === 'select') return attr(this, 'multiple') !== null ? 'select-multiple' : 'select-one';
        return t || '';
      }
      get value() { return call(['value', this[K.id]]); }
      get defaultValue() { return this.value; }
      get checked() {
        var t = this.type;
        return this[K.local] === 'input' && (t === 'checkbox' || t === 'radio') && attr(this, 'checked') !== null;
      }
      get selected() { return this[K.local] === 'option' && this.matches(':checked'); }
      get disabled() { return this.matches(':disabled'); }
      get text() { return this.textContent; }
      get options() { return this.querySelectorAll(':scope > option, :scope > optgroup > option'); }
      get selectedOptions() { return this.querySelectorAll(':scope > option:checked, :scope > optgroup > option:checked'); }
      get selectedIndex() {
        var opts = this.options;
        for (var i = 0; i < opts.length; i++) if (opts[i].selected) return i;
        return -1;
      }
      get rows() {
        if (this[K.local] === 'table') {
          return this.querySelectorAll(':scope > thead > tr, :scope > tbody > tr, :scope > tr, :scope > tfoot > tr');
        }
        return this.querySelectorAll(':scope > tr');
      }
      get cells() { return this.querySelectorAll(':scope > td, :scope > th'); }
      get tHead() { return this.querySelector(':scope > thead'); }
      get tFoot() { return this.querySelector(':scope > tfoot'); }
      get tBodies() { return this.querySelectorAll(':scope > tbody'); }
      get caption() { return this.querySelector(':scope > caption'); }

      setAttribute() { readOnly(); }
      removeAttribute() { readOnly(); }
      toggleAttribute() { readOnly(); }
      remove() { readOnly(); }
      before() { readOnly(); }
      after() { readOnly(); }
      replaceWith() { readOnly(); }
      insertAdjacentHTML() { readOnly(); }
    }

    class Document extends Node {
      get nodeType() { return 9; }
      get nodeName() { return '#document'; }
      get documentElement() { return this.firstElementChild; }
      get doctype() { return kids(this).find(function (k) { return k.nodeType === 10; }) || null; }
      get head() { return this.querySelector(':root > head'); }
      get body() { return this.querySelector(':root > body'); }
      get title() {
        var t = this.querySelector('title');
        return t ? t.textContent.replace(/[ \t\n\f\r]+/g, ' ').trim() : '';
      }
      get contentType() { return 'text/html'; }
      get characterSet() { return 'UTF-8'; }
      get URL() { return 'about:blank'; }
      get documentURI() { return 'about:blank'; }
      getElementById(id) { return this[K.core].wrap(call(['byId', this[K.id], String(id)])); }
      createElement() { readOnly(); }
      createTextNode() { readOnly(); }
    }
    [Element.prototype, Document.prototype].forEach(function (proto) {
      Object.getOwnPropertyNames(parentNodeMixin).forEach(function (k) {
        Object.defineProperty(proto, k, Object.getOwnPropertyDescriptor(parentNodeMixin, k));
      });
    });

    class DOMParser {
      parseFromString(string, type) {
        if (arguments.length < 2) throw new TypeError("Failed to execute 'parseFromString' on 'DOMParser': 2 arguments required.");
        type = String(type);
        if (type !== 'text/html') {
          if (['text/xml', 'application/xml', 'application/xhtml+xml', 'image/svg+xml'].indexOf(type) >= 0) {
            throw new TypeError('迷你应用里的 DOMParser 只能解析 text/html');
          }
          throw new TypeError("Failed to execute 'parseFromString' on 'DOMParser': The provided value '" + type + "' is not a valid enum value of type DOMParserSupportedType.");
        }
        string = String(string);
        sweep(false);
        var rec;
        try {
          rec = call(['parse', string]);
        } catch (e) {
          // 留着的网页超了上限：先回收一次，把没人用的文档放掉再试。
          if (!(e instanceof RangeError) || !sweep(true)) throw e;
          rec = call(['parse', string]);
        }
        var core = new Core(rec[0]);
        if (registry) registry.register(core, rec[0]);
        if (hasWeakRef) live.push([rec[0], new WeakRef(core)]);
        return core.wrap(rec);
      }
    }

    // new FormData(form)：表单提交时会带上的字段（含隐藏字段），照浏览器的规则在 Dart 那边算。
    if (typeof global.FormData === 'function') {
      var BaseFormData = global.FormData;
      global.FormData = class FormData extends BaseFormData {
        constructor(form, submitter) {
          super();
          if (form === undefined || form === null) return;
          if (!(form instanceof Element) || form.localName !== 'form') {
            throw new TypeError("Failed to construct 'FormData': parameter 1 is not of type 'HTMLFormElement'.");
          }
          var entries = call(['form', form[K.id]]);
          for (var i = 0; i < entries.length; i++) this.append(entries[i][0], entries[i][1]);
          if (submitter && submitter.name) this.append(submitter.name, submitter.value);
        }
      };
    }

    global.DOMParser = DOMParser;
    global.Node = Node;
    global.CharacterData = CharacterData;
    global.Text = Text;
    global.Comment = Comment;
    global.DocumentType = DocumentType;
    global.Element = Element;
    global.HTMLElement = Element;
    global.Document = Document;
  })();

  global.console = {
    log: function () { logs.push(['log', Array.prototype.join.call(arguments, ' ')]); },
    warn: function () { logs.push(['warn', Array.prototype.join.call(arguments, ' ')]); },
    error: function () { logs.push(['error', Array.prototype.join.call(arguments, ' ')]); }
  };

  global.h = h;
  global.Fragment = Fragment;
  // JSX 编译成 __h：应用里叫 h 的变量（磁贴的 ({ w, h })）挡不住它。
  global.__h = h;
  global.__Fragment = Fragment;
  global.VirtualList = VirtualList;
  global.rucgo = {
    call: call,
    onNotificationAction: onNotificationAction,
    afterStep: function (fn) { afterHooks.push(fn); },
    onWake: function (fn) { wakeListeners.push(fn); },
    reactive: reactive,
    observe: observe,
    state: state,
    computed: computed,
    resource: resource,
    effect: effect,
    keep: keep,
    site: siteOf,
    propsOf: propsOf,
    open: open,
    page: function (name, C) { pages[name] = C; },
    // 接下来 open、confirm 这些落在哪一处；那处没有在显示就照旧。
    at: function (name) { var r = roots[name]; if (r && r.inst) here = r; },
    sheet: sheet,
    back: back,
    close: close,
    dialog: dialog,
    toast: toast,
    // 有组件在等数据（还没画全）。
    suspended: function () { return suspended.size > 0; }
  };
})(globalThis);
