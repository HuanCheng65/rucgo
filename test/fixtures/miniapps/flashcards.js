"use strict";
var __app = (() => {
  var __defProp = Object.defineProperty;
  var __getOwnPropDesc = Object.getOwnPropertyDescriptor;
  var __getOwnPropNames = Object.getOwnPropertyNames;
  var __hasOwnProp = Object.prototype.hasOwnProperty;
  var __defNormalProp = (obj, key, value) => key in obj ? __defProp(obj, key, { enumerable: true, configurable: true, writable: true, value }) : obj[key] = value;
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
  var __publicField = (obj, key, value) => __defNormalProp(obj, typeof key !== "symbol" ? key + "" : key, value);

  // examples/flashcards/App.tsx
  var App_exports = {};
  __export(App_exports, {
    default: () => App
  });

  // sdk/rucgo.ts
  var g = globalThis;
  var rt = g.rucgo;
  var call = (name, args) => rt.call(name, args);
  var declarations = g.__rucgoDeclarations = {
    sms: [],
    mail: [],
    events: [],
    tile: false,
    wraps: [],
    hooks: [],
    replaces: [],
    skills: []
  };
  var surface = g.__surface === true;
  function state(initial, site) {
    return rt.state(initial, site);
  }
  var refusals = /* @__PURE__ */ new Map();
  var __refusal = (message) => {
    const key = message && refusals.get(message);
    if (!key) return null;
    const at = key.indexOf(":");
    return at < 0 ? permission(key) : permission(key.slice(0, at), key.slice(at + 1));
  };
  var clock = rt.reactive({ second: 0, minute: 0, hour: 0, day: 0 }).proxy;
  var clockKeys = { second: -1, minute: -1, hour: -1, day: -1 };
  var clockUsed = /* @__PURE__ */ new Set();
  var CLOCK_UNITS = ["second", "minute", "hour", "day"];
  var UNIT_MS = { second: 1e3, minute: 6e4, hour: 36e5 };
  var clockKey = (d, u) => u === "day" ? new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime() : Math.floor(+d / UNIT_MS[u]);
  var clockNext = (d, u) => u === "day" ? new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1).getTime() : (clockKey(d, u) + 1) * UNIT_MS[u];
  function tickClock() {
    const d = /* @__PURE__ */ new Date();
    for (const u of CLOCK_UNITS) {
      const k = clockKey(d, u);
      if (clockKeys[u] !== -1 && clockKeys[u] !== k) clock[u]++;
      clockKeys[u] = k;
    }
  }
  var clockTimer = null;
  var clockAt = 0;
  var wakeAskedAt = 0;
  function scheduleClock() {
    if (!clockUsed.size) return;
    const d = /* @__PURE__ */ new Date();
    const at = Math.min(...[...clockUsed].map((u) => clockNext(d, u)));
    if (at !== clockAt) {
      clockAt = at;
      if (clockTimer != null) clearTimeout(clockTimer);
      clockTimer = setTimeout(() => {
        clockTimer = null;
        clockAt = 0;
        tickClock();
      }, at - Date.now() + (at - +d < 2e3 ? 20 : 200));
    }
    const slow = [...clockUsed].filter((u) => u === "hour" || u === "day");
    if (!slow.length) return;
    const wake = Math.min(...slow.map((u) => clockNext(d, u)));
    if (wake === wakeAskedAt) return;
    wakeAskedAt = wake;
    call("clock.wake@1", { at: new Date(wake).toISOString() }).catch((e) => {
      wakeAskedAt = 0;
      console.warn(`没排上到点叫醒：${e?.message ?? e}`);
    });
  }
  function open(page, ...props) {
    return rt.open(page, props[0]);
  }
  var permissionCells = /* @__PURE__ */ new Map();
  function permission(name, target) {
    const key = target ? `${name}:${target}` : name;
    const known = permissionCells.get(key);
    if (known) return known.state;
    let ready2 = !!g.__surface;
    const apply = (r) => {
      cell.status = r.status;
      cell.background = r.background;
      return r.status;
    };
    const refresh2 = () => call("permission.get@1", { permission: name, target }).then(apply);
    const first = ready2 ? null : refresh2().catch(() => {
    }).then(() => {
      ready2 = true;
    });
    const cell = rt.reactive(
      { status: "unasked", background: false },
      { gate: () => ready2 ? null : first }
    ).proxy;
    const state2 = {
      get status() {
        return cell.status;
      },
      get background() {
        return cell.background;
      },
      // 状态还没读到时也能请求。
      request: () => call("permission.request@1", { permission: name, target }).then(apply)
    };
    permissionCells.set(key, { state: state2, refresh: () => void refresh2().catch(() => {
    }) });
    return state2;
  }
  rt.onWake(() => {
    for (const c of permissionCells.values()) c.refresh();
  });
  var iso = (d) => d instanceof Date ? d.toISOString() : d;
  var store = {
    get: (key) => call("store.get@1", { key }),
    set: (key, value) => call("store.set@1", { key, value }),
    delete: (key) => call("store.delete@1", { key }),
    keys: () => call("store.keys@1")
  };
  var notifyRefused = false;
  var quietly = (p) => p.catch((e) => {
    if (e.code !== "not_permitted") throw e;
    notifyRefused = true;
  });
  var notify = {
    send: (title, body, key, actions, channel) => quietly(call("notify.send@1", { title, body, key, actions, channel })),
    pin: (key, title, body, actions, channel) => quietly(call("notify.pin@1", { key, title, body, actions, channel })),
    schedule: (key, at, title, body, actions, channel) => quietly(call("notify.schedule@1", { key, at: iso(at), title, body, actions, channel })),
    cancel: (key) => quietly(call("notify.cancel@1", { key }))
  };
  function run(start) {
    let started;
    const events = [];
    let done = false;
    let error;
    const waiting2 = /* @__PURE__ */ new Set();
    const wake = () => {
      waiting2.forEach((w) => w());
      waiting2.clear();
    };
    const begin = () => started ?? (started = start((e) => {
      events.push(e);
      wake();
    }).then(
      (v) => {
        done = true;
        wake();
        return v;
      },
      (e) => {
        done = true;
        error = e;
        wake();
        throw e;
      }
    ));
    return {
      then: (ok, fail) => begin().then(ok, fail),
      [Symbol.asyncIterator]() {
        begin().catch(() => {
        });
        let i = 0;
        return {
          async next() {
            while (i >= events.length && !done) await new Promise((r) => waiting2.add(r));
            if (i < events.length) return { value: events[i++], done: false };
            if (error) throw error;
            return { value: void 0, done: true };
          }
        };
      }
    };
  }
  async function runOnce(options, emit) {
    const { system, messages, output, tools = {} } = options;
    const defs = Object.entries(tools).map(([name, t]) => ({ name, description: t.describe, input: t.input?.json ?? null }));
    let text = "";
    const r = await rt.call(
      "ai.generate@1",
      toJson({ system, messages, output: output?.json, tools: defs }),
      (e) => {
        if (e.type === "text") {
          text += e.delta;
          emit({ type: "text", delta: e.delta, text });
        } else if (e.type === "retry") {
          text = "";
          emit({ type: "retry" });
        } else if (e.type === "tool") {
          runTool(tools[e.name], e, emit);
        }
      }
    );
    return { text: r.text ?? "", output: output ? output.parse(r.output, "模型的结果") : r.text };
  }
  async function runTool(t, e, emit) {
    emit({ type: "tool", name: e.name, input: e.input });
    try {
      if (!t) throw new Error(`没有工具 ${e.name}`);
      const result = await t.run(t.input ? t.input.parse(e.input, "参数") : e.input) ?? null;
      emit({ type: "toolResult", name: e.name, result });
      await call("ai.result@1", toJson({ run: e.run, id: e.id, result }));
    } catch (err) {
      const error = err?.message ?? String(err);
      emit({ type: "toolResult", name: e.name, result: null, error });
      await call("ai.result@1", { run: e.run, id: e.id, error }).catch(() => {
      });
    }
  }
  function generate(options) {
    return run((emit) => runOnce(options, emit));
  }
  function dataBlock(v) {
    const text = typeof v === "string" ? v : JSON.stringify(v, null, 1);
    return `<data>${text.split("</data>").join("<\\/data>")}</data>`;
  }
  function templateContent(strings, values) {
    const parts = [];
    let text = strings[0];
    values.forEach((v, i) => {
      if (v && typeof v === "object" && "image" in v && Object.keys(v).length === 1) {
        if (text) parts.push(text);
        parts.push(v);
        text = "";
      } else {
        text += dataBlock(v);
      }
      text += strings[i + 1];
    });
    if (text) parts.push(text);
    return parts.length === 1 && typeof parts[0] === "string" ? parts[0] : parts;
  }
  function ask(content, options) {
    const r = run((emit) => runOnce({ ...options, messages: [{ role: "user", content }] }, emit).then((g3) => g3.output));
    return Object.assign(r, {
      as: (output) => ask(content, { ...options, output }),
      with: (more) => ask(content, { ...options, ...more })
    });
  }
  function chat(options = {}) {
    const state2 = rt.reactive({
      messages: [],
      pending: null,
      busy: false
    }).proxy;
    return {
      get messages() {
        return state2.messages;
      },
      get pending() {
        return state2.pending;
      },
      get busy() {
        return state2.busy;
      },
      send(content) {
        return run(async (emit) => {
          if (state2.busy) throw Object.assign(new Error("上一条还没说完"), { code: "limited" });
          state2.busy = true;
          state2.messages.push({ role: "user", content });
          try {
            const r = await runOnce({ ...options, messages: toJson(state2.messages) }, (e) => {
              if (e.type === "text") state2.pending = e.text;
              if (e.type === "retry") state2.pending = null;
              emit(e);
            });
            state2.messages.push({ role: "assistant", content: r.text });
            return r.text;
          } catch (e) {
            state2.messages.pop();
            throw e;
          } finally {
            state2.pending = null;
            state2.busy = false;
          }
        });
      },
      reset() {
        state2.messages.splice(0);
      }
    };
  }
  var ai = Object.assign(
    (strings, ...values) => ask(templateContent(strings, values), {}),
    { generate, chat }
  );
  var DAY = 864e5;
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
  var isObject = (v) => v != null && typeof v === "object" && !Array.isArray(v) && !(v instanceof Date);
  var loading = [];
  var storedCells = /* @__PURE__ */ new Map();
  g.__surfaceSet = (key, json) => storedCells.get(key)?.(JSON.parse(json));
  var unsaved = /* @__PURE__ */ new Map();
  function stored(key, initial, options = {}) {
    let ready2 = false;
    const save = () => {
      const data2 = JSON.parse(JSON.stringify(cell.raw));
      return options.version ? { $v: options.version, data: data2 } : data2;
    };
    const cell = rt.reactive(structuredCopy(initial), {
      gate: () => ready2 ? null : promise,
      onChange: () => unsaved.set(key, save)
    });
    const apply = (saved) => {
      if (saved == null) return;
      let value = saved;
      const version = isObject(saved) && typeof saved.$v === "number" ? saved.$v : 0;
      if (version) value = saved.data;
      value = revive(value);
      if ((options.version ?? 0) > version && options.migrate) value = options.migrate(value, version);
      if (isObject(initial) && isObject(value)) value = { ...structuredCopy(initial), ...value };
      cell.replace(value);
    };
    storedCells.set(key, apply);
    const promise = store.get(key).then(
      (saved) => {
        ready2 = true;
        apply(saved);
      },
      (e) => {
        ready2 = true;
        console.error(`读 ${key} 失败`, e.code);
      }
    );
    loading.push(promise);
    return cell.proxy;
  }
  function structuredCopy(v) {
    if (v instanceof Date) return new Date(v);
    if (Array.isArray(v)) return v.map(structuredCopy);
    if (isObject(v)) {
      const o = {};
      for (const k in v) o[k] = structuredCopy(v[k]);
      return o;
    }
    return v;
  }
  var smsListeners = [];
  var smsState = rt.reactive({ error: null }).proxy;
  var smsStarted = false;
  var sms = {
    /**
     * 收到符合条件的短信时调 handle，每条只调一次（以后不会再交同一条）。
     * 打开应用时回看最近几天；应用没开着时收到也会调（App 在后台跑一下这个应用，不出界面）。
     */
    on(filter, handle) {
      smsListeners.push({ filter, handle });
      declarations.sms.push(filter.contains);
    },
    /** 上次读短信的情况：用户没有允许是 'not_permitted'，手机系统没给短信权限是 'declined'，设备读不了是 'not_available'。 */
    get error() {
      return smsState.error;
    },
    list: ({ since, contains, limit } = {}) => call("device.sms.list@1", { since: iso(since), contains, limit }).then(
      (list) => list.map((m) => ({ ...m, at: new Date(m.at) }))
    )
  };
  var seenSms = stored("$sms", {});
  var scanning = false;
  rt.onWake(() => smsStarted = false);
  async function scanSms() {
    scanning = true;
    try {
      await scanOnce();
    } finally {
      scanning = false;
    }
  }
  async function scanOnce() {
    for (const { filter, handle } of smsListeners) {
      const since = new Date(Date.now() - (filter.days ?? 14) * DAY);
      try {
        const messages = (await sms.list({ since, contains: filter.contains, limit: 200 })).sort(by((m) => m.at));
        for (const id of Object.keys(seenSms)) if (seenSms[id] < +since) delete seenSms[id];
        for (const m of messages) {
          if (m.id in seenSms) continue;
          seenSms[m.id] = +m.at;
          handle(m);
        }
        smsState.error = null;
      } catch (e) {
        smsState.error = e.code ?? "failed";
      }
    }
  }
  var mailState = rt.reactive({ turn: 0 }).proxy;
  rt.onWake(() => {
    mailState.turn++;
  });
  var eventCapability = {
    "card.trade": "card.trades.events@1",
    notice: "notices.events@1",
    grade: "academic.grades.events@1",
    booking: "space.bookings.events@1",
    application: "hall.applications.events@1",
    repair: "repair.tickets.events@1",
    todo: "agenda.todos.events@1",
    mail: "mail.messages.events@1",
    homework: "courses.homework.events@1",
    courseware: "courses.files.events@1"
  };
  var eventListeners = [];
  var eventCursors = stored("$events", {});
  var eventsStarted = false;
  var eventsScanning = false;
  rt.onWake(() => eventsStarted = false);
  async function scanEvents() {
    eventsScanning = true;
    try {
      for (const l of eventListeners) {
        try {
          await scanListener(l);
        } catch (e) {
          console.warn(`读新的 ${l.kind} 出错：${e?.message ?? e}`);
        }
      }
    } finally {
      eventsScanning = false;
    }
  }
  async function scanListener(l) {
    const name = eventCapability[l.kind];
    if (!(l.key in eventCursors)) {
      eventCursors[l.key] = (await call(name, { filter: l.filter ?? void 0 })).latest;
      return;
    }
    for (; ; ) {
      const after = eventCursors[l.key];
      const r = await call(name, { after, filter: l.filter ?? void 0, limit: 100 });
      for (const e of r.events) {
        try {
          await l.handle(e);
        } catch (err) {
          console.warn(`处理 ${l.kind} #${e.id} 出错：${err?.message ?? err}`);
        }
        eventCursors[l.key] = e.id;
      }
      if (r.events.length < 100) {
        eventCursors[l.key] = Math.max(eventCursors[l.key], r.latest);
        return;
      }
    }
  }
  var declaredChannels = {};
  function channelRef(key) {
    if (key == null) return void 0;
    const c = declaredChannels[key];
    if (!c) throw new Error(`通知渠道 ${key} 没有在 channels() 里声明`);
    return { key, ...c };
  }
  var notificationsFn = null;
  var notificationsDirty = true;
  var current = {};
  var pendingActions = [];
  var sentNotifications = stored("$notify", {});
  rt.onWake(() => {
    if (!notifyRefused && !Object.keys(sentNotifications).length) return;
    call("permission.get@1", { permission: "notify" }).then((r) => {
      const refused = notifyRefused;
      notifyRefused = r.status !== "granted";
      if (!refused || notifyRefused) return;
      for (const id of Object.keys(sentNotifications)) delete sentNotifications[id];
      notificationsDirty = true;
    }, () => {
    });
  });
  var signature = (n) => JSON.stringify([n.title, n.body ?? "", !!n.pinned, n.at ? +n.at : 0, (n.actions ?? []).map((a) => [a.label, !!a.open]), n.channel ?? ""]);
  function reconcile() {
    if (!notificationsFn || !notificationsDirty || rt.suspended()) return;
    let list;
    try {
      notificationsDirty = false;
      list = rt.observe(notificationsFn, () => notificationsDirty = true);
    } catch (e) {
      if (e && typeof e.then === "function") {
        notificationsDirty = true;
        return;
      }
      throw e;
    }
    const now = Date.now();
    const next = {};
    current = {};
    for (const n of list) {
      if (!n) continue;
      current[n.id] = n;
      const sig = signature(n);
      if (n.at && +n.at <= now) {
        if (n.id in sentNotifications) next[n.id] = sentNotifications[n.id];
        continue;
      }
      next[n.id] = sig;
      if (sentNotifications[n.id] === sig) continue;
      const buttons = (n.actions ?? []).map((a, i) => ({ id: `${n.id}#${i}`, label: a.label, open: !!a.open }));
      const channel = channelRef(n.channel);
      if (n.at) notify.schedule(n.id, n.at, n.title, n.body ?? "", buttons, channel);
      else if (n.pinned) notify.pin(n.id, n.title, n.body ?? "", buttons, channel);
      else notify.send(n.title, n.body ?? "", n.id, buttons, channel);
    }
    for (const id of Object.keys(sentNotifications)) if (!(id in next)) notify.cancel(id);
    for (const id of Object.keys(sentNotifications)) if (!(id in next)) delete sentNotifications[id];
    for (const [id, sig] of Object.entries(next)) if (sentNotifications[id] !== sig) sentNotifications[id] = sig;
  }
  var everyJobs = [];
  var lastRun = stored("$every", {});
  var runningJobs = /* @__PURE__ */ new Set();
  var refusedJobs = /* @__PURE__ */ new Set();
  rt.onWake(() => {
    for (const i of refusedJobs) lastRun[i] = 0;
    refusedJobs.clear();
  });
  async function runJob(i) {
    if (runningJobs.has(i)) return;
    runningJobs.add(i);
    lastRun[i] = Date.now();
    try {
      await everyJobs[i].run();
    } catch (e) {
      if (e?.code === "not_permitted") refusedJobs.add(i);
      console.warn(`定时任务出错：${e?.message ?? e}`);
    } finally {
      runningJobs.delete(i);
    }
  }
  function runDueJobs() {
    const now = Date.now();
    everyJobs.forEach((job, i) => {
      if (now - (lastRun[i] ?? 0) >= job.minutes * 6e4 - 6e4) runJob(i);
    });
  }
  var TILE_SIZES = [1, 2, 3, 4].flatMap((w) => [1, 2].map((h2) => ({ w, h: h2 })));
  var tileFn = null;
  var tileDirty = true;
  var tileButtons = {};
  var publishedTile = stored("$tile", { sig: "" });
  function expand(el, buttons) {
    if (el == null || el === false || el === true) return [];
    if (Array.isArray(el)) return el.flatMap((x) => expand(x, buttons));
    if (typeof el === "string" || typeof el === "number") return [{ t: "Text", p: { text: String(el) }, c: [] }];
    if (typeof el.type === "function") {
      return expand(el.type(rt.propsOf(el)), buttons);
    }
    const p = {};
    for (const [k, v] of Object.entries(el.props ?? {})) {
      if (k === "children" || v === void 0) continue;
      if (typeof v === "function") {
        if (k === "onPress") {
          const id = `tile#${Object.keys(buttons).length}`;
          buttons[id] = v;
          p.action = id;
        }
        continue;
      }
      p[k] = v;
    }
    return [{ t: el.type, p, c: expand(el.children, buttons) }];
  }
  function reconcileTile() {
    if (!tileFn || !tileDirty || rt.suspended()) return;
    const buttons = {};
    let sizes;
    try {
      tileDirty = false;
      sizes = rt.observe(() => {
        const out = {};
        for (const size of TILE_SIZES) {
          const [tree] = expand(tileFn(size), buttons);
          if (tree) out[`${size.w}x${size.h}`] = tree;
        }
        return out;
      }, () => tileDirty = true);
    } catch (e) {
      if (e && typeof e.then === "function") {
        tileDirty = true;
        return;
      }
      throw e;
    }
    tileButtons = buttons;
    const sig = JSON.stringify(sizes);
    if (sig === publishedTile.sig) return;
    publishedTile.sig = sig;
    call("tile.publish@1", { sizes }).catch((e) => {
      publishedTile.sig = "";
      console.warn(`磁贴没交上：${e?.message ?? e}`);
    });
  }
  var wraps = /* @__PURE__ */ new Map();
  var twice = /* @__PURE__ */ new Set();
  function exported() {
    const out = {};
    for (const [k, v] of Object.entries(g.__app ?? {})) {
      if (v && (v.kind === "view" || v.kind === "action")) out[k] = v;
    }
    return out;
  }
  var toJson = (v) => JSON.parse(JSON.stringify(v ?? null));
  var viewsDirty = true;
  var publishedViews = stored("$views", { sig: "" });
  function reconcileViews() {
    if (!viewsDirty || rt.suspended()) return;
    const views = Object.entries(exported()).filter(([, v]) => v.kind === "view");
    if (!views.length) {
      viewsDirty = false;
      return;
    }
    let values;
    try {
      viewsDirty = false;
      values = rt.observe(() => Object.fromEntries(views.map(([k, v]) => [k, toJson(v.get())])), () => viewsDirty = true);
    } catch (e) {
      if (e && typeof e.then === "function") {
        viewsDirty = true;
        return;
      }
      throw e;
    }
    const sig = JSON.stringify(values);
    if (sig === publishedViews.sig) return;
    publishedViews.sig = sig;
    call("app.publish@1", { views: values }).catch((e) => {
      publishedViews.sig = "";
      console.warn(`公开的数据没交上：${e?.message ?? e}`);
    });
  }
  function runExport(id) {
    const nl = id.indexOf("\n");
    const name = id.slice("export:".length, nl < 0 ? void 0 : nl);
    runAction(name, nl < 0 ? void 0 : JSON.parse(id.slice(nl + 1))).then(
      (v) => v !== void 0 && console.log(`动作 ${name} 返回 ${JSON.stringify(v)}`),
      (e) => console.error(`动作 ${name} 出错：${e?.message ?? e}`)
    );
  }
  function answerCall(id) {
    const nl = id.indexOf("\n");
    const { call: callId, input } = JSON.parse(id.slice(nl + 1));
    const done = (ok, value) => call("plugin.return@1", { call: callId, ok, value }).catch(() => {
    });
    runAction(id.slice("call:".length, nl), input ?? void 0).then(
      (v) => done(true, toJson(v)),
      (e) => done(false, String(e?.message ?? e))
    );
  }
  async function runAction(name, input) {
    const a = exported()[name];
    if (!a || a.kind !== "action") throw new Error(`没有动作 ${name}`);
    return a(input);
  }
  function Original(props = {}) {
    return g.__h("Original", props, props.children);
  }
  Original.open = () => {
  };
  var part = (name) => (props) => g.__h(`Original.${name}`, null, props.children);
  Original.AfterTitle = part("AfterTitle");
  Original.BelowInfo = part("BelowInfo");
  Original.TopRight = part("TopRight");
  function renderWrap(point, props, handlers) {
    const fn = wraps.get(point);
    if (!fn) return null;
    const trees = expandWrap(fn(props, Original), handlers);
    return trees.length > 1 ? { t: "Pieces", p: {}, c: trees } : trees[0];
  }
  function expandWrap(el, handlers) {
    if (el == null || el === false || el === true) return [];
    if (Array.isArray(el)) return el.flatMap((x) => expandWrap(x, handlers));
    if (typeof el === "string" || typeof el === "number") return [{ t: "Text", p: { text: String(el) }, c: [] }];
    if (typeof el.type === "function") return expandWrap(el.type(rt.propsOf(el)), handlers);
    const p = {};
    for (const [k, v] of Object.entries(el.props ?? {})) {
      if (k === "children" || v === void 0) continue;
      p[k] = handlersIn(v, handlers);
    }
    return [{ t: el.type, p, c: expandWrap(el.children, handlers) }];
  }
  function handlersIn(v, handlers) {
    if (v === Original.open) return { $h: -1 };
    if (typeof v === "function") {
      handlers.push(v);
      return { $h: handlers.length - 1 };
    }
    if (Array.isArray(v)) return v.map((x) => handlersIn(x, handlers));
    if (isObject(v)) {
      const o = {};
      for (const k in v) if (v[k] !== void 0) o[k] = handlersIn(v[k], handlers);
      return o;
    }
    return v;
  }
  g.__tryWraps = (json) => {
    const samples = JSON.parse(json);
    const out = {};
    for (const point of wraps.keys()) {
      if (point.startsWith("page.")) continue;
      if (point.startsWith("remi.card:") && !samples[point]) continue;
      if (twice.has(point)) {
        out[point] = [{ props: null, error: `${point} 写了几个 wrap，只有最后一个算数，合成一个` }];
        continue;
      }
      out[point] = (samples[point] ?? [null]).map((props) => {
        const before = unsaved.size;
        try {
          const tree = renderWrap(point, props, []);
          return { props, tree, wrote: unsaved.size > before };
        } catch (e) {
          return { props, error: String(e?.message ?? e) };
        }
      });
    }
    unsaved.clear();
    return JSON.stringify(out);
  };
  function replayWrap(id) {
    const nl = id.indexOf("\n");
    const point = id.slice("wrap:".length, nl);
    const { props, handler, value } = JSON.parse(id.slice(nl + 1));
    rt.at?.("wrap");
    const handlers = [];
    renderWrap(point, props, handlers);
    const fn = handlers[handler];
    if (!fn) return console.warn(`${point} 的第 ${handler} 个按钮不在了`);
    Promise.resolve(fn(value)).catch((e) => console.error(`${point} 的按钮出错：${e?.message ?? e}`));
  }
  var hooks = [];
  var Stop = class extends Error {
    constructor(reason, canContinue) {
      super(reason);
      __publicField(this, "canContinue");
      this.canContinue = canContinue;
    }
  };
  function unchanged(i, args, result) {
    const { kind, name } = declarations.hooks[i];
    return name.startsWith("action.") ? void 0 : kind === "after" ? result : kind === "provide" ? [] : args;
  }
  function runHook(id) {
    const nl = id.indexOf("\n");
    const i = Number(id.slice("hook:".length, nl));
    const { call: callId, args, result } = JSON.parse(id.slice(nl + 1));
    const done = (ok, value) => call("plugin.return@1", { call: callId, ok, value: toJson(value) }).catch(() => {
    });
    Promise.resolve().then(() => hooks[i](args, result)).then(
      (v) => done(true, v),
      (e) => (
        // 用户没有允许它读要用的数据：当作这个应用不参与，不拦住用户，也不算出错。
        e?.code === "not_permitted" ? done(true, unchanged(i, args, result)) : done(false, e instanceof Stop ? { stop: e.message, canContinue: e.canContinue } : String(e?.message ?? e))
      )
    );
  }
  rt.onNotificationAction((id) => pendingActions.push({ id, tries: 0 }));
  function runActions() {
    if (!pendingActions.length || rt.suspended() || notificationsFn && notificationsDirty || tileFn && tileDirty) return;
    const left = [];
    for (const a of pendingActions) {
      if (a.id.startsWith("export:")) {
        runExport(a.id);
        continue;
      }
      if (a.id.startsWith("call:")) {
        answerCall(a.id);
        continue;
      }
      if (a.id.startsWith("wrap:")) {
        replayWrap(a.id);
        continue;
      }
      if (a.id.startsWith("hook:")) {
        runHook(a.id);
        continue;
      }
      const [id, i] = a.id.split("#");
      const action = id === "tile" ? { onPress: tileButtons[a.id] } : current[id]?.actions?.[Number(i)];
      if (action?.onPress) action.onPress();
      else if (++a.tries < 20) left.push(a);
    }
    pendingActions = left;
  }
  var ready = false;
  var waiting = false;
  rt.afterStep(() => {
    if (!ready) {
      if (!waiting) {
        waiting = true;
        Promise.all(loading).then(() => ready = true);
      }
    } else {
      if (!smsStarted && !scanning && smsListeners.length) {
        smsStarted = true;
        scanSms();
      }
      if (!eventsStarted && !eventsScanning && eventListeners.length) {
        eventsStarted = true;
        scanEvents();
      }
      tickClock();
      runDueJobs();
      reconcile();
      reconcileTile();
      reconcileViews();
      runActions();
      reconcile();
      reconcileTile();
      reconcileViews();
      scheduleClock();
    }
    for (const [key, data2] of unsaved) store.set(key, data2());
    unsaved.clear();
  });

  // sdk/motion.ts
  var g2 = globalThis;
  var rt2 = g2.rucgo;
  var Derived = class {
    map(from, to, options) {
      if (from.length < 2 || from.length !== to.length) throw new Error("map 的两个区间要一样长，至少两个数");
      for (let i = 1; i < from.length; i++) if (from[i] <= from[i - 1]) throw new Error("map 的第一个区间要从小到大");
      return wire({ $x: this, in: from, out: to, ...options?.extend ? { extend: true } : {} });
    }
  };
  var MotionValue = class extends Derived {
    constructor(id, initial) {
      super();
      this.$m = id;
      this.v = initial;
    }
    /**
     * 动到 target，接着现在的位置和速度走。给一串数就依次经过：x.to([0, -8, 8, 0], { duration: 300 })。
     * 到了交回 true；中途被别的 to、set 或手指接管交回 false。
     */
    to(target, move) {
      return rt2.call("ui.motion", { id: this.$m, v: this.v, to: target, ...move });
    }
    /** 直接换成这个数，不带动画。 */
    set(value) {
      rt2.call("ui.motion", { id: this.$m, v: this.v, set: value });
    }
    /** 此刻的数。 */
    get() {
      return rt2.call("ui.motion", { id: this.$m, v: this.v });
    }
  };
  function wire(fields) {
    return Object.assign(new Derived(), fields);
  }
  var nextId = 1;
  function motion(initial, site) {
    return rt2.keep(() => new MotionValue("m" + nextId++, initial), site);
  }
  function follow(value, ...rest) {
    const move = rest[0] !== null && typeof rest[0] === "object" ? rest[0] : void 0;
    const kept = rt2.keep(() => ({ m: new MotionValue("m" + nextId++, value), at: value }), rt2.site(rest, 0));
    if (kept.at !== value) {
      kept.at = value;
      kept.m.to(value, move);
    }
    return kept.m;
  }
  var clock2 = wire({ $clock: 0 });
  function frame(inputs, fn) {
    const src = String(fn);
    let run2 = compiled.get(src);
    if (!run2) {
      run2 = new Function("__memo", "__lazy", '"use strict"; return (' + src + ")")((_, __, f) => f);
      compiled.set(src, run2);
    }
    const now = {};
    for (const k in inputs) now[k] = peek(inputs[k]);
    let v;
    try {
      v = run2(now);
    } catch (e) {
      const name = e?.name === "ReferenceError" ? /^'?([\w$]+)'? is not defined/.exec(e.message)?.[1] : void 0;
      throw name ? new Error(`frame 的函数用不了外面的 ${name}：把它写进第一个参数，如 frame({ …, ${name} }, …)`) : e;
    }
    if (typeof v !== "number" && typeof v !== "string") throw new Error("frame 的函数要交回数字或文字");
    return wire({ $f: src, a: inputs, v });
  }
  var compiled = /* @__PURE__ */ new Map();
  function peek(x) {
    if (x === null || typeof x !== "object") return x;
    if ("v" in x) return x.v;
    if (!x.$x) return 0;
    const at = peek(x.$x);
    const { in: from, out: to } = x;
    let i = 1;
    while (i < from.length - 1 && at > from[i]) i++;
    let t = (at - from[i - 1]) / (from[i] - from[i - 1]);
    if (!x.extend) t = Math.min(1, Math.max(0, t));
    return typeof to[i] === "number" ? to[i - 1] + (to[i] - to[i - 1]) * t : to[t < 0.5 ? i - 1 : i];
  }

  // sdk/ui.ts
  var { h, Fragment } = globalThis;
  var native = (name) => name;
  var press = ({ to, ...p }) => to ? { ...p, onPress: () => open(to) } : p;
  var refresh = state({ pending: 0 });
  function Page({ actions, children, onRefresh, footer, ...props }) {
    const pull = onRefresh && (() => {
      refresh.pending++;
      Promise.resolve(onRefresh()).finally(() => refresh.pending--);
    });
    return h("Page", {
      ...props,
      actions: actions?.map(press),
      footer: footer && press(footer),
      onRefresh: pull,
      refreshing: refresh.pending > 0
    }, children);
  }
  function Section({ empty, onMove, children, ...props }) {
    const kids = [].concat(children ?? []).flat(Infinity).filter((c) => c != null && c !== false && c !== true);
    if (kids.length === 0) return empty ? h("Message", { kind: "empty", text: empty }) : null;
    return h("Section", { ...props, onMove: onMove && (([from, to]) => onMove(from, to)) }, kids);
  }
  function Row(props) {
    const p = {};
    for (const k in props) if (k !== "meta" && k !== "expanded" && k !== "children" && k !== "to") p[k] = props[k];
    const { meta, to } = props;
    if (to) p.onPress = () => open(to);
    if (meta !== void 0) p.meta = Array.isArray(meta) ? meta.filter(Boolean).join("  ") || void 0 : meta;
    const row = h("Row", p);
    if (!props.expanded) return row;
    const kids = [].concat(props.children ?? []).flat(Infinity);
    if (kids.length === 0) return row;
    const actions = kids.map((c) => c && c.type === Button && c.props.flex === void 0 ? { ...c, props: { ...c.props, flex: 1 } } : c);
    return h("Stack", { gap: "s" }, row, h("Stack", { dir: "row", gap: "s", pad: "m" }, actions));
  }
  function Field(props) {
    return h("Field", props);
  }
  var Search = native("Search");
  function Choice({ options, ...props }) {
    return h("Choice", { ...props, options: options.map((o) => typeof o === "string" ? { value: o, label: o } : o) });
  }
  function Segmented({ options, ...props }) {
    const list = Array.isArray(options) ? options : Object.entries(options).map(([value, label]) => ({ value, label }));
    return h("Segmented", { ...props, options: list });
  }
  var Tabs = native("Tabs");
  function Chips({ options, ...props }) {
    const list = Array.isArray(options) ? options : Object.entries(options).map(([value, label]) => ({ value, label }));
    return h("Chips", { ...props, options: list });
  }
  function Button({ children, ...props }) {
    return h("Button", press(props), children);
  }
  var Loading = native("Loading");
  function Loaded({ value, children }) {
    const render = Array.isArray(children) ? children[0] : children;
    const access = __refusal(value.error);
    const error = access ? h("Message", { kind: "info", text: value.error, actionLabel: "允许", onAction: () => access.request().then((s2) => {
      if (s2 === "granted") value.reload();
    }) }) : value.error && h("Message", { kind: "error", text: value.error, actionLabel: "重试", onAction: value.reload });
    if (value.data == null) return value.error ? error : h("Loading", {});
    return h(Fragment, {}, error || null, render(value.data));
  }
  var Link = (props) => h("Link", press(props));
  var Toggle = native("Toggle");
  var Slider = native("Slider");
  var Stat = native("Stat");
  var Progress = native("Progress");
  var Checklist = native("Checklist");
  var Chart = native("Chart");
  var Ring = native("Ring");
  var Badge = native("Badge");
  var Message = native("Message");
  var Menu = native("Menu");
  var IconButton = native("IconButton");
  var LoadMore = native("LoadMore");
  var AskRemi = native("AskRemi");
  var Stack = native("Stack");
  var Grid = native("Grid");
  var Box = native("Box");
  var Text = native("Text");
  var Icon = native("Icon");
  var Image = native("Image");
  var Spacer = native("Spacer");
  var Scroll = native("Scroll");
  var Gesture = native("Gesture");
  var Motion = native("Motion");
  var Layers = native("Layers");
  function Canvas({ height, label, children }) {
    const render = Array.isArray(children) && children.length === 1 ? children[0] : children;
    const size = state({ w: 0 });
    if (typeof render !== "function") return h("Canvas", { height, label }, children);
    return h("Canvas", { height, label, onLayout: (w) => size.w = w }, size.w ? render({ w: size.w, h: height }) : null);
  }
  var Rect = native("Rect");
  var Circle = native("Circle");
  var Segment = native("Segment");
  var Path = native("Path");
  var Label = native("Label");
  var Picture = native("Picture");
  var VirtualList = globalThis.VirtualList;
  var Tile = native("Tile");
  var Line = native("Line");
  function List({ items, children, more, flex }) {
    const render = Array.isArray(children) ? children[0] : children;
    return h("List", {
      flex,
      // 不知道最后放得下几行：每种「没放下几件」的说法都先算好，由 App 挑。
      more: more ? items.map((_, i) => more(items.length - i)) : void 0
    }, items.map((item, i) => render(item, i)));
  }
  for (const [name, fn] of Object.entries({ Page, Section, Row, Field, Chips, Choice, Link, Segmented, Button, Loaded, List })) fn.$ui = name;

  // examples/flashcards/App.tsx
  var __LZ0 = ["label"];
  var __LZ1 = ["text"];
  var __LZ2 = ["value"];
  var data = stored("words", {
    queue: [
      { id: "w1", text: "resilient", meaning: "有韧性的，能很快恢复的" },
      { id: "w2", text: "ambiguous", meaning: "模棱两可的" },
      { id: "w3", text: "meticulous", meaning: "一丝不苟的" },
      { id: "w4", text: "pragmatic", meaning: "务实的" },
      { id: "w5", text: "inevitable", meaning: "不可避免的" }
    ],
    known: 0,
    wave: true
  });
  var OUT = 420;
  function answer(known) {
    const [first, ...rest] = data.queue;
    data.queue = known ? rest : [...rest, first];
    if (known) data.known++;
  }
  function TopCard({ word }) {
    const x = motion(0, "App.tsx:38:13");
    const s2 = state({ back: false }, "App.tsx:39:13");
    const turn = follow(s2.back ? 180 : 0, { spring: "gentle" }, "App.tsx:40:16");
    const press2 = motion(0, "App.tsx:41:17");
    const done = __memo("App.tsx:0", [x], async (known) => {
      if (await x.to(known ? OUT : -OUT, { duration: 180, curve: "exit" })) answer(known);
    });
    return /* @__PURE__ */ __h(
      Gesture,
      {
        press: press2,
        onTap: __memo("App.tsx:1", [s2], () => s2.back = !s2.back),
        drag: { x, onEnd: __memo("App.tsx:2", [done, x], (e) => Math.abs(e.x + e.vx * 0.2) > 110 ? done(e.x + e.vx * 0.2 > 0) : x.to(0)) }
      },
      /* @__PURE__ */ __h(
        Motion,
        {
          x,
          rotate: x.map([-OUT, OUT], [-16, 16], { extend: true }),
          scale: press2.map([0, 1], [1, 0.98])
        },
        /* @__PURE__ */ __h(Layers, null, /* @__PURE__ */ __h(Face, { x, rotateY: turn, opacity: turn.map([89, 90], [1, 0]) }, /* @__PURE__ */ __h(Text, { role: "headlineLarge", align: "center" }, word.text)), /* @__PURE__ */ __h(Face, { x, rotateY: turn.map([0, 180], [-180, 0]), opacity: turn.map([89, 90], [0, 1]) }, /* @__PURE__ */ __h(Text, { role: "titleLarge", align: "center" }, word.meaning)))
      )
    );
  }
  function Face({ x, rotateY, opacity, children }) {
    return /* @__PURE__ */ __h(Motion, { rotateY, opacity, radius: 20, height: 220, bg: x.map([-OUT, 0, OUT], ["warning", "surface", "positive"]) }, /* @__PURE__ */ __h(Layers, { height: 220, align: "center" }, children));
  }
  function Deck() {
    const shown = data.queue.slice(0, 3);
    return /* @__PURE__ */ __h(Layers, { height: 260 }, shown.map(__memo("App.tsx:3", [], (w, i) => /* @__PURE__ */ __h(Motion, { key: w.id, y: i * 14, scale: 1 - i * 0.05, opacity: i === 2 ? 0.6 : 1, from: { y: 40, opacity: 0 } }, i === 0 ? /* @__PURE__ */ __h(TopCard, { word: w }) : /* @__PURE__ */ __h(Motion, { height: 220, radius: 20, bg: "surface" })))).reverse());
  }
  function Progress2() {
    const total = data.known + data.queue.length;
    const level = follow(total ? data.known / total : 0, { spring: "gentle" }, "App.tsx:98:17");
    return /* @__PURE__ */ __h(Canvas, { $lazy: __LZ0, height: 96, label: __lazy(() => `已记住 ${data.known} 个，共 ${total} 个`) }, __memo("App.tsx:5", [level, total], ({ w, h: h2 }) => /* @__PURE__ */ __h(__Fragment, null, /* @__PURE__ */ __h(
      Path,
      {
        tone: "accent",
        opacity: 0.16,
        d: frame({ t: clock2, level, w, h: h2 }, __memo("App.tsx:4", [], ({ t, level: level2, w: w2, h: h3 }) => {
          const y = h3 - level2 * (h3 - 16) - 8;
          let d = `M0 ${h3}`;
          for (let i = 0; i <= 24; i++) d += ` L${w2 * i / 24} ${(y + Math.sin(i / 3 + t * 2) * 5).toFixed(1)}`;
          return d + ` L${w2} ${h3} Z`;
        }))
      }
    ), /* @__PURE__ */ __h(Label, { $lazy: __LZ1, x: w / 2, y: h2 / 2, align: "center", valign: "middle", role: "headlineSmall", text: __lazy(() => `${data.known} / ${total}`) }))));
  }
  function App() {
    return /* @__PURE__ */ __h(Page, { title: "单词卡" }, data.queue.length ? /* @__PURE__ */ __h(Deck, null) : /* @__PURE__ */ __h(Message, { kind: "empty", text: "都记住了" }), data.queue.length > 0 && /* @__PURE__ */ __h(Grid, { columns: 2, gap: "m" }, /* @__PURE__ */ __h(Button, { onPress: __memo("App.tsx:6", [], () => answer(false)) }, "再看一遍"), /* @__PURE__ */ __h(Button, { onPress: __memo("App.tsx:7", [], () => answer(true)) }, "记住了")), data.wave && /* @__PURE__ */ __h(Progress2, null), /* @__PURE__ */ __h(Section, null, /* @__PURE__ */ __h(Toggle, { $lazy: __LZ2, label: "显示进度", value: __lazy(data, "wave"), onChange: __memo("App.tsx:8", [], (v) => data.wave = v) })));
  }
  return __toCommonJS(App_exports);
})();
globalThis.App = (__app || {}).default;
