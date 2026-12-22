/* RUCGo: 插件调用时 Dart 与 JS 之间的数据传递。

   Dart 把一份 JSON 形状的数据写成一段连续的 32 位字（格式见下），整段拷进来一次；JS 拿到的
   对象是这段数据上的一层薄壳，读到哪个字段才造哪个值。交回去时没动过的对象只写一个编号，
   改过几个字段的写编号加这几个字段，Dart 那边用回原来那个对象。

   一个值占两个字（类别, 内容）：
     0 null  1 false  2 true  3 int32  4 double（内容=位置，两个字）
     5 latin1 串  6 utf16 串（内容=位置：[长度, 单元…]）
     7 对象，按形状（位置：[形状号, 对象编号, 值…]），只有 Dart → JS
     8 数组（位置：[个数, 值…]）
     9 对象，键写在里面（位置：[个数, (键, 值)…]，键也是一个串值）
     10 对象，键用编号（位置：[个数, (键号, 值)…]），只有 JS → Dart
     11 JSON 文本 latin1  12 JSON 文本 utf16（Date、类实例这类少见的对象），只有 JS → Dart
     16/17 传进来的第 0/1 份数据里的第几个对象，只有 JS → Dart
     18/19 第 0/1 份里的某个对象改了几个字段（位置：[对象编号, 个数, (键号, 值)…]），只有 JS → Dart
     20 没有这个字段（只在 18/19 里：原来有、改成了 undefined）
   整段的头两个字是根值。键号与形状号全进程共用，所以数据可以跨 isolate 用。 */
#include "ffi.h"
#include <deque>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>
#include <stdlib.h>
#include <string.h>

namespace
{

enum Tag : uint32_t
{
  T_NULL, T_FALSE, T_TRUE, T_INT, T_DOUBLE, T_STR8, T_STR16, T_SHAPED, T_LIST,
  T_DICT, T_KEYED, T_JSON8, T_JSON16,
  T_REF = 16,
  T_PATCH = 18,
  T_ABSENT = 20,
};

const uint32_t kMaxKeys = 8192;
const int kMaxDepth = 200;

/* 全进程的键与形状，只增不减，各引擎第一次用到时再取一份。 */
std::mutex g_lock;
std::deque<std::string> g_keys; /* deque：加新的不搬动旧的 */
std::unordered_map<std::string, uint32_t> g_key_ids;
std::vector<std::vector<uint32_t>> g_shapes;

int32_t intern_key(const char *s, size_t len)
{
  std::string k(s, len);
  std::lock_guard<std::mutex> hold(g_lock);
  auto it = g_key_ids.find(k);
  if (it != g_key_ids.end())
    return (int32_t)it->second;
  if (g_keys.size() >= kMaxKeys)
    return -1;
  uint32_t id = (uint32_t)g_keys.size();
  g_keys.push_back(k);
  g_key_ids.emplace(std::move(k), id);
  return (int32_t)id;
}

struct Shape
{
  std::vector<JSAtom> atoms;

