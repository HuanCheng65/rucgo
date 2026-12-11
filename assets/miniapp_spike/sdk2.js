// 第二轮：组件只在自己的状态或参数变了时重算，交回补丁。
//
// 应用由函数组件组成（JSX 编译后就是 h(组件, 参数)），状态用 useState。每个组件实例有个
// 固定编号，它画出来的最外层节点就用这个编号，所以父组件不用跟着重算也能指向它。
// 宿主节点（Page、Row 这些）序列化成平铺的 {i, t, p, c:[子编号]}；一次更新只交回重算过的
// 组件画出的节点，以及不再用到的编号。事件处理函数在建节点时就登记，编号跟着节点走。
var __nextId = 1;
var __handlers = {};
var __out = null;     // 本次要交回的节点
var __drop = null;    // 本次作废的编号
var __dirty = [];
var __root = null;
var __current = null; // 正在渲染的组件实例
var __apps = {};

function defineApp(name, comp) { __apps[name] = comp; }

function h(type, props) {
  if (arguments.length <= 2) return { type: type, props: props || {}, children: [] };
  var children = [];
  for (var i = 2; i < arguments.length; i++) __flat(arguments[i], children);
  return { type: type, props: props || {}, children: children };
}

function __flat(x, out) {
  if (x === null || x === undefined || x === false || x === true) return;
  if (Array.isArray(x)) { for (var i = 0; i < x.length; i++) __flat(x[i], out); return; }
  if (typeof x === 'string' || typeof x === 'number') { out.push(h('Text', { text: String(x) })); return; }
  out.push(x);
}

function useState(initial) {
  var inst = __current, idx = inst.hookIndex++;
  if (idx >= inst.hooks.length) inst.hooks.push(typeof initial === 'function' ? initial() : initial);
  return [inst.hooks[idx], function (next) {
    var v = typeof next === 'function' ? next(inst.hooks[idx]) : next;
    if (v === inst.hooks[idx]) return;
    inst.hooks[idx] = v;
    if (!inst.dirty && inst.alive) { inst.dirty = true; __dirty.push(inst); }
  }];
}

function __shallowEqual(a, b) {
  for (var k in a) if (k !== 'children' && a[k] !== b[k]) return false;
  for (var k2 in b) if (k2 !== 'children' && !(k2 in a)) return false;
  var ca = a.children, cb = b.children;
  if (ca === cb) return true;
  if (!ca || !cb || ca.length !== cb.length) return false;
  for (var i = 0; i < ca.length; i++) if (ca[i] !== cb[i]) return false;
  return true;
}

function __newInst(type, props, depth) {
  return { id: __nextId++, type: type, props: props, hooks: [], hookIndex: 0, depth: depth,
    kids: {}, ownedNodes: [], ownedHandlers: [], rootId: 0, dirty: false, alive: true };
}

// 渲染一个组件实例：算出它的元素树，转成宿主节点（子组件能复用的就复用）。
function __renderInst(inst) {
  inst.dirty = false;
  for (var i = 0; i < inst.ownedNodes.length; i++) if (inst.ownedNodes[i] !== inst.id) __drop.push(inst.ownedNodes[i]);
  for (var j = 0; j < inst.ownedHandlers.length; j++) delete __handlers[inst.ownedHandlers[j]];
  inst.ownedNodes = [];
  inst.ownedHandlers = [];
  var oldKids = inst.kids;
  inst.kids = {};
  var prev = __current;
  __current = inst;
  inst.hookIndex = 0;
  var props = Object.assign({}, inst.props);
  var el = inst.type(props);
  __current = prev;
  inst.rootId = __emit(inst, el, oldKids, 'r', true);
  for (var k in oldKids) if (!inst.kids[k]) __unmount(oldKids[k]);
}

// 把元素转成宿主节点，返回节点编号。
function __emit(inst, el, oldKids, path, isRoot) {
  if (typeof el.type === 'function') {
    // 带 key 的按 key 认（同一个组件里 key 不能重），不带的按位置认。
    var key = el.props.key !== undefined ? 'k' + el.props.key : path + ':' + (el.type.name || 'c');
    var props = el.children.length ? Object.assign({}, el.props, { children: el.children }) : el.props;
    var kid = oldKids[key];
    if (kid && kid.type === el.type) {
      if (kid.dirty || !__shallowEqual(kid.props, props)) { kid.props = props; __renderInst(kid); }
      else { delete oldKids[key]; }
    } else {
      kid = __newInst(el.type, props, inst.depth + 1);
      __renderInst(kid);
    }
    if (oldKids[key] === kid) delete oldKids[key];
    inst.kids[key] = kid;
    return kid.rootId;
  }
  var id = isRoot ? inst.id : __nextId++;
  inst.ownedNodes.push(id);
  var p = {};
  for (var name in el.props) {
    var v = el.props[name];
    if (typeof v === 'function') {
      var hid = __nextId++;
      __handlers[hid] = v;
      inst.ownedHandlers.push(hid);
      p[name] = { $h: hid };
    } else p[name] = v;
  }
  var c = [];
  for (var i = 0; i < el.children.length; i++) {
    var child = el.children[i];
    var ck = child.props.key !== undefined ? 'k' + child.props.key : String(i);
    c.push(__emit(inst, child, oldKids, path + '/' + ck, false));
  }
  var node = { i: id, t: el.type, p: p };
  if (c.length) node.c = c;
  __out.push(node);
  return id;
}

function __unmount(inst) {
  inst.alive = false;
  for (var i = 0; i < inst.ownedNodes.length; i++) __drop.push(inst.ownedNodes[i]);
  for (var j = 0; j < inst.ownedHandlers.length; j++) delete __handlers[inst.ownedHandlers[j]];
  for (var k in inst.kids) __unmount(inst.kids[k]);
}

// 内置的长列表：只渲染屏幕附近的一段（100 行）。宿主建到这一段边上时发 onRange，
// 这里把这一段挪到以它为中心。行用 renderItem 画，行组件参数没变就不重算。
function VirtualList(props) {
  var start = useState(0);
  var items = props.items, size = 100;
  var from = Math.max(0, Math.min(start[0], items.length - size));
  var to = Math.min(items.length, from + size);
  var rows = [];
  for (var i = from; i < to; i++) rows.push(props.renderItem(items[i], i));
  return h('VList', { count: items.length, from: from,
    onRange: function (i) { start[1](Math.max(0, i - 50)); } }, rows);
}

function __flush() {
  var s = JSON.stringify({ root: __root.rootId, nodes: __out, drop: __drop });
  __out = null; __drop = null;
  return s;
}

function __mount(name) {
  __out = []; __drop = [];
  __root = __newInst(__apps[name], {}, 0);
  __renderInst(__root);
  return __flush();
}

function __dispatch(_version, id, valueJson) {
  var fn = __handlers[id];
  if (!fn) return '';
  fn(valueJson === undefined ? undefined : JSON.parse(valueJson));
  if (!__dirty.length) return '';
  __out = []; __drop = [];
  var list = __dirty.sort(function (a, b) { return a.depth - b.depth; });
  __dirty = [];
  for (var i = 0; i < list.length; i++) if (list[i].dirty && list[i].alive) __renderInst(list[i]);
  return __flush();
}
