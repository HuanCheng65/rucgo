// RUCGo 迷你应用 SDK。应用里 `import { … } from 'rucgo'`。
//
// 写法与 React 一样：函数组件 + hooks。除了 React 那几个 hook，多了：
//   useStored(key, 初始值)          像 useState，但存在本机；打开应用时先读好再画
//   useInbox({contains, days}, fn)  新短信每条交给 fn 一次
//   <Notification> / <Reminder>     通知照着状态画：在树里就在，不在就撤
//   days / by                       日期和排序的小工具
// 底下的能力（store、notify、sms、clipboard、places）也可以直接调，都返回 Promise。
// 失败时 Promise 拒绝，错误带 code：not_signed_in、not_available、school_error、declined、
// denied、limited、retired、invalid、failed。

const rt = globalThis.rucgo;
const call = (name, args) => rt.call(name, args);

export const { useState, useEffect, useMemo, useCallback, useRef } = globalThis;

// ---------------------------------------------------------------- 能力

export const store = {
  get: (key) => call('store.get@1', { key }),
  set: (key, value) => call('store.set@1', { key, value }),
  delete: (key) => call('store.delete@1', { key }),
  keys: () => call('store.keys@1'),
};

const iso = (d) => (d instanceof Date ? d.toISOString() : d);

export const notify = {
  send: (title, body, key, actions) => call('notify.send@1', { title, body, key, actions }),
  pin: (key, title, body, actions) => call('notify.pin@1', { key, title, body, actions }),
  schedule: (key, at, title, body, actions) => call('notify.schedule@1', { key, at: iso(at), title, body, actions }),
  cancel: (key) => call('notify.cancel@1', { key }),
};

export const sms = {
  list: ({ since, contains, limit } = {}) => call('device.sms.list@1', { since: iso(since), contains, limit }),
};

export const clipboard = {
  write: (text) => call('device.clipboard.write@1', { text }),
};

export const places = {
  search: (query, limit) => call('places.search@1', { query, limit }),
};

// ---------------------------------------------------------------- 小工具

const DAY = 86400e3;
const asDate = (d) => (d == null ? null : d instanceof Date ? d : new Date(d));
const pad = (n) => String(n).padStart(2, '0');
const startOfDay = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate());

export const days = {
  /** 从 d 到现在过了几天（带小数）。 */
  since: (d) => (Date.now() - asDate(d).getTime()) / DAY,
  /** d 是今天的第几天之后：今天 0、明天 1、昨天 -1。 */
  from: (d, now = new Date()) => Math.round((startOfDay(asDate(d)) - startOfDay(now)) / DAY),
  /** 截止时间写给人看：今天 18:00前、明天前、12月13日前、已过期。没有截止就是 null。 */
  due(d, now = new Date()) {
    if (d == null) return null;
    const at = asDate(d);
    const n = days.from(at, now);
    const time = at.getHours() === 23 && at.getMinutes() === 59 ? '' : ` ${pad(at.getHours())}:${pad(at.getMinutes())}`;
    if (at < now) return '已过期';
    if (n === 0) return `今天${time}前`;
    if (n === 1) return `明天${time}前`;
    return `${at.getMonth() + 1}月${at.getDate()}日前`;
  },
  /** d 那天的某个钟点（'18:00'）。 */
  at(d, hhmm) {
    const day = asDate(d);
    const [h, m] = hhmm.split(':').map(Number);
    return new Date(day.getFullYear(), day.getMonth(), day.getDate(), h, m);
  },
};

/** 排序用：list.sort(by((p) => p.deadline))。Date 按时间比，null/undefined 排最后。 */
export const by = (key) => (a, b) => {
  const x = key(a), y = key(b);
  if (x == null) return y == null ? 0 : 1;
  if (y == null) return -1;
  return x < y ? -1 : x > y ? 1 : 0;
};

// ---------------------------------------------------------------- useStored

// 存进去的 Date 读回来还是 Date。
const ISO = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/;
function revive(v) {
  if (typeof v === 'string') return ISO.test(v) ? new Date(v) : v;
  if (Array.isArray(v)) return v.map(revive);
  if (v && typeof v === 'object') {
    const o = {};
    for (const k in v) o[k] = revive(v[k]);
    return o;
  }
  return v;
}

const plain = (v) => v != null && typeof v === 'object' && !Array.isArray(v) && !(v instanceof Date);
const cells = {};
const unsaved = new Set();

function cell(key, initial) {
  let c = cells[key];
  if (!c) {
    c = cells[key] = { ready: false, value: undefined, subs: new Set() };
    c.promise = store.get(key).then(
      (v) => { c.value = v == null ? initial : revive(v); c.ready = true; },
      (e) => { console.error(`读 ${key} 失败`, e.code); c.value = initial; c.ready = true; });
  }
  return c;
}

/** 等一个 key 读好（组件外用，比如通知收尾）。 */
const loaded = (key, initial) => cell(key, initial).promise.then(() => cells[key].value);

function write(key, next) {
  const c = cells[key];
  let v = typeof next === 'function' ? next(c.value) : next;
  // 对象的值传一部分字段就是改那几个字段：setSettings({ pin: false })。
  if (typeof next !== 'function' && plain(c.value) && plain(v)) v = { ...c.value, ...v };
  if (v === c.value) return;
  c.value = v;
  unsaved.add(key);
  c.subs.forEach((f) => f());
}