  int find(JSAtom a) const
  {
    for (size_t i = 0; i < atoms.size(); i++)
      if (atoms[i] == a)
        return (int)i;
    return -1;
  }
};

struct Bridge;

/* 传进来的一份数据。壳对象和还没结束的调用都引用它。 */
struct View
{
  int refs;
  Bridge *bridge;
  uint32_t *data;
  /* 根对象读过哪些字段（形状最多 32 个键）；all：枚举过或问过没有的字段。 */
  bool live;
  bool all;
  uint32_t read;
};

void view_free(View *v)
{
  if (v && --v->refs == 0)
  {
    free(v->data);
    delete v;
  }
}

struct Node
{
  View *view;
  uint32_t off;
  uint32_t n;
  uint32_t changed; /* 改过哪些字段，新值就在 cells 里 */
  bool whole;       /* 删过字段、用过 defineProperty：全部内容已搬进 own */
  JSValue own;      /* 加上去的字段；whole 时是全部字段 */
  JSValue cells[1]; /* 造过的值，JS_UNINITIALIZED 表示还没造 */
};

struct Call
{
  View *views[2];
  uint32_t impure;
  bool tracked;
};

struct Message
{
  int32_t kind; /* 1 完成  2 出错  3 往里走 */
  uint32_t call;
  uint32_t *data;
  uint32_t words;
  uint32_t read, all, touched, pure;
};

struct Bridge
{
  JSContext *ctx;
  JSValue object_proto;
  JSValue run, next;
  JSAtom to_json, stack, length, proto;
  JSClassID plain_class, array_class;
  std::vector<Shape *> shapes;
  std::unordered_map<JSAtom, int32_t> key_of; /* 键在表里时留着它的原子 */
  std::unordered_map<uint32_t, Call> calls;
  std::vector<Message> outbox;
  View *input[2];
  uint32_t impure;
  /* 同步调用写结果的地方，反复用。 */
  uint32_t *out;
  size_t out_cap;
};

JSClassID g_node_class = 0;

Node *node_of(JSValueConst v) { return (Node *)JS_GetOpaque(v, g_node_class); }

const Shape *shape_of(Bridge *b, uint32_t id)
{
  if (id < b->shapes.size() && b->shapes[id])
    return b->shapes[id];
  std::vector<std::string> names;
  {
    std::lock_guard<std::mutex> hold(g_lock);
    if (id >= g_shapes.size())
      return NULL;
    for (uint32_t k : g_shapes[id])
      names.push_back(g_keys[k]);
  }
  Shape *s = new Shape();
  for (auto &k : names)
    s->atoms.push_back(JS_NewAtomLen(b->ctx, k.data(), k.size()));
  if (id >= b->shapes.size())
    b->shapes.resize(id + 1, NULL);
  b->shapes[id] = s;
  return s;
}

/* ---- Dart → JS ---- */

JSValue make(JSContext *ctx, View *v, uint32_t tag, uint32_t p);

JSValue make_string(JSContext *ctx, View *v, uint32_t tag, uint32_t p)
{
  const uint32_t *d = v->data + p;
  return tag == T_STR8 ? JS_NewStringLatin1(ctx, (const uint8_t *)(d + 1), (int)d[0])
                       : JS_NewStringUTF16(ctx, (const uint16_t *)(d + 1), (int)d[0]);
}

JSValue make_node(JSContext *ctx, View *v, uint32_t p)
{
  const Shape *s = shape_of(v->bridge, v->data[p]);
  if (!s)
    return JS_ThrowInternalError(ctx, "bad shape");
  uint32_t n = (uint32_t)s->atoms.size();
  Node *node = (Node *)js_malloc(ctx, sizeof(Node) + sizeof(JSValue) * n);
  if (!node)
    return JS_EXCEPTION;
  node->view = v;
  node->off = p;
  node->n = n;
  node->changed = 0;
  node->whole = false;
  node->own = JS_UNDEFINED;
  for (uint32_t i = 0; i < n; i++)
    node->cells[i] = JS_UNINITIALIZED;
  JSValue o = JS_NewObjectProtoClass(ctx, v->bridge->object_proto, g_node_class);
  if (JS_IsException(o))
  {
    js_free(ctx, node);
    return o;
  }
  v->refs++;
  JS_SetOpaque(o, node);
  return o;
}

JSValue make(JSContext *ctx, View *v, uint32_t tag, uint32_t p)
{
  const uint32_t *d = v->data;
  switch (tag)
  {
  case T_NULL: return JS_NULL;
  case T_FALSE: return JS_FALSE;
  case T_TRUE: return JS_TRUE;
  case T_INT: return JS_NewInt32(ctx, (int32_t)p);
  case T_DOUBLE:
  {
    double x;
    memcpy(&x, d + p, 8);
    return JS_NewFloat64(ctx, x);
  }
  case T_STR8:
  case T_STR16: return make_string(ctx, v, tag, p);
  case T_SHAPED: return make_node(ctx, v, p);
  case T_LIST:
  {
    JSValue a = JS_NewArray(ctx);
    if (JS_IsException(a))
      return a;
    uint32_t n = d[p];
    for (uint32_t i = 0; i < n; i++)
    {
      JSValue e = make(ctx, v, d[p + 1 + i * 2], d[p + 2 + i * 2]);
      if (JS_IsException(e) || JS_SetPropertyUint32(ctx, a, i, e) < 0)
      {
        JS_FreeValue(ctx, a);
        return JS_EXCEPTION;
      }
    }
    return a;
  }
  case T_DICT:
  {
    JSValue o = JS_NewObject(ctx);
    if (JS_IsException(o))
      return o;
    uint32_t n = d[p];
    for (uint32_t i = 0; i < n; i++)
    {
      const uint32_t *c = d + p + 1 + i * 4;
      JSValue k = make_string(ctx, v, c[0], c[1]);
      JSAtom a = JS_ValueToAtom(ctx, k);
      JS_FreeValue(ctx, k);
      JSValue e = make(ctx, v, c[2], c[3]);
      if (JS_IsException(e) || JS_DefinePropertyValue(ctx, o, a, e, JS_PROP_C_W_E) < 0)
      {
        JS_FreeAtom(ctx, a);
        JS_FreeValue(ctx, o);
        return JS_EXCEPTION;
      }
      JS_FreeAtom(ctx, a);
    }
    return o;
  }
  }
  return JS_ThrowInternalError(ctx, "bad tag");
}

/* ---- 壳对象 ---- */

const uint32_t *cell_of(const Node *n, uint32_t i) { return n->view->data + n->off + 2 + i * 2; }

/* 第 i 个字段的值（不加引用）。 */
JSValueConst node_cell(JSContext *ctx, Node *n, uint32_t i)
{
  if (JS_VALUE_GET_TAG(n->cells[i]) == JS_TAG_UNINITIALIZED)
  {
    const uint32_t *c = cell_of(n, i);
    JSValue v = make(ctx, n->view, c[0], c[1]);
    if (JS_IsException(v))
      return v;
    n->cells[i] = v;
  }
  return n->cells[i];
}

void node_read(Node *n, int i)
{
  View *v = n->view;
  if (!v->live || v->data[0] != T_SHAPED || v->data[1] != n->off)
    return;
  if (i < 0)
    v->all = true;
  else
    v->read |= 1u << i;
}

/* 当普通对象处理：全部字段搬进 own，以后都转给它。 */
int node_whole(JSContext *ctx, Node *n)
{
  node_read(n, -1);
  if (n->whole)
    return 0;
  const Shape *s = shape_of(n->view->bridge, n->view->data[n->off]);
  JSValue o = JS_NewObject(ctx);
  if (JS_IsException(o))
    return -1;
  for (uint32_t i = 0; i < n->n; i++)
  {
    JSValueConst c = node_cell(ctx, n, i);
    if (JS_IsException(c) ||
        JS_DefinePropertyValue(ctx, o, s->atoms[i], JS_DupValue(ctx, c), JS_PROP_C_W_E) < 0)
    {
      JS_FreeValue(ctx, o);
      return -1;
    }
  }
  if (JS_IsObject(n->own))
  {
    JSPropertyEnum *tab;
    uint32_t len;
    if (JS_GetOwnPropertyNames(ctx, &tab, &len, n->own, JS_GPN_STRING_MASK | JS_GPN_SYMBOL_MASK) < 0)
    {
      JS_FreeValue(ctx, o);
      return -1;
    }
    for (uint32_t i = 0; i < len; i++)
      JS_DefinePropertyValue(ctx, o, tab[i].atom, JS_GetProperty(ctx, n->own, tab[i].atom), JS_PROP_C_W_E);
    JS_FreePropertyEnum(ctx, tab, len);
  }
  JSValue old = n->own;
  n->own = o;
  n->whole = true;
  JS_FreeValue(ctx, old);
  for (uint32_t i = 0; i < n->n; i++)
  {
    JSValue c = n->cells[i];
    n->cells[i] = JS_UNINITIALIZED;
    JS_FreeValue(ctx, c);
  }
  return 0;
}

int node_index(Node *n, JSAtom prop)
{
  return n->whole ? -1 : shape_of(n->view->bridge, n->view->data[n->off])->find(prop);
}

JSValue node_get(JSContext *ctx, JSValueConst obj, JSAtom prop, JSValueConst receiver)
{
  Node *n = node_of(obj);
  int i = node_index(n, prop);
  if (i < 0)
  {
    node_read(n, -1);
    return JS_GetProperty(ctx, JS_IsObject(n->own) ? n->own : n->view->bridge->object_proto, prop);
  }
  if (!(n->changed >> i & 1))
    node_read(n, i);
  return JS_DupValue(ctx, node_cell(ctx, n, i));
}

int node_get_own(JSContext *ctx, JSPropertyDescriptor *desc, JSValueConst obj, JSAtom prop)
{
  Node *n = node_of(obj);
  int i = node_index(n, prop);
  if (i < 0)
  {
    node_read(n, -1);
    return JS_IsObject(n->own) ? JS_GetOwnProperty(ctx, desc, n->own, prop) : 0;
  }
  if (!(n->changed >> i & 1))
    node_read(n, i);
  if (desc)
  {
    JSValueConst v = node_cell(ctx, n, i);
    if (JS_IsException(v))
      return -1;
    desc->flags = JS_PROP_C_W_E;
    desc->value = JS_DupValue(ctx, v);
    desc->getter = JS_UNDEFINED;
    desc->setter = JS_UNDEFINED;
  }
  return 1;
}

int node_names(JSContext *ctx, JSPropertyEnum **ptab, uint32_t *plen, JSValueConst obj)
{
  Node *n = node_of(obj);
  node_read(n, -1);
  const int flags = JS_GPN_STRING_MASK | JS_GPN_SYMBOL_MASK;
  if (n->whole)
    return JS_GetOwnPropertyNames(ctx, ptab, plen, n->own, flags);
  const Shape *s = shape_of(n->view->bridge, n->view->data[n->off]);
  JSPropertyEnum *more = NULL;
  uint32_t extra = 0;
  if (JS_IsObject(n->own) && JS_GetOwnPropertyNames(ctx, &more, &extra, n->own, flags) < 0)
    return -1;
  JSPropertyEnum *tab = (JSPropertyEnum *)js_malloc(ctx, sizeof(JSPropertyEnum) * (n->n + extra + 1));
  if (tab)
  {
    for (uint32_t i = 0; i < n->n; i++)
    {
      tab[i].is_enumerable = 1;
      tab[i].atom = JS_DupAtom(ctx, s->atoms[i]);
    }
    for (uint32_t i = 0; i < extra; i++)
    {
      tab[n->n + i].is_enumerable = 1;
      tab[n->n + i].atom = JS_DupAtom(ctx, more[i].atom);
    }
  }
  if (more)
    JS_FreePropertyEnum(ctx, more, extra);
  if (!tab)
    return -1;
  *ptab = tab;
  *plen = n->n + extra;
  return 0;
}

int node_delete(JSContext *ctx, JSValueConst obj, JSAtom prop)
{
  Node *n = node_of(obj);
  return node_whole(ctx, n) < 0 ? -1 : JS_DeleteProperty(ctx, n->own, prop, 0);
}

int node_define(JSContext *ctx, JSValueConst obj, JSAtom prop, JSValueConst val,
                JSValueConst getter, JSValueConst setter, int flags)
{
  Node *n = node_of(obj);
  return node_whole(ctx, n) < 0 ? -1 : JS_DefineProperty(ctx, n->own, prop, val, getter, setter, flags);
}

int node_set(JSContext *ctx, JSValueConst obj, JSAtom prop, JSValueConst value,
             JSValueConst receiver, int flags)
{
  /* Object.create(壳) 出来的对象写字段，写在它自己身上。 */
  if (JS_VALUE_GET_TAG(receiver) != JS_TAG_OBJECT ||
      JS_VALUE_GET_PTR(receiver) != JS_VALUE_GET_PTR(obj))
    return JS_DefinePropertyValue(ctx, receiver, prop, JS_DupValue(ctx, value), JS_PROP_C_W_E);
  Node *n = node_of(obj);
  int i = node_index(n, prop);
  if (i >= 0)
  {
    JSValue old = n->cells[i];
    n->cells[i] = JS_DupValue(ctx, value);
    n->changed |= 1u << i;
    JS_FreeValue(ctx, old);
    return 1;
  }
  /* '12' 这样的键（引擎里是带标记的整数）要排在最前面，__proto__ 换的是原型：都按普通对象来。 */
  if ((prop == n->view->bridge->proto || prop >> 31) && node_whole(ctx, n) < 0)
    return -1;
  if (!JS_IsObject(n->own))
  {
    JSValue o = JS_NewObject(ctx);
    if (JS_IsException(o))
      return -1;
    n->own = o;
  }
  return JS_SetProperty(ctx, n->own, prop, JS_DupValue(ctx, value));
}

void node_finalize(JSRuntime *rt, JSValue val)
{
  Node *n = node_of(val);
  if (!n)
    return;
  for (uint32_t i = 0; i < n->n; i++)
    JS_FreeValueRT(rt, n->cells[i]);
  JS_FreeValueRT(rt, n->own);
  view_free(n->view);
  js_free_rt(rt, n);
}

void node_mark(JSRuntime *rt, JSValueConst val, JS_MarkFunc *mark)
{
  Node *n = node_of(val);
  if (!n)
    return;
  for (uint32_t i = 0; i < n->n; i++)
    JS_MarkValue(rt, n->cells[i], mark);
  JS_MarkValue(rt, n->own, mark);
}

JSClassExoticMethods node_exotic = {
    node_get_own, node_names, node_delete, node_define, NULL, node_get, node_set,
    NULL, NULL, NULL, NULL};

JSClassDef node_class = {"Object", node_finalize, node_mark, NULL, &node_exotic};

/* ---- JS → Dart ---- */

struct Writer
{
  Bridge *b;
  JSContext *ctx;
  View **views;
  uint32_t *w;
  size_t n, cap;

