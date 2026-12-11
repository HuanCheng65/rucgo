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
    default: () => App,
    dueLabel: () => dueLabel,
    merge: () => merge,
    remindTime: () => remindTime
  });

  // sdk/rucgo.js
  var call = (name, args) => globalThis.rucgo.call(name, args);
  var store = {
    get: (key) => call("store.get@1", { key }),
    set: (key, value) => call("store.set@1", { key, value }),
    delete: (key) => call("store.delete@1", { key }),
    keys: () => call("store.keys@1")
  };
  var notify = {
    send: (title, body, key, actions) => call("notify.send@1", { title, body, key, actions }),
    pin: (key, title, body, actions) => call("notify.pin@1", { key, title, body, actions }),
    schedule: (key, at, title, body, actions) => call("notify.schedule@1", { key, at: at instanceof Date ? at.toISOString() : at, title, body, actions }),
    cancel: (key) => call("notify.cancel@1", { key })
  };
  var onNotificationAction = (fn) => globalThis.rucgo.onNotificationAction(fn);
  var sms = {
    list: ({ since, contains, limit } = {}) => call("device.sms.list@1", { since: since instanceof Date ? since.toISOString() : since, contains, limit })
  };
  var clipboard = {
    write: (text) => call("device.clipboard.write@1", { text })
  };

  // sdk/ui.js
  var Page = "Page";
  var Section = "Section";
  var Row = "Row";
  var Field = "Field";
  var Button = "Button";
  var Toggle = "Toggle";
  var Chips = "Chips";
  var Message = "Message";
  var Menu = "Menu";
  var Stack = "Stack";
  var Box = "Box";
  var Text = "Text";
  var Spacer = "Spacer";
  var VirtualList = globalThis.VirtualList;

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
      deadline = when.toISOString();
    }
    return { kind: "arrived", code, station, carrier, deadline };
  }

  // parcels/logic.js
  function archiveStale(list, now = /* @__PURE__ */ new Date()) {
    let changed = false;
    const next = list.map((p) => {
      if (p.status !== "todo") return p;
      const limit = p.deadline ? new Date(p.deadline).getTime() + 864e5 : new Date(p.arrivedAt).getTime() + 7 * 864e5;
      if (now.getTime() < limit) return p;
      changed = true;
      return { ...p, status: "stale", doneAt: new Date(limit).toISOString() };
    });
    return changed ? next : list;
  }
  function pinActions(todo) {
    if (todo.length === 1) return [{ id: "done:" + todo[0].id, label: "已取" }];
    return [{ id: "done:all", label: "都取了" }];
  }
  function applyAction(list, id, now = /* @__PURE__ */ new Date()) {
    if (!id.startsWith("done:")) return list;
    const target = id.slice(5);
    const doneAt = now.toISOString();
    return list.map((p) => p.status === "todo" && (target === "all" || p.id === target) ? { ...p, status: "done", doneAt } : p);
  }

  // parcels/App.jsx
  var DEFAULTS = { pin: true, remindAt: "18:00" };
  function dayDiff(a, b) {
    const d = (x) => new Date(x.getFullYear(), x.getMonth(), x.getDate()).getTime();
    return Math.round((d(a) - d(b)) / 864e5);
  }
  function pad(n) {
    return String(n).padStart(2, "0");
  }
  function dueLabel(iso, now = /* @__PURE__ */ new Date()) {
    if (!iso) return null;
    const at = new Date(iso);
    const diff = dayDiff(at, now);
    const time = at.getHours() === 23 && at.getMinutes() === 59 ? "" : ` ${pad(at.getHours())}:${pad(at.getMinutes())}`;
    if (diff < 0) return "已过期";
    if (diff === 0) return `今天${time}前`;
    if (diff === 1) return `明天${time}前`;
    return `${at.getMonth() + 1}月${at.getDate()}日前`;
  }
  function merge(list, messages, seen = {}) {
    const next = list.slice();
    const sorted = messages.slice().sort((a, b) => a.at < b.at ? -1 : 1);
    for (const m of sorted) {
      if (seen[m.id]) continue;
      const r = parseSms(m.body, new Date(m.at));
      if (!r) continue;
      const id = "sms" + m.id;
      if (r.kind === "arrived") {
        if (next.some((p) => p.id === id || p.status === "todo" && p.code === r.code)) continue;
        next.push({
          id,
          code: r.code,
          station: r.station,
          carrier: r.carrier,
          deadline: r.deadline,
          arrivedAt: m.at,
          status: "todo",
          text: m.body
        });
      } else if (r.code) {
        const hit = next.find((p) => p.status === "todo" && p.code === r.code);
        if (hit) Object.assign(hit, { status: r.kind === "picked" ? "done" : "returned", doneAt: m.at });
      }
    }
    return next;
  }
  function remindTime(deadline, remindAt, now = /* @__PURE__ */ new Date()) {
    const due = new Date(deadline);
    const [h2, m] = remindAt.split(":").map(Number);
    let at = new Date(due.getFullYear(), due.getMonth(), due.getDate(), h2, m);
    if (at >= due) at = new Date(due.getTime() - 2 * 36e5);
    return at > now ? at : null;
  }
  async function syncNotifications(parcels, settings) {
    const todo = parcels.filter((p) => p.status === "todo");
    if (settings.pin && todo.length) {
      await notify.pin(
        "codes",
        todo.length === 1 ? todo[0].code : `${todo.length} 件待取`,
        todo.map((p) => [p.code, p.station].filter(Boolean).join("  ")).join("\n"),
        pinActions(todo)
      );
    } else {
      await notify.cancel("codes");
    }
    for (const p of parcels) {
      const at = p.status === "todo" && p.deadline ? remindTime(p.deadline, settings.remindAt) : null;
      if (at) {
        await notify.schedule(
          "due-" + p.id,
          at,
          `${p.code} ${dueLabel(p.deadline, at)}取`,
          p.station || "",
          [{ id: "done:" + p.id, label: "已取" }]
        );
      } else await notify.cancel("due-" + p.id);
    }
  }
  function App() {
    const [parcels, setParcels] = useState(null);
    const [settings, setSettings] = useState(DEFAULTS);
    const [tab, setTab] = useState("todo");
    const [open, setOpen] = useState(null);
    const [showSettings, setShowSettings] = useState(false);
    const [problem, setProblem] = useState(null);
    const [hint, setHint] = useState(null);
    const save = useCallback((next, s) => {
      setParcels(next);
      store.set("parcels", next);
      syncNotifications(next, s).catch((e) => console.error("通知", e.code, e.message));
    }, []);
    useEffect(() => {
      (async () => {
        const [saved, savedSettings, savedSeen] = await Promise.all([
          store.get("parcels"),
          store.get("settings"),
          store.get("seen")
        ]);
        const s = { ...DEFAULTS, ...savedSettings || {} };
        setSettings(s);
        let list = archiveStale(saved || []);
        setParcels(list);
        try {
          const since = new Date(Date.now() - 14 * 864e5).toISOString();
          const messages = await sms.list({ since, contains: KEYWORDS, limit: 200 });
          const seen = {};
          for (const [id, at] of Object.entries(savedSeen || {})) if (at >= since) seen[id] = at;
          list = archiveStale(merge(list, messages, seen));
          for (const m of messages) seen[m.id] = m.at;
          store.set("seen", seen);
          save(list, s);
        } catch (e) {
          setProblem(e.code);
          save(list, s);
        }
      })();
    }, []);
    const latest = useRef(null);
    latest.current = { parcels, settings };
    const loaded = parcels !== null;
    useEffect(() => {
      if (!loaded) return void 0;
      return onNotificationAction((id) => {
        const { parcels: list, settings: s } = latest.current;
        save(applyAction(list, id), s);
      });
    }, [loaded]);
    if (parcels === null) return /* @__PURE__ */ h(Page, { title: "取快递" });
    const todo = parcels.filter((p) => p.status === "todo").sort((a, b) => (a.deadline || "9") < (b.deadline || "9") ? -1 : 1);
    const done = parcels.filter((p) => p.status !== "todo").sort((a, b) => (a.doneAt || "") > (b.doneAt || "") ? -1 : 1).slice(0, 30);
    const shown = tab === "todo" ? todo : done;
    const first = todo[0];
    const mark = (p, status) => {
      setOpen(null);
      const now = (/* @__PURE__ */ new Date()).toISOString();
      const back = status === "todo" ? { arrivedAt: now, deadline: p.deadline && p.deadline > now ? p.deadline : null } : {};
      save(parcels.map((q) => q.id === p.id ? { ...q, ...back, status, doneAt: now } : q), settings);
    };
    const remove = (p) => {
      setOpen(null);
      save(parcels.filter((q) => q.id !== p.id), settings);
    };
    const paste = (text) => {
      const r = parseSms(text || "");
      if (!r || r.kind !== "arrived") {
        setHint("没认出取件码");
        return;
      }
      setHint(null);
      save(merge(parcels, [{ id: "p" + Date.now(), body: text, at: (/* @__PURE__ */ new Date()).toISOString() }]), settings);
    };
    const change = (patch) => {
      const s = { ...settings, ...patch };
      setSettings(s);
      store.set("settings", s);
      syncNotifications(parcels, s).catch(() => {
      });
    };
    return /* @__PURE__ */ h(Page, { title: "取快递", actions: [{ icon: "settings", label: "设置", onPress: () => setShowSettings(true) }] }, first && /* @__PURE__ */ h(Stack, null, /* @__PURE__ */ h(Box, { bg: "accent", radius: "card", pad: "l", onPress: () => clipboard.write(first.code) }, /* @__PURE__ */ h(Stack, { gap: "s" }, /* @__PURE__ */ h(Text, { role: "labelMedium", tone: "onAccent", text: dueLabel(first.deadline) || "待取" }), /* @__PURE__ */ h(Stack, { dir: "row", align: "baseline" }, /* @__PURE__ */ h(Text, { role: "displaySmall", tone: "onAccent", numeric: true, text: first.code }), /* @__PURE__ */ h(Spacer, null), /* @__PURE__ */ h(Text, { role: "bodySmall", tone: "onAccent", text: first.station || "" }))))), /* @__PURE__ */ h(Chips, { value: tab, onChange: setTab, options: [
      { value: "todo", label: todo.length ? `待取 ${todo.length}` : "待取" },
      { value: "done", label: "历史" }
    ] }), shown.length > 0 && /* @__PURE__ */ h(Section, null, shown.map((p) => [
      /* @__PURE__ */ h(
        Row,
        {
          key: p.id,
          title: p.code,
          meta: [p.station, p.status === "todo" ? dueLabel(p.deadline) : p.status === "returned" ? "已退回" : p.status === "stale" ? "过期" : null].filter(Boolean).join("  "),
          badge: p.status === "todo" && p.deadline && dayDiff(new Date(p.deadline), /* @__PURE__ */ new Date()) <= 0 ? "急" : null,
          onPress: () => setOpen(open === p.id ? null : p.id)
        }
      ),
      open === p.id && /* @__PURE__ */ h(Stack, { key: p.id + "-act", dir: "row", gap: "s", pad: "m" }, p.status === "todo" ? /* @__PURE__ */ h(Button, { primary: true, flex: 1, onPress: () => mark(p, "done") }, "已取") : /* @__PURE__ */ h(Button, { flex: 1, onPress: () => mark(p, "todo") }, "放回待取"), /* @__PURE__ */ h(Button, { flex: 1, onPress: () => clipboard.write(p.code) }, "复制"), /* @__PURE__ */ h(Menu, { items: [{ label: "删除", icon: "delete", destructive: true, onPress: () => remove(p) }] }))
    ])), shown.length === 0 && problem === null && /* @__PURE__ */ h(Message, { kind: "empty", text: tab === "todo" ? "没有待取的快递" : "还没有记录" }), problem === "declined" && /* @__PURE__ */ h(Message, { kind: "error", text: "没有读短信的权限", detail: "可以把取件短信粘贴到下面" }), problem === "not_available" && /* @__PURE__ */ h(Message, { kind: "empty", text: "这台设备读不了短信" }), /* @__PURE__ */ h(Section, null, /* @__PURE__ */ h(Field, { label: "粘贴短信", type: "text", value: "", placeholder: hint || "收到的取件短信", onChange: paste })), showSettings && /* @__PURE__ */ h(Page, { title: "设置", onBack: () => setShowSettings(false) }, /* @__PURE__ */ h(Section, null, /* @__PURE__ */ h(Toggle, { label: "通知栏显示取件码", value: settings.pin, onChange: (v) => change({ pin: v }) }), /* @__PURE__ */ h(Field, { label: "到期当天提醒", type: "time", value: settings.remindAt, onChange: (v) => change({ remindAt: v }) }))));
  }
  return __toCommonJS(App_exports);
})();
globalThis.App = __app.default;
