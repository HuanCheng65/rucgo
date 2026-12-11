var __app = (() => {
  var __defProp = Object.defineProperty;
  var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
  var __getOwnPropNames = Object.getOwnPropertyNames;
  var __hasOwnProp = Object.prototype.hasOwnProperty;
  var __export = (target, all) => {
    for (var name in all)
      __defProp(target, name, { get: all[name], enumerable: true });
  };
  var __copyProps = (to, from, except, desc) => {
    if (from && typeof from === "object" || typeof from === "function") {
      for (let key of __getOwnPropNames(from))
        if (!__hasOwnProp.call(to, key) && key !== except)
          __defProp(to, key, { get: () => from[key], enumerable: !(desc = __getOwnPropDesc(from, key)) || desc.enumerable });
    }
    return to;
  };
  var __toCommonJS = (mod) => __copyProps(__defProp({}, "__esModule", { value: true }), mod);

  // parcels/App.jsx
  var App_exports = {};
  __export(App_exports, {
    default: () => App
  });

  // sdk/rucgo.js
  var rt = globalThis.rucgo;
  var call = (name, args) => rt.call(name, args);
  var { useState, useEffect, useMemo, useCallback, useRef } = globalThis;
  var store = {
    get: (key) => call("store.get@1", { key }),
    set: (key, value) => call("store.set@1", { key, value }),
    delete: (key) => call("store.delete@1", { key }),
    keys: () => call("store.keys@1")
  };
  var iso = (d) => d instanceof Date ? d.toISOString() : d;
  var notify = {
    send: (title, body, key, actions) => call("notify.send@1", { title, body, key, actions }),
    pin: (key, title, body, actions) => call("notify.pin@1", { key, title, body, actions }),
    schedule: (key, at, title, body, actions) => call("notify.schedule@1", { key, at: iso(at), title, body, actions }),
    cancel: (key) => call("notify.cancel@1", { key })
  };
  var sms = {
    list: ({ since, contains, limit } = {}) => call("device.sms.list@1", { since: iso(since), contains, limit })
  };
  var clipboard = {
    write: (text) => call("device.clipboard.write@1", { text })
  };
  var DAY = 864e5;
  var asDate = (d) => d == null ? null : d instanceof Date ? d : new Date(d);
  var pad = (n) => String(n).padStart(2, "0");
  var startOfDay = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate());
  var days = {
    /** 从 d 到现在过了几天（带小数）。 */
    since: (d) => (Date.now() - asDate(d).getTime()) / DAY,
    /** d 是今天的第几天之后：今天 0、明天 1、昨天 -1。 */
    from: (d, now = /* @__PURE__ */ new Date()) => Math.round((startOfDay(asDate(d)) - startOfDay(now)) / DAY),
    /** 截止时间写给人看：今天 18:00前、明天前、12月13日前、已过期。没有截止就是 null。 */
    due(d, now = /* @__PURE__ */ new Date()) {
      if (d == null) return null;
      const at = asDate(d);
      const n = days.from(at, now);
      const time = at.getHours() === 23 && at.getMinutes() === 59 ? "" : ` ${pad(at.getHours())}:${pad(at.getMinutes())}`;
      if (at < now) return "已过期";
      if (n === 0) return `今天${time}前`;
      if (n === 1) return `明天${time}前`;
      return `${at.getMonth() + 1}月${at.getDate()}日前`;
    },
    /** d 那天的某个钟点（'18:00'）。 */
    at(d, hhmm) {
      const day = asDate(d);
      const [h3, m] = hhmm.split(":").map(Number);
      return new Date(day.getFullYear(), day.getMonth(), day.getDate(), h3, m);
    }
  };
  var by = (key) => (a, b) => {
    const x = key(a), y = key(b);
    if (x == null) return y == null ? 0 : 1;
    if (y == null) return -1;
    return x < y ? -1 : x > y ? 1 : 0;
  };
  var ISO = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/;
  function revive(v) {
    if (typeof v === "string") return ISO.test(v) ? new Date(v) : v;
    if (Array.isArray(v)) return v.map(revive);
    if (v && typeof v === "object") {
      const o = {};
      for (const k in v) o[k] = revive(v[k]);
      return o;
    }
    return v;
  }
  var plain = (v) => v != null && typeof v === "object" && !Array.isArray(v) && !(v instanceof Date);
  var cells = {};
  var unsaved = /* @__PURE__ */ new Set();
  function cell(key, initial) {
    let c = cells[key];
    if (!c) {
      c = cells[key] = { ready: false, value: void 0, subs: /* @__PURE__ */ new Set() };
      c.promise = store.get(key).then(
        (v) => {
          c.value = v == null ? initial : revive(v);
          c.ready = true;
        },
        (e) => {
          console.error(`读 ${key} 失败`, e.code);
          c.value = initial;
          c.ready = true;
        }
      );
    }
    return c;
  }
  var loaded = (key, initial) => cell(key, initial).promise.then(() => cells[key].value);
  function write(key, next) {
    const c = cells[key];
    let v = typeof next === "function" ? next(c.value) : next;
    if (typeof next !== "function" && plain(c.value) && plain(v)) v = { ...c.value, ...v };
    if (v === c.value) return;
    c.value = v;
    unsaved.add(key);
    c.subs.forEach((f) => f());
  }
  function useStored(key, initial) {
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
  function useInbox({ contains, days: back = 14, limit = 200 }, onMessage) {
    const [seen, setSeen] = useStored("$inbox", {});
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
        for (const m of messages.sort(by((m2) => m2.at))) {
          if (!(m.id in next)) latest.current({ ...m, at: new Date(m.at) });
          next[m.id] = m.at;
        }
        setSeen(next);
      }, (e) => setError(e.code));
    }, []);
    return { error };
  }
  var declared = /* @__PURE__ */ new Map();
  var changed = false;
  function useDeclare(kind, props) {
    const token = useRef(null);
    if (!token.current) token.current = {};
    declared.set(token.current, { kind, props });
    changed = true;
    useEffect(() => () => {
      declared.delete(token.current);
      changed = true;
    }, []);
  }
  function Notification(props) {
    useDeclare("n", props);
    return null;
  }
  function Reminder(props) {
    useDeclare("r", props);
    return null;
  }
  function wanted() {
    const out = {};
    for (const { kind, props } of declared.values()) {
      const key = String(props.id ?? props.key ?? "default");
      const at = kind === "r" ? asDate(props.at) : null;
      if (kind === "r" && !at) continue;
      out[key] = { kind, props, at, past: kind === "r" && at <= /* @__PURE__ */ new Date() };
    }
    return out;
  }
  var sign = (w) => JSON.stringify([
    w.props.title,
    w.props.body ?? "",
    !!w.props.pinned,
    w.at && w.at.getTime(),
    (w.props.actions || []).map((a) => a.label)
  ]);
  var shown = null;
  loaded("$notify", {}).then((v) => {
    shown = v;
    changed = true;
  });
  var current = {};
  var pendingActions = [];
  function reconcile() {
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
      const { title, body = "" } = w.props;
      if (w.kind === "r") notify.schedule(key, w.at, title, body, actions);
      else if (w.props.pinned) notify.pin(key, title, body, actions);
      else notify.send(title, body, key, actions);
    }
    for (const key of Object.keys(shown)) if (!(key in next)) notify.cancel(key);
    shown = next;
    write("$notify", next);
  }
  rt.onNotificationAction((id) => pendingActions.push({ id, tries: 0 }));
  function runActions() {
    if (!pendingActions.length || shown === null || rt.suspended()) return;
    const left = [];
    for (const a of pendingActions) {
      const [key, i] = a.id.split("#");
      const w = current[key];
      const action = w && (w.props.actions || [])[Number(i)];
      if (action) action.onPress?.();
      else if (++a.tries < 20) left.push(a);
    }
    pendingActions = left;
  }
  rt.afterStep(() => {
    if (changed) reconcile();
    runActions();
    for (const key of unsaved) store.set(key, cells[key].value);
    unsaved.clear();
  });

  // sdk/ui.js
  var { h: h2 } = globalThis;
  var Page = "Page";
  var Button = "Button";
  var Toggle = "Toggle";
  var Message = "Message";
  var Menu = "Menu";
  var Box = "Box";
  var Text = "Text";
  var VirtualList = globalThis.VirtualList;
  function Section({ empty, children, ...props }) {
    if (!children || children.length === 0) return empty ? h2("Message", { kind: "empty", text: empty }) : null;
    return h2("Section", props, children);
  }
  function Row({ meta, expanded, children, ...props }) {
    const row = h2("Row", { ...props, meta: Array.isArray(meta) ? meta.filter(Boolean).join("  ") || void 0 : meta });
    if (!expanded || !children || children.length === 0) return row;
    const actions = children.map((c) => c.type === "Button" && c.props.flex === void 0 ? { ...c, props: { ...c.props, flex: 1 } } : c);
    return h2("Stack", { gap: "s" }, row, h2("Stack", { dir: "row", gap: "s", pad: "m" }, actions));
  }
  function Chips({ options, ...props }) {
    const list = Array.isArray(options) ? options : Object.entries(options).map(([value, label]) => ({ value, label }));
    return h2("Chips", { ...props, options: list });
  }
  function Field({ onSubmit, ...props }) {
    return h2("Field", onSubmit ? { value: "", ...props, onChange: onSubmit } : props);
  }

  // parcels/parse.js
  var CARRIERS = ["中通", "圆通", "韵达", "申通", "京东", "顺丰", "邮政", "EMS", "极兔", "德邦", "丹鸟", "百世"];
  var PICKED = /(已取件|已签收|取件成功|已被取出|已领取|已取走|签收成功)/;
  var RETURNED = /(已退回|退回寄件人|已退件)/;
  var CODE_AFTER = /(?:取件码|提货码|取货码|货码|凭)\s*[:：为是]?\s*([A-Za-z]?\d{1,4}(?:[-－—]\d{1,6}){1,3}|[A-Za-z]?\d{4,8})/;
  var CODE_DASHED = /(?:^|[^\d-])(\d{1,3}-\d{1,3}-\d{3,6})(?![\d-])/;
  var PLACE = /(?:已到达?|已存入|存放在|到达|放在|已放至|请到|请至|前往)\s*([^，,。；;！!\s【】]{2,30}?(?:驿站|丰巢柜?|快递柜|自提柜|智能柜|派送点|服务站|服务点|快递超市|超市|代收点|菜鸟站|门卫|收发室))/;
  var DEADLINE = /(\d{1,2})月(\d{1,2})[日号](?:\s*(\d{1,2})(?:[:：点](\d{2})?)?)?[^，。,]{0,6}前/;
  var KEYWORDS = ["取件码", "提货码", "取货码", "驿站", "丰巢", "快递柜", "已签收", "已取件", "包裹"];
  function brand(text) {
    const m = text.match(/^\s*【([^】]{2,12})】/) || text.match(/【([^】]{2,12})】\s*$/);
    return m ? m[1] : null;
  }
  function normalizeCode(code) {
    return code.replace(/[－—]/g, "-").toUpperCase();
  }
  function parseSms(text, at = /* @__PURE__ */ new Date()) {
    if (!text) return null;
    const codeMatch = text.match(CODE_AFTER) || text.match(CODE_DASHED);
    const code = codeMatch ? normalizeCode(codeMatch[1]) : null;
    if (PICKED.test(text)) return { kind: "picked", code };
    if (RETURNED.test(text)) return { kind: "returned", code };
    if (!code) return null;
    const place = text.match(PLACE);
    const station = place ? place[1].replace(/^(中国人民大学|人民大学|人大)/, "") : brand(text);
    const carrier = CARRIERS.find((c) => text.includes(c)) || null;
    let deadline = null;
    const d = text.match(DEADLINE);
    if (d) {
      const year = at.getFullYear();
      const hour = d[3] ? Number(d[3]) : 23;
      const minute = d[4] ? Number(d[4]) : d[3] ? 0 : 59;
      let when = new Date(year, Number(d[1]) - 1, Number(d[2]), hour, minute);
      if (when.getTime() < at.getTime() - 180 * 864e5) when = new Date(year + 1, Number(d[1]) - 1, Number(d[2]), hour, minute);
      deadline = when;
    }
    return { kind: "arrived", code, station, carrier, deadline };
  }

  // parcels/App.jsx
  function App() {
    const [parcels, setParcels] = useStored("parcels", []);
    const [settings, setSettings] = useStored("settings", { pin: true, remindAt: "18:00" });
    const [tab, setTab] = useState("todo");
    const [open, setOpen] = useState(null);
    const [showSettings, setShowSettings] = useState(false);
    const [hint, setHint] = useState(null);
    const add = (r, id) => {
      if (r?.kind === "arrived")
        setParcels((ps) => ps.some((p) => p.id === id || p.status === "todo" && p.code === r.code) ? ps : [...ps, { ...r, id, arrivedAt: /* @__PURE__ */ new Date(), status: "todo" }]);
      if (r?.kind === "picked" || r?.kind === "returned")
        setParcels((ps) => ps.map((p) => p.status === "todo" && p.code === r.code ? { ...p, status: "done", doneAt: /* @__PURE__ */ new Date() } : p));
      return r;
    };
    const inbox = useInbox({ contains: KEYWORDS, days: 14 }, (sms2) => add(parseSms(sms2.body, sms2.at), "sms" + sms2.id));
    const mark = (p, status) => {
      setOpen(null);
      const back = status === "todo" ? { arrivedAt: /* @__PURE__ */ new Date(), deadline: p.deadline > /* @__PURE__ */ new Date() ? p.deadline : null } : {};
      setParcels((ps) => ps.map((q) => q.id === p.id ? { ...q, ...back, status, doneAt: /* @__PURE__ */ new Date() } : q));
    };
    const remove = (p) => setParcels((ps) => ps.filter((q) => q.id !== p.id));
    const paste = (text) => setHint(add(parseSms(text), `p${Date.now()}`)?.kind === "arrived" ? null : "没认出取件码");
    const remindAt = (due) => {
      const at = days.at(due, settings.remindAt);
      return at < due ? at : new Date(due - 2 * 36e5);
    };
    const stale = (p) => p.deadline ? days.since(p.deadline) > 1 : days.since(p.arrivedAt) > 7;
    const todo = parcels.filter((p) => p.status === "todo" && !stale(p)).sort(by((p) => p.deadline));
    const history = parcels.filter((p) => !todo.includes(p)).sort(by((p) => -(p.doneAt ?? p.arrivedAt))).slice(0, 30);
    const [first] = todo;
    return /* @__PURE__ */ h(Page, { title: "取快递", actions: [{ icon: "settings", label: "设置", onPress: () => setShowSettings(true) }] }, settings.pin && first && /* @__PURE__ */ h(
      Notification,
      {
        id: "codes",
        pinned: true,
        title: todo.length === 1 ? first.code : `${todo.length} 件待取`,
        body: todo.map((p) => [p.code, p.station].filter(Boolean).join("  ")).join("\n"),
        actions: [{ label: todo.length === 1 ? "已取" : "都取了", onPress: () => todo.forEach((p) => mark(p, "done")) }]
      }
    ), todo.filter((p) => p.deadline).map((p) => /* @__PURE__ */ h(
      Reminder,
      {
        key: "due-" + p.id,
        at: remindAt(p.deadline),
        title: `${p.code} ${days.due(p.deadline)}取`,
        body: p.station,
        actions: [{ label: "已取", onPress: () => mark(p, "done") }]
      }
    )), first && /* @__PURE__ */ h(Box, { bg: "accent", radius: "card", pad: "l", onPress: () => clipboard.write(first.code) }, /* @__PURE__ */ h(Text, { role: "labelMedium", text: days.due(first.deadline) ?? "待取" }), /* @__PURE__ */ h(Text, { role: "displaySmall", numeric: true, text: first.code }), /* @__PURE__ */ h(Text, { role: "bodySmall", text: first.station })), /* @__PURE__ */ h(Chips, { value: tab, onChange: setTab, options: { todo: todo.length ? `待取 ${todo.length}` : "待取", history: "历史" } }), /* @__PURE__ */ h(Section, { empty: tab === "todo" ? "没有待取的快递" : "还没有记录" }, (tab === "todo" ? todo : history).map((p) => /* @__PURE__ */ h(
      Row,
      {
        key: p.id,
        title: p.code,
        meta: [p.station, p.status === "todo" ? days.due(p.deadline) : null],
        onPress: () => setOpen(open === p.id ? null : p.id),
        expanded: open === p.id
      },
      p.status === "todo" ? /* @__PURE__ */ h(Button, { primary: true, onPress: () => mark(p, "done") }, "已取") : /* @__PURE__ */ h(Button, { onPress: () => mark(p, "todo") }, "放回待取"),
      /* @__PURE__ */ h(Button, { onPress: () => clipboard.write(p.code) }, "复制"),
      /* @__PURE__ */ h(Menu, { items: [{ label: "删除", icon: "delete", destructive: true, onPress: () => remove(p) }] })
    ))), inbox.error === "declined" && /* @__PURE__ */ h(Message, { kind: "error", text: "没有读短信的权限", detail: "可以把取件短信粘贴到下面" }), inbox.error === "not_available" && /* @__PURE__ */ h(Message, { kind: "empty", text: "这台设备读不了短信" }), /* @__PURE__ */ h(Section, null, /* @__PURE__ */ h(Field, { label: "粘贴短信", type: "text", placeholder: hint ?? "收到的取件短信", onSubmit: paste })), showSettings && /* @__PURE__ */ h(Page, { title: "设置", onBack: () => setShowSettings(false) }, /* @__PURE__ */ h(Section, null, /* @__PURE__ */ h(Toggle, { label: "通知栏显示取件码", value: settings.pin, onChange: (pin) => setSettings({ pin }) }), /* @__PURE__ */ h(Field, { label: "到期当天提醒", type: "time", value: settings.remindAt, onChange: (remindAt2) => setSettings({ remindAt: remindAt2 }) }))));
  }
  return __toCommonJS(App_exports);
})();
globalThis.App = __app.default;