  uint32_t take(size_t words)
  {
    if (n + words > cap)
    {
      size_t c = cap ? cap * 2 : 256;
      while (c < n + words)
        c *= 2;
      uint32_t *x = (uint32_t *)realloc(w, c * 4);
      if (!x)
        abort();
      w = x;
      cap = c;
    }
    uint32_t at = (uint32_t)n;
    n += words;
    return at;
  }

  void cell(uint32_t at, uint32_t tag, uint32_t p)
  {
    w[at] = tag;
    w[at + 1] = p;
  }

  int string(uint32_t at, JSValueConst v, uint32_t tag8)
  {
    JSValue keep;
    int len, wide;
    const void *u = JS_GetStringUnits(ctx, v, &keep, &len, &wide);
    if (!u)
      return -1;
    size_t bytes = (size_t)len << wide;
    uint32_t p = take(1 + (bytes + 3) / 4);
    w[p] = (uint32_t)len;
    memcpy(w + p + 1, u, bytes);
    JS_FreeValue(ctx, keep);
    cell(at, tag8 + wide, p);
    return 0;
  }

  int64_t length(JSValueConst a)
  {
    JSValue l = JS_GetProperty(ctx, a, b->length);
    int64_t n = -1;
    JS_ToInt64(ctx, &n, l);
    JS_FreeValue(ctx, l);
    return n;
  }

