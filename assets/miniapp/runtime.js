// RUCGo 迷你应用的 JS 运行时。跑在 QuickJS 里（后台 isolate），宿主只通过下面几个
// 以 __ 开头的函数与它说话，每个都返回一段 JSON 文本，交代这一步之后要做的事：
//   {patch: {root, nodes, drop} | null, calls: [[编号, 能力名, 参数]], logs: [...], error}
//
// 界面：应用由函数组件组成（JSX 编译成 h()），状态用 useState。组件只在自己的状态或
// 参数变了时重算；每个组件实例有固定编号，它画出的最外层宿主节点就用这个编号，所以
// 父组件不重算也指得到它。宿主节点平铺成 {i, t, p, c:[子编号]} 交回去，一次只交重算
// 过的部分（技术验证第二轮的做法，见 docs 或迷你应用说明）。
//
// 能力：rucgo.call(名字, 参数) 返回 Promise。调用先记在发件箱里，这一步结束时一起交给
// 宿主；宿主办完调 __resolve，Promise 在那时兑现。
(function (global) {
  'use strict';

  var nextId = 1;
  var handlers = {};
  var out = null, drop = null;
  var dirty = [];
  var root = null, rootComp = null;
  var current = null;
  var effects = [];
  var outbox = [], logs = [];
  var pending = {};
  var nextCall = 1;
  var fatal = null;
  var afterHooks = [];
  var suspended = new Set();

  // ---- 元素 ----

  function h(type, props) {
    if (global.__uiProps) checkProps(type, props);
    var children = [];
    for (var i = 2; i < arguments.length; i++) flat(arguments[i], children);
    return { type: type, props: props || {}, children: children };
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

  function isRecord(v) { return v !== null && typeof v === 'object' && !Array.isArray(v); }

  function describe(spec) {
    if (spec.enum) return '「' + spec.enum.slice(0, 6).join('、') + (spec.enum.length > 6 ? ' 等' : '') + '」之一';
    if (spec.list) return '列表';
    if (spec.obj) return '对象 {' + Object.keys(spec.obj).join(', ') + '}';
    if (spec.or) return spec.or.map(describe).join('或');
    return { string: '文字', number: '数字', boolean: 'true/false', fn: '函数', object: '对象' }[spec.t] || '其他值';
  }

  function show(v) {
    if (typeof v === 'string') return '文字 ' + JSON.stringify(v.length > 20 ? v.slice(0, 20) + '…' : v);
    if (typeof v === 'number') return '数字 ' + v;
    if (typeof v === 'boolean') return String(v);
    if (typeof v === 'function') return '函数';
    if (Array.isArray(v)) return '列表';
    if (v && typeof v === 'object') return '对象';
    return String(v);
  }

  function flat(x, into) {
    if (x === null || x === undefined || x === false || x === true) return;
    if (Array.isArray(x)) { for (var i = 0; i < x.length; i++) flat(x[i], into); return; }
    if (typeof x === 'string' || typeof x === 'number') { into.push(h('Text', { text: String(x) })); return; }
    into.push(x);
  }

  // ---- hooks ----

  function hook(init) {
    var inst = current;
    if (!inst) throw new Error('hook 只能在组件里调用');
    var i = inst.hookIndex++;
    if (i >= inst.hooks.length) inst.hooks.push(init());
    return [inst, i];
  }

  function markDirty(inst) {
    if (!inst.dirty && inst.alive) { inst.dirty = true; dirty.push(inst); }
  }

  function useState(initial) {
    var r = hook(function () { return { v: typeof initial === 'function' ? initial() : initial }; });
    var inst = r[0], slot = inst.hooks[r[1]];
    if (!slot.set) {
      slot.set = function (next) {
        var v = typeof next === 'function' ? next(slot.v) : next;
        if (v === slot.v) return;
        slot.v = v;
        markDirty(inst);
      };
    }
    return [slot.v, slot.set];
  }

  function depsChanged(a, b) {
    if (!a || !b || a.length !== b.length) return true;
    for (var i = 0; i < a.length; i++) if (a[i] !== b[i]) return true;
    return false;
  }

  function useMemo(fn, deps) {
    var r = hook(function () { return { deps: null, v: undefined }; });
    var slot = r[0].hooks[r[1]];
    if (depsChanged(slot.deps, deps)) { slot.v = fn(); slot.deps = deps; }
    return slot.v;
  }

  function useCallback(fn, deps) { return useMemo(function () { return fn; }, deps); }

  function useRef(initial) {
    var r = hook(function () { return { current: initial }; });
    return r[0].hooks[r[1]];
  }

  // 渲染完、补丁交出去之前执行；deps 不变不重跑。返回的函数在下次重跑前或卸载时调用。
  function useEffect(fn, deps) {
    var r = hook(function () { return { deps: null, cleanup: null }; });
    var slot = r[0].hooks[r[1]];
    if (depsChanged(slot.deps, deps)) {
      slot.deps = deps;
      effects.push(function () {
        if (typeof slot.cleanup === 'function') slot.cleanup();
        slot.cleanup = fn();
      });
    }
  }

  // ---- 渲染 ----

  function shallowEqual(a, b) {
    for (var k in a) if (k !== 'children' && a[k] !== b[k]) return false;
    for (var k2 in b) if (k2 !== 'children' && !(k2 in a)) return false;
    var ca = a.children, cb = b.children;
    if (ca === cb) return true;
    if (!ca || !cb || ca.length !== cb.length) return false;
    for (var i = 0; i < ca.length; i++) if (ca[i] !== cb[i]) return false;
    return true;
  }

  function newInst(type, props, depth, parent) {
    return { id: nextId++, type: type, props: props, hooks: [], hookIndex: 0, depth: depth, parent: parent || null,
      kids: {}, nodes: [], handlers: [], rootId: 0, dirty: false, alive: true };
  }

  function renderInst(inst) {
    inst.dirty = false;
    var oldRoot = inst.rootId;
    var hadOwn = inst.nodes.indexOf(inst.id) >= 0;
    for (var i = 0; i < inst.nodes.length; i++) if (inst.nodes[i] !== inst.id) drop.push(inst.nodes[i]);
    for (var j = 0; j < inst.handlers.length; j++) delete handlers[inst.handlers[j]];
    inst.nodes = [];
    inst.handlers = [];
    var oldKids = inst.kids;
    inst.kids = {};
    var prev = current;
    current = inst;
    inst.hookIndex = 0;
    var el;
    suspended.delete(inst);
    try {
      el = inst.type(inst.props);
    } catch (e) {
      // 组件要的数据还没到（比如 useStored 在读存储）：抛出的是 Promise。先画空，到了再重画。
      if (!e || typeof e.then !== 'function') throw e;
      e.then(function () { markDirty(inst); }, function () { markDirty(inst); });
      suspended.add(inst);
      el = null;
    } finally { current = prev; }
    var list = [];
    flat(el, list);
    // 什么都不画的组件（如 Notification）交一个 Empty，宿主不占位置。
    if (list.length === 0) list = [h('Empty')];
    // 交回多个节点（Fragment）的组件包一层 Group，宿主把它的孩子摊进父节点，像没有这层一样。
    else if (list.length !== 1) list = [h('Group', {}, list)];
    inst.rootId = emit(inst, list[0], oldKids, 'r', true);
    for (var k in oldKids) unmount(oldKids[k]);
    // 自己的编号这回没画出来（最外层换成了别的组件）：丢掉旧的那个节点。
    if (hadOwn && inst.nodes.indexOf(inst.id) < 0) drop.push(inst.id);
    // 最外层节点换了编号（比如挂起时画的 Empty 换成了别的组件）：父组件要重新指过来。
    if (oldRoot && oldRoot !== inst.rootId && inst.parent) markDirty(inst.parent);
  }

  function emit(inst, el, oldKids, path, isRoot) {
    if (typeof el.type === 'function') {
      var key = el.props.key !== undefined ? 'k' + el.props.key : path + ':' + (el.type.name || 'c');
      var props = el.children.length ? Object.assign({}, el.props, { children: el.children }) : el.props;
      var kid = oldKids[key];
      if (kid && kid.type === el.type) {
        delete oldKids[key];
        if (kid.dirty || !shallowEqual(kid.props, props)) { kid.props = props; renderInst(kid); }
      } else {
        kid = newInst(el.type, props, inst.depth + 1, inst);
        renderInst(kid);
      }
      inst.kids[key] = kid;
      return kid.rootId;
    }
    var id = isRoot ? inst.id : nextId++;
    inst.nodes.push(id);
    var p = {};
    for (var name in el.props) {
      var v = el.props[name];
      if (v !== undefined && name !== 'children') p[name] = wire(inst, v);
    }
    var c = [];
    for (var i = 0; i < el.children.length; i++) {
      var child = el.children[i];
      var ck = child.props.key !== undefined ? 'k' + child.props.key : String(i);
      c.push(emit(inst, child, oldKids, path + '/' + ck, false));
    }
    var node = { i: id, t: el.type, p: p };
    if (c.length) node.c = c;
    out.push(node);
    return id;
  }

  // 参数里的函数（包括数组、对象里的，如菜单项的 onPress）换成 {$h: 编号}。
  function wire(inst, v) {
    if (typeof v === 'function') {
      var hid = nextId++;
      handlers[hid] = v;
      inst.handlers.push(hid);
      return { $h: hid };
    }
    if (Array.isArray(v)) {
      var a = null;
      for (var i = 0; i < v.length; i++) {
        var w = wire(inst, v[i]);
        if (w !== v[i] && !a) a = v.slice(0, i);
        if (a) a.push(w);
      }
      return a || v;
    }
    if (v && typeof v === 'object' && Object.getPrototypeOf(v) === Object.prototype) {
      var o = null;
      for (var k in v) {
        var x = wire(inst, v[k]);
        if (x !== v[k]) { if (!o) o = Object.assign({}, v); o[k] = x; }
      }
      return o || v;
    }
    return v;
  }

  function unmount(inst) {
    inst.alive = false;
    suspended.delete(inst);
    for (var i = 0; i < inst.nodes.length; i++) drop.push(inst.nodes[i]);
    for (var j = 0; j < inst.handlers.length; j++) delete handlers[inst.handlers[j]];
    for (var h2 = 0; h2 < inst.hooks.length; h2++) {
      var slot = inst.hooks[h2];
      if (slot && typeof slot.cleanup === 'function') { try { slot.cleanup(); } catch (e) { report(e); } }
    }
    for (var k in inst.kids) unmount(inst.kids[k]);
  }

  // 内置长列表：只渲染屏幕附近 100 行。宿主建到这段边上时发 onRange，这段挪到以它为中心。
  function VirtualList(props) {
    var s = useState(0);
    var items = props.items, size = 100;
    var from = Math.max(0, Math.min(s[0], items.length - size));
    var to = Math.min(items.length, from + size);
    var rows = [];
    for (var i = from; i < to; i++) rows.push(props.renderItem(items[i], i));
    return h('VList', { count: items.length, from: from,
      onRange: function (i) { s[1](Math.max(0, i - 50)); } }, rows);
  }

  // ---- 响应式数据 ----
  // reactive(初始值, {gate, onChange}) 给一个深层响应式的对象/数组：直接改，读过它的组件和
  // 观察者（observe）自动重跑。gate 在读根时调用，返回 Promise 就表示还没准备好（比如还在读
  // 存储），组件就挂起。onChange 在每次改动后调用（SDK 用它安排写存储）。

  var proxyOf = new WeakMap(), rawOf = new WeakMap();
  var observer = null;

  function isPlain(v) {
    if (!v || typeof v !== 'object') return false;
    var p = Object.getPrototypeOf(v);
    return Array.isArray(v) || p === Object.prototype || p === null;
  }

  function track(st) {
    if (current) st.subs.add(current);
    if (observer) st.subs.add(observer);
  }

  function trigger(st) {
    st.subs.forEach(function (s) {
      if (typeof s.invalidate === 'function') s.invalidate();
      else if (s.alive) markDirty(s);
      else st.subs.delete(s);
    });
    if (st.onChange) st.onChange();
  }

  function wrap(st, target, isRoot) {
    var hit = proxyOf.get(target);
    if (hit) return hit;
    var p = new Proxy(target, {
      get: function (t, k, r) {
        if (isRoot && st.gate) { var w = st.gate(); if (w) throw w; }
        track(st);
        var v = Reflect.get(t, k, r);
        return isPlain(v) ? wrap(st, v, false) : v;
      },
      has: function (t, k) { track(st); return Reflect.has(t, k); },
      ownKeys: function (t) { track(st); return Reflect.ownKeys(t); },
      set: function (t, k, v) {
        var raw = rawOf.get(v) || v;
        if (t[k] === raw && k !== 'length') return true;
        t[k] = raw;
        trigger(st);
        return true;
      },
      deleteProperty: function (t, k) {
        if (!(k in t)) return true;
        delete t[k];
        trigger(st);
        return true;
      }
    });
    proxyOf.set(target, p);
    rawOf.set(p, target);
    return p;
  }

  function reactive(initial, opts) {
    var st = { subs: new Set(), gate: opts && opts.gate, onChange: opts && opts.onChange };
    var proxy = wrap(st, initial, true);
    return {
      proxy: proxy,
      raw: initial,
      // 整体换内容（读完存储时），对象身份不变。
      replace: function (v) {
        if (Array.isArray(initial)) { initial.length = 0; Array.prototype.push.apply(initial, v); }
        else { for (var k in initial) delete initial[k]; Object.assign(initial, v); }
        st.subs.forEach(function (s) { if (typeof s.invalidate === 'function') s.invalidate(); else if (s.alive) markDirty(s); });
      }
    };
  }

  // 跑 fn，记下它读了哪些响应式数据；那些数据一改就调 onInvalidate。fn 里读到没准备好的数据
  // 会抛 Promise，由调用方处理。
  function observe(fn, onInvalidate) {
    var obs = { invalidate: function () { if (obs.live) { obs.live = false; onInvalidate(); } }, live: true };
    var prev = observer, prevCur = current;
    observer = obs; current = null;
    try { return fn(); } finally { observer = prev; current = prevCur; }
  }

  // ---- 页面栈 ----
  // 根组件画一个 Pages，第一个孩子是首页，后面是一层层压上去的页。open(组件, 参数) 压一层，
  // back() 退一层；用户在 App 里返回时宿主调 onBack(第几层)。
  var stack = [];

  function Pages() {
    return h('Pages', { onBack: function (index) { if (index > 0) { stack.length = index; markDirty(root); } } },
      stack.map(function (e) { return h(e.C, Object.assign({ key: 'page' + e.id }, e.props)); }));
  }

  function open(C, props) {
    if (typeof C !== 'function') throw new Error('open 要传页面组件');
    stack.push({ C: C, props: props || {}, id: nextId++ });
    if (root) markDirty(root);
  }

  function back() {
    if (stack.length > 1) { stack.pop(); markDirty(root); }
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

  function RucgoError(code, message) {
    var e = new Error(message || code);
    e.code = code;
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
    var result = { patch: out.length || drop.length ? { root: root ? root.rootId : 0, nodes: out, drop: drop } : null,
      calls: outbox, logs: logs };
    if (timerOps.length) result.timers = timerOps;
    if (fatal) result.error = fatal;
    out = null; drop = null; outbox = []; logs = []; fatal = null; timerOps = [];
    return JSON.stringify(result);
  }

  global.__mount = function () {
    return step(function () {
      var app = global.App;
      if (typeof app !== 'function') throw new Error('应用没有定义 App 组件');
      stack = [{ C: app, props: {}, id: nextId++ }];
      root = newInst(Pages, {}, 0);
      renderInst(root);
    });
  };

  global.__event = function (id, valueJson) {
    return step(function () {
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
    if (ok) p.resolve(v); else p.reject(RucgoError(v.code, v.message));
  };

  // 能力途中送来的一段。宿主调完这个会跑待办任务再 __settle 收尾（监听里常有 await）。
  global.__emit = function (id, json) {
    var p = pending[id];
    if (p && p.onEmit) { try { p.onEmit(JSON.parse(json)); } catch (e) { report(e); } }
  };

  global.__settle = function () { return step(function () {}); };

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
  global.useState = useState;
  global.useMemo = useMemo;
  global.useCallback = useCallback;
  global.useRef = useRef;
  global.useEffect = useEffect;
  global.VirtualList = VirtualList;
  global.rucgo = {
    call: call,
    onNotificationAction: onNotificationAction,
    afterStep: function (fn) { afterHooks.push(fn); },
    onWake: function (fn) { wakeListeners.push(fn); },
    reactive: reactive,
    observe: observe,
    open: open,
    back: back,
    // 有组件在等数据（还没画全）。
    suspended: function () { return suspended.size > 0; }
  };
})(globalThis);