/**
 * 像 useState，但值存在本机，下次打开还在。打开时先读好再画，不用写加载状态。
 * 同一个 key 在几个组件里用，拿到的是同一份。值是对象时，set 只传要改的字段就行。
 */
export function useStored(key, initial) {
  const c = cell(key, initial);
  if (!c.ready) throw c.promise;
  const [, render] = useState(0);
  useEffect(() => {
    const f = () => render((n) => n + 1);
    c.subs.add(f);
    return () => c.subs.delete(f);
  }, [key]);
  const set = useCallback((next) => write(key, next), [key]);
  return [c.value, set];
}

// ---------------------------------------------------------------- useInbox

/**
 * 读短信：回看 days 天里含 contains 任一关键词的，每条只交给 onMessage 一次（下次打开不再交）。
 * 返回 { error }：没权限是 'declined'，设备读不了是 'not_available'。
 */
export function useInbox({ contains, days: back = 14, limit = 200 }, onMessage) {
  const [seen, setSeen] = useStored('$inbox', {});
  const [error, setError] = useState(null);
  const latest = useRef(onMessage);
  latest.current = onMessage;
  const seenNow = useRef(seen);
  seenNow.current = seen;
  useEffect(() => {
    const since = new Date(Date.now() - back * DAY);
    sms.list({ since, contains, limit }).then((messages) => {
      const next = {};
      for (const [id, at] of Object.entries(seenNow.current)) if (asDate(at) >= since) next[id] = at;
      for (const m of messages.sort(by((m) => m.at))) {
        if (!(m.id in next)) latest.current({ ...m, at: new Date(m.at) });
        next[m.id] = m.at;
      }
      setSeen(next);
    }, (e) => setError(e.code));
  }, []);
  return { error };
}

// ---------------------------------------------------------------- 通知

// 树里现有的通知声明。每次界面稳定后与上次发出去的比，只发变了的、撤没了的。
const declared = new Map();
let changed = false;

function useDeclare(kind, props) {
  const token = useRef(null);
  if (!token.current) token.current = {};
  declared.set(token.current, { kind, props });
  changed = true;
  useEffect(() => () => { declared.delete(token.current); changed = true; }, []);
}

/**
 * 一条通知，在树里就显示，从树里拿掉就撤。pinned 的划不掉。actions 是按钮 [{ label, onPress }]，
 * 点了会打开应用再调 onPress。有几条时用 id 区分。
 */
export function Notification(props) {
  useDeclare('n', props);
  return null;
}

/** 到 at 时发一条通知。从树里拿掉就取消（已经发了的也撤掉）。有几条时用 key 区分。 */
export function Reminder(props) {
  useDeclare('r', props);
  return null;
}

function wanted() {
  const out = {};
  for (const { kind, props } of declared.values()) {
    // 同一个 id 就是同一条通知：再画就是更新。
    const key = String(props.id ?? props.key ?? 'default');
    const at = kind === 'r' ? asDate(props.at) : null;
    if (kind === 'r' && !at) continue;
    // 到点已经发过的提醒：不再排，也不撤（还在通知栏里）。
    out[key] = { kind, props, at, past: kind === 'r' && at <= new Date() };
  }
  return out;
}

const sign = (w) => JSON.stringify([w.props.title, w.props.body ?? '', !!w.props.pinned, w.at && w.at.getTime(),
  (w.props.actions || []).map((a) => a.label)]);

let shown = null; // 上次发出去的：key → 签名
loaded('$notify', {}).then((v) => { shown = v; changed = true; });
let current = {};
let pendingActions = [];

function reconcile() {
  // 应用还没画全（在读存储）时声明不全，等画全了再对，免得先撤再发。
  if (!changed || shown === null || rt.suspended()) return;
  changed = false;
  current = wanted();
  const next = {};
  for (const [key, w] of Object.entries(current)) {
    const s = sign(w);
    if (w.past) {
      if (key in shown) next[key] = shown[key];
      continue;
    }
    next[key] = s;
    if (shown[key] === s) continue;
    const actions = (w.props.actions || []).map((a, i) => ({ id: `${key}#${i}`, label: a.label }));
    const { title, body = '' } = w.props;
    if (w.kind === 'r') notify.schedule(key, w.at, title, body, actions);
    else if (w.props.pinned) notify.pin(key, title, body, actions);
    else notify.send(title, body, key, actions);
  }
  for (const key of Object.keys(shown)) if (!(key in next)) notify.cancel(key);
  shown = next;
  write('$notify', next);
}

// 通知上的按钮：编号是「key#第几个」，找到那条声明里的 onPress。应用还没画出来时先排着。
rt.onNotificationAction((id) => pendingActions.push({ id, tries: 0 }));

function runActions() {
  if (!pendingActions.length || shown === null || rt.suspended()) return;
  const left = [];
  for (const a of pendingActions) {
    const [key, i] = a.id.split('#');
    const w = current[key];
    const action = w && (w.props.actions || [])[Number(i)];
    if (action) action.onPress?.();
    else if (++a.tries < 20) left.push(a);
  }
  pendingActions = left;
}

// ---------------------------------------------------------------- 每步收尾

rt.afterStep(() => {
  if (changed) reconcile();
  runActions();
  for (const key of unsaved) store.set(key, cells[key].value);
  unsaved.clear();
});