  /* 造过的值还和传进来时一样。没造过的一定一样。 */
  bool same(View *v, JSValueConst x, uint32_t tag, uint32_t p, int depth)
  {
    int t = JS_VALUE_GET_TAG(x);
    if (t == JS_TAG_UNINITIALIZED)
      return true;
    if (depth > kMaxDepth)
      return false;
    if (tag == T_SHAPED)
    {
      if (t != JS_TAG_OBJECT)
        return false;
      Node *n = node_of(x);
      return n && n->view == v && n->off == p && clean(n, depth + 1);
    }
    if (tag == T_LIST)
    {
      if (t != JS_TAG_OBJECT || JS_GetClassID(x) != b->array_class)
        return false;
      uint32_t len = v->data[p];
      if (length(x) != len)
        return false;
      for (uint32_t i = 0; i < len; i++)
      {
        JSValue e = JS_GetPropertyUint32(ctx, x, i);
        bool ok = same(v, e, v->data[p + 1 + i * 2], v->data[p + 2 + i * 2], depth + 1);
        JS_FreeValue(ctx, e);
        if (!ok)
          return false;
      }
      return true;
    }
    if (tag == T_DICT)
      return false; /* 普通对象，看不出动没动过 */
    switch (t)
    {
    case JS_TAG_NULL: return tag == T_NULL;
    case JS_TAG_BOOL: return tag == (JS_VALUE_GET_BOOL(x) ? T_TRUE : T_FALSE);
    case JS_TAG_INT: return tag == T_INT && JS_VALUE_GET_INT(x) == (int32_t)p;
    case JS_TAG_STRING:
    {
      if (tag != T_STR8 && tag != T_STR16)
        return false;
      JSValue keep;
      int len, wide;
      const void *u = JS_GetStringUnits(ctx, x, &keep, &len, &wide);
      bool ok = u && (uint32_t)len == v->data[p] &&
                (len == 0 || (wide == (tag == T_STR16) && !memcmp(u, v->data + p + 1, (size_t)len << wide)));
      JS_FreeValue(ctx, keep);
      return ok;
    }
    }
    if (JS_TAG_IS_FLOAT64(t) && tag == T_DOUBLE)
    {
      double d = JS_VALUE_GET_FLOAT64(x);
      return !memcmp(&d, v->data + p, 8);
    }
    return false;
  }

