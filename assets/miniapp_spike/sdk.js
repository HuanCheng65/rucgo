// 迷你应用技术验证用的最小运行时。真正的 SDK 由 JSX 编译成 h() 调用，这里直接手写 h()。
//
// 宿主只调两个函数：__mount(name) 与 __dispatch(version, id, valueJson)，都返回界面树的
// JSON 文本；没有变化时返回空字符串。事件处理函数在序列化时换成 {"$h": 编号}，编号每次
// 渲染重排，带上渲染版本号，旧版本的事件直接丢掉。
var __apps = {};
var __app = null;
var __state = null;
var __dirty = false;
var __handlers = [];
var __version = 0;

function defineApp(name, def) { __apps[name] = def; }

function h(type, props) {
  var children = [];
  for (var i = 2; i < arguments.length; i++) __flat(arguments[i], children);
  var node = { t: type };
  if (props) node.p = props;
  if (children.length) node.c = children;
  return node;
}

function __flat(x, out) {
  if (x === null || x === undefined || x === false || x === true) return;
  if (Array.isArray(x)) { for (var i = 0; i < x.length; i++) __flat(x[i], out); return; }
  if (typeof x === 'string' || typeof x === 'number') { out.push({ t: 'Text', p: { text: String(x) } }); return; }
  out.push(x);
}

function setState(patch) {
  var next = typeof patch === 'function' ? patch(__state) : patch;
  for (var k in next) __state[k] = next[k];
  __dirty = true;
}

function __render() {
  __handlers = [];
  __version++;
  var tree = __app.render(__state);
  return JSON.stringify({ v: __version, tree: tree }, function (k, v) {
    if (typeof v === 'function') { __handlers.push(v); return { $h: __handlers.length - 1 }; }
    return v;
  });
}

function __mount(name) {
  __app = __apps[name];
  __state = __app.init();
  return __render();
}

function __dispatch(version, id, valueJson) {
  if (version !== __version) return '';
  var fn = __handlers[id];
  if (!fn) return '';
  __dirty = false;
  fn(valueJson === undefined ? undefined : JSON.parse(valueJson));
  return __dirty ? __render() : '';
}