  /* 第 i 个字段里的数组、对象和传进来时一样（字段本身没改写过）。 */
  bool same_inside(Node *n, uint32_t i, int depth)
  {
    const uint32_t *c = cell_of(n, i);
    return c[0] < T_SHAPED || same(n->view, n->cells[i], c[0], c[1], depth);
  }

  bool clean(Node *n, int depth)
  {
    if (n->whole || n->changed || JS_IsObject(n->own))
      return false;
    for (uint32_t i = 0; i < n->n; i++)
      if (!same_inside(n, i, depth))
        return false;
    return true;
  }

  /* 1 写了，0 该略过（undefined、函数），-1 出错。 */
  int value(uint32_t at, JSValueConst v, int depth)
  {
    int t = JS_VALUE_GET_TAG(v);
    switch (t)
    {
    case JS_TAG_NULL: cell(at, T_NULL, 0); return 1;
    case JS_TAG_BOOL: cell(at, JS_VALUE_GET_BOOL(v) ? T_TRUE : T_FALSE, 0); return 1;
    case JS_TAG_INT: cell(at, T_INT, (uint32_t)JS_VALUE_GET_INT(v)); return 1;
    case JS_TAG_STRING:
    case JS_TAG_STRING_ROPE: return string(at, v, T_STR8) < 0 ? -1 : 1;
    case JS_TAG_UNDEFINED:
    case JS_TAG_SYMBOL: return 0;
    case JS_TAG_OBJECT: return object(at, v, depth);
    }
    if (JS_TAG_IS_FLOAT64(t))
    {
      double d = JS_VALUE_GET_FLOAT64(v);
      if (d != d || d - d != 0)
      {
        cell(at, T_NULL, 0); /* NaN、无穷，与 JSON 一致 */
        return 1;
      }
      uint32_t p = take(2);
      memcpy(w + p, &d, 8);
      cell(at, T_DOUBLE, p);
      return 1;
    }
    JS_ThrowTypeError(ctx, "BigInt value can't be serialized");
    return -1;
  }

  int object(uint32_t at, JSValueConst v, int depth)
  {
    if (depth > kMaxDepth)
    {
      JS_ThrowTypeError(ctx, "circular reference");
      return -1;
    }
    JSClassID cls = JS_GetClassID(v);
    if (cls == g_node_class)
    {
      Node *n = node_of(v);
      /* 整个交了出去，等于读过全部字段。 */
      node_read(n, -1);
      if (n->whole)
        return props(at, n->own, depth);
      for (int i = 0; i < 2; i++)
        if (views[i] == n->view)
          return patch(at, n, i, depth);
      /* 处理函数从以前某次调用留下来的对象，Dart 那边已经没有原物，整份写。 */
      return node_whole(ctx, n) < 0 ? -1 : props(at, n->own, depth);
    }
    if (cls == b->array_class)
    {
      int64_t len = length(v);
      uint32_t p = take(1 + (size_t)len * 2);
      w[p] = (uint32_t)len;
      cell(at, T_LIST, p);
      for (uint32_t i = 0; i < len; i++)
      {
        JSValue e = JS_GetPropertyUint32(ctx, v, i);
        if (JS_IsException(e))
          return -1;
        int r = value(p + 1 + i * 2, e, depth + 1);
        JS_FreeValue(ctx, e);
        if (r < 0)
          return -1;
        if (r == 0)
          cell(p + 1 + i * 2, T_NULL, 0);
      }
      return 1;
    }
    if (JS_IsFunction(ctx, v))
      return 0;
    if (cls == b->plain_class)
    {
      JSValue f = JS_GetProperty(ctx, v, b->to_json);
      bool custom = JS_IsFunction(ctx, f);
      JS_FreeValue(ctx, f);
      if (!custom)
        return props(at, v, depth);
    }
    /* Date、Map、有 toJSON 的对象、Proxy……照 JSON 的规矩来。 */
    JSValue s = JS_JSONStringify(ctx, v, JS_UNDEFINED, JS_UNDEFINED);
    if (JS_IsException(s))
      return -1;
    if (JS_IsUndefined(s))
      return 0;
    int r = string(at, s, T_JSON8);
    JS_FreeValue(ctx, s);
    return r < 0 ? -1 : 1;
  }

  /* 这次传进来的对象：没动过就只写编号，动过的写编号和改了的字段。 */
  int patch(uint32_t at, Node *n, int slot, int depth)
  {
    if (clean(n, depth))
    {
      cell(at, T_REF + slot, n->view->data[n->off + 1]);
      return 1;
    }
    const Shape *s = shape_of(b, n->view->data[n->off]);
    JSPropertyEnum *tab = NULL;
    uint32_t extra = 0;
    if (JS_IsObject(n->own) &&
        JS_GetOwnPropertyNames(ctx, &tab, &extra, n->own, JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY) < 0)
      return -1;
    uint32_t p = take(2 + ((size_t)n->n + extra) * 3), kept = 0;
    w[p] = n->view->data[n->off + 1];
    int r = 1;
    for (uint32_t i = 0; i < n->n + extra && r > 0; i++)
    {
      JSAtom a;
      JSValue v;
      if (i < n->n)
      {
        if (!(n->changed >> i & 1) && same_inside(n, i, depth))
          continue;
        a = s->atoms[i];
        v = JS_DupValue(ctx, n->cells[i]);
      }
      else
      {
        a = tab[i - n->n].atom;
        v = JS_GetProperty(ctx, n->own, a);
      }
      uint32_t c = p + 2 + kept * 3;
      int32_t k = key_id(a);
      int got = JS_IsException(v) ? -1 : k < 0 ? -2 : value(c + 1, v, depth + 1);
      JS_FreeValue(ctx, v);
      if (got < 0)
        r = got;
      else if (got || i < n->n)
      {
        w[c] = (uint32_t)k;
        if (!got)
          cell(c + 1, T_ABSENT, 0);
        kept++;
      }
    }
    if (tab)
      JS_FreePropertyEnum(ctx, tab, extra);
    if (r == -2) /* 键表满了 */
      return node_whole(ctx, n) < 0 ? -1 : props(at, n->own, depth);
    w[p + 1] = kept;
    cell(at, T_PATCH + slot, p);
    return r;
  }

  int32_t key_id(JSAtom a)
  {
    auto it = b->key_of.find(a);
    if (it != b->key_of.end())
      return it->second;
    size_t len;
    const char *s = JS_AtomToCStringLen(ctx, &len, a);
    if (!s)
      return -1;
    int32_t id = intern_key(s, len);
    JS_FreeCString(ctx, s);
    if (id >= 0)
      b->key_of.emplace(JS_DupAtom(ctx, a), id);
    return id;
  }

  int props(uint32_t at, JSValueConst v, int depth)
  {
    JSPropertyEnum *tab;
    uint32_t n;
    if (JS_GetOwnPropertyNames(ctx, &tab, &n, v, JS_GPN_STRING_MASK | JS_GPN_ENUM_ONLY) < 0)
      return -1;
    int r = 1;
    /* 键多半是固定的字段名；键很多的多半是按编号存的表，键直接写在里面，免得占满键表。 */
    bool keyed = n <= 32;
    int32_t ids[32];
    for (uint32_t i = 0; keyed && i < n; i++)
      if ((ids[i] = key_id(tab[i].atom)) < 0)
        keyed = false;
    uint32_t stride = keyed ? 3 : 4, kept = 0;
    uint32_t p = take(1 + (size_t)n * stride);
    cell(at, keyed ? T_KEYED : T_DICT, p);
    for (uint32_t i = 0; i < n && r >= 0; i++)
    {
      JSValue e = JS_GetProperty(ctx, v, tab[i].atom);
      uint32_t c = p + 1 + kept * stride;
      if (JS_IsException(e))
        r = -1;
      else
      {
        int got = value(c + stride - 2, e, depth + 1);
        if (got < 0)
          r = -1;
        else if (got)
        {
          if (keyed)
            w[c] = (uint32_t)ids[i];
          else
          {
            JSValue k = JS_AtomToString(ctx, tab[i].atom);
            if (string(c, k, T_STR8) < 0)
              r = -1;
            JS_FreeValue(ctx, k);
          }
          kept++;
        }
      }
      JS_FreeValue(ctx, e);
    }
    w[p] = kept;
    JS_FreePropertyEnum(ctx, tab, n);
    return r;
  }

  int root(JSValueConst v)
  {
    n = 0;
    take(2);
    int r = value(0, v, 0);
    if (r == 0)
      cell(0, T_NULL, 0);
    return r < 0 ? -1 : 0;
  }
};

/* 出错的说明写成一个串。 */
void write_error(Writer &w, JSValueConst e)
{
  JSContext *ctx = w.ctx;
  JSValue s = JS_UNDEFINED;
  if (JS_IsObject(e))
  {
    /* 引擎抛的错误，stack 里不一定有说明那一行。 */
    JSValue m = JS_ToString(ctx, e);
    JSValue st = JS_GetProperty(ctx, e, w.b->stack);
    if (JS_IsString(m) && JS_IsString(st))
    {
      const char *a = JS_ToCString(ctx, m), *c = JS_ToCString(ctx, st);
      std::string t = std::string(a ? a : "") + "\n" + (c ? c : "");
      JS_FreeCString(ctx, a);
      JS_FreeCString(ctx, c);
      s = JS_NewStringLen(ctx, t.data(), t.size());
    }
    else
      s = JS_DupValue(ctx, m);
    JS_FreeValue(ctx, m);
    JS_FreeValue(ctx, st);
  }
  else
    s = JS_ToString(ctx, e);
  w.n = 0;
  w.take(2);
  if (!JS_IsString(s) || w.string(0, s, T_STR8) < 0)
    w.cell(0, T_NULL, 0);
  JS_FreeValue(ctx, s);
  JS_FreeValue(ctx, JS_GetException(ctx)); /* 说明本身也取不出来时不留下异常 */
}

View *view_take(View *&slot)
{
  View *v = slot;
  slot = NULL;
  return v;
}

JSValue root_value(JSContext *ctx, View *v)
{
  return v ? make(ctx, v, v->data[0], v->data[1]) : JS_NULL;
}

/* 根对象读过没有；根是数组或单个值时记不了，算读过。 */
bool touched(const View *v) { return v && (v->data[0] != T_SHAPED || v->all || v->read); }

void deps(Bridge *b, const Call &c, Message *m)
{
  View *a = c.views[0], *r = c.views[1];
  m->read = a ? a->read : 0;
  m->all = a ? a->all || a->data[0] != T_SHAPED : 0;
  m->touched = touched(r);
  m->pure = c.tracked && b->impure == c.impure;
}

void end_call(Bridge *b, uint32_t id)
{
  auto it = b->calls.find(id);
  if (it == b->calls.end())
    return;
  for (View *v : it->second.views)
    if (v)
    {
      v->live = false;
      view_free(v);
    }
  b->calls.erase(it);
}

JSValue js_impure(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv)
{
  ((Bridge *)JS_GetContextOpaque(ctx))->impure++;
  return JS_UNDEFINED;
}

/* __post(kind, call, value)：异步的结果（1 完成 2 出错）、往里走（3）。 */
JSValue js_post(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv)
{
  Bridge *b = (Bridge *)JS_GetContextOpaque(ctx);
  uint32_t kind, id;
  JS_ToUint32(ctx, &kind, argv[0]);
  JS_ToUint32(ctx, &id, argv[1]);
  auto it = b->calls.find(id);
  if (it == b->calls.end())
    return JS_UNDEFINED;
  Message m;
  memset(&m, 0, sizeof m);
  m.call = id;
  Writer w = {b, ctx, it->second.views, NULL, 0, 0};
  if (kind != 2 && w.root(argv[2]) < 0)
  {
    kind = 2;
    JSValue e = JS_GetException(ctx);
    write_error(w, e);
    JS_FreeValue(ctx, e);
  }
  else if (kind == 2)
    write_error(w, argv[2]);
  m.kind = (int32_t)kind;
  m.data = w.w;
  m.words = (uint32_t)w.n;
  deps(b, it->second, &m);
  if (kind != 3)
    end_call(b, id);
  b->outbox.push_back(m);
  return JS_UNDEFINED;
}

} // namespace

extern "C"
{

  void jsBeginCall(JSContext *ctx);
  void jsEndCall(JSContext *ctx);

  DLLEXPORT int32_t jsBridgeKey(const char *s, uint32_t len) { return intern_key(s, len); }

  DLLEXPORT int32_t jsBridgeShape(const uint32_t *keys, uint32_t n)
  {
    std::lock_guard<std::mutex> hold(g_lock);
    g_shapes.emplace_back(keys, keys + n);
    return (int32_t)g_shapes.size() - 1;
  }

  /* 只读，进程里一直有效。 */
  DLLEXPORT const char *jsBridgeKeyName(uint32_t id, uint32_t *len)
  {
    std::lock_guard<std::mutex> hold(g_lock);
    *len = (uint32_t)g_keys[id].size();
    return g_keys[id].data();
  }

  /* run(call, handle, kind, args, result) 与 next(call, ok, value) 是 JS 那边的入口。 */
  DLLEXPORT Bridge *jsBridgeNew(JSContext *ctx)
  {
    JSRuntime *rt = JS_GetRuntime(ctx);
    {
      std::lock_guard<std::mutex> hold(g_lock);
      JS_NewClassID(&g_node_class);
    }
    if (!JS_IsRegisteredClass(rt, g_node_class) && JS_NewClass(rt, g_node_class, &node_class) < 0)
      return NULL;
    Bridge *b = new Bridge();
    b->ctx = ctx;
    JSValue o = JS_NewObject(ctx), a = JS_NewArray(ctx);
    b->plain_class = JS_GetClassID(o);
    b->array_class = JS_GetClassID(a);
    JS_FreeValue(ctx, o);
    JS_FreeValue(ctx, a);
    b->object_proto = JS_GetClassProto(ctx, b->plain_class);
    b->to_json = JS_NewAtom(ctx, "toJSON");
    b->length = JS_NewAtom(ctx, "length");
    b->proto = JS_NewAtom(ctx, "__proto__");
    b->stack = JS_NewAtom(ctx, "stack");
    b->run = b->next = JS_UNDEFINED;
    JS_SetContextOpaque(ctx, b);
    JSValue g = JS_GetGlobalObject(ctx);
    JS_SetPropertyStr(ctx, g, "__markImpure", JS_NewCFunction(ctx, js_impure, "__markImpure", 0));
    JS_SetPropertyStr(ctx, g, "__post", JS_NewCFunction(ctx, js_post, "__post", 3));
    JS_FreeValue(ctx, g);
    return b;
  }

  /* 载入 JS 入口之后调一次。 */
  DLLEXPORT int32_t jsBridgeBind(Bridge *b)
  {
    JSValue g = JS_GetGlobalObject(b->ctx);
    b->run = JS_GetPropertyStr(b->ctx, g, "__run");
    b->next = JS_GetPropertyStr(b->ctx, g, "__next");
    JS_FreeValue(b->ctx, g);
    return JS_IsFunction(b->ctx, b->run) && JS_IsFunction(b->ctx, b->next);
  }

  /* 要在释放 context 之前调。 */
  DLLEXPORT void jsBridgeFree(Bridge *b)
  {
    JSContext *ctx = b->ctx;
    while (!b->calls.empty())
      end_call(b, b->calls.begin()->first);
    for (View *v : b->input)
      view_free(v);
    for (auto &m : b->outbox)
      free(m.data);
    for (Shape *s : b->shapes)
      if (s)
      {
        for (JSAtom a : s->atoms)
          JS_FreeAtom(ctx, a);
        delete s;
      }
    for (auto &k : b->key_of)
      JS_FreeAtom(ctx, k.first);
    JS_FreeAtom(ctx, b->to_json);
    JS_FreeAtom(ctx, b->length);
    JS_FreeAtom(ctx, b->proto);
    JS_FreeAtom(ctx, b->stack);
    JS_FreeValue(ctx, b->run);
    JS_FreeValue(ctx, b->next);
    JS_FreeValue(ctx, b->object_proto);
    JS_SetContextOpaque(ctx, NULL);
    free(b->out);
    delete b;
  }

  /* 放好下一次调用的第 slot 份数据（0 参数，1 结果）。不碰 JS 引擎。 */
  DLLEXPORT int32_t jsBridgeInput(Bridge *b, int32_t slot, const uint32_t *words, uint32_t n)
  {
    uint32_t *d = (uint32_t *)malloc((size_t)n * 4);
    if (!d)
      return 0;
    memcpy(d, words, (size_t)n * 4);
    view_free(b->input[slot]);
    b->input[slot] = new View{1, b, d, true, false, 0};
    return 1;
  }

  /* 调一次处理函数。返回 1 同步完成、2 出错、0 异步（结果从 jsBridgePoll 来）。
     out->data 归引擎，下次调用前有效。 */
  DLLEXPORT int32_t jsBridgeCall(Bridge *b, uint32_t id, int32_t handle, int32_t kind, Message *out)
  {
    JSContext *ctx = b->ctx;
    memset(out, 0, sizeof *out);
    jsBeginCall(ctx);
    Call &c = b->calls[id];
    c = Call{{view_take(b->input[0]), view_take(b->input[1])}, b->impure, kind != 0};
    JSValue argv[5] = {JS_NewUint32(ctx, id), JS_NewInt32(ctx, handle), JS_NewInt32(ctx, kind),
                       root_value(ctx, c.views[0]), JS_UNDEFINED};
    if (c.views[1])
      argv[4] = root_value(ctx, c.views[1]);
    JSValue r = JS_IsException(argv[3]) || JS_IsException(argv[4])
                    ? JS_EXCEPTION
                    : JS_Call(ctx, b->run, JS_UNDEFINED, 5, argv);
    Writer w = {b, ctx, c.views, b->out, 0, b->out_cap};
    int32_t status;
    if (JS_VALUE_GET_TAG(r) == JS_TAG_BOOL)
    {
      status = 0; /* 异步 */
    }
    else if (!JS_IsException(r))
    {
      /* 同步的结果包在一个元素的数组里，和“异步”分开。 */
      JSValue v = JS_GetPropertyUint32(ctx, r, 0);
      status = w.root(v) < 0 ? 2 : 1;
      JS_FreeValue(ctx, v);
      deps(b, c, out);
    }
    else
      status = 2;
    JS_FreeValue(ctx, r);
    if (status == 2)
    {
      JSValue e = JS_GetException(ctx);
      write_error(w, e);
      JS_FreeValue(ctx, e);
    }
    for (JSValue &a : argv)
      JS_FreeValue(ctx, a);
    b->out = w.w;
    b->out_cap = w.cap;
    out->kind = status;
    out->call = id;
    out->data = w.w;
    out->words = (uint32_t)w.n;
    if (status)
      end_call(b, id);
    jsEndCall(ctx);
    return status;
  }

  /* next 有结果了：ok 时结果是 slot 1 那份数据，否则是出错说明。 */
  DLLEXPORT void jsBridgeNext(Bridge *b, uint32_t id, int32_t ok)
  {
    JSContext *ctx = b->ctx;
    View *v = view_take(b->input[1]);
    auto it = b->calls.find(id);
    if (it == b->calls.end())
    {
      view_free(v);
      return;
    }
    jsBeginCall(ctx);
    view_free(it->second.views[1]);
    it->second.views[1] = v;
    JSValue argv[3] = {JS_NewUint32(ctx, id), JS_NewBool(ctx, ok), root_value(ctx, v)};
    JSValue r = JS_Call(ctx, b->next, JS_UNDEFINED, 3, argv);
    if (JS_IsException(r))
      JS_FreeValue(ctx, JS_GetException(ctx));
    JS_FreeValue(ctx, r);
    for (JSValue &a : argv)
      JS_FreeValue(ctx, a);
    jsEndCall(ctx);
  }

  /* 取下一条异步消息，没有就返回 0。out->data 用完要 jsBridgeRelease。 */
  DLLEXPORT int32_t jsBridgePoll(Bridge *b, Message *out)
  {
    if (b->outbox.empty())
      return 0;
    *out = b->outbox.front();
    b->outbox.erase(b->outbox.begin());
    return out->kind;
  }

  DLLEXPORT void jsBridgeRelease(uint32_t *data) { free(data); }
}
