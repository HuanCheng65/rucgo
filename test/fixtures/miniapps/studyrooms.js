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

  // examples/studyrooms/App.tsx
  var App_exports = {};
  __export(App_exports, {
    default: () => Home,
    watching: () => watching
  });

  // sdk/schema.ts
  function make(json, parse) {
    return {
      json,
      parse: (v, path = "值") => parse(v, path),
      optional: () => make(
        typeof json === "string" ? `${json}?` : { optional: json },
        (v, path) => v == null ? void 0 : parse(v, path)
      )
    };
  }
  var fail = (path, want) => {
    const e = new Error(`${path}应该是${want}`);
    e.code = "invalid";
    throw e;
  };
  var label = (kind, describe) => describe ? { [kind]: describe } : kind;
  var s = {
    string: (describe) => make(label("string", describe), (v, p) => typeof v === "string" ? v : fail(p, "文字")),
    number: (describe) => make(label("number", describe), (v, p) => typeof v === "number" && isFinite(v) ? v : fail(p, "数字")),
    boolean: (describe) => make(label("boolean", describe), (v, p) => typeof v === "boolean" ? v : fail(p, "是或否")),
    date: (describe) => make(label("date", describe), (v, p) => {
      const d = v instanceof Date ? v : typeof v === "string" || typeof v === "number" ? new Date(v) : null;
      return d && !isNaN(+d) ? d : fail(p, "时间");
    }),
    /** 几个文字选一个：s.oneOf('快递', '外卖', '其他')。 */
    oneOf: (...choices) => make(
      { oneOf: [...choices] },
      (v, p) => typeof v === "string" && choices.includes(v) ? v : fail(p, choices.join("、") + "之一")
    ),
    object: (fields) => make(
      Object.fromEntries(Object.entries(fields).map(([k, f]) => [k, f.json])),
      (v, p) => {
        if (v == null || typeof v !== "object") return fail(p, "对象");
        const out = {};
        for (const [k, f] of Object.entries(fields)) out[k] = f.parse(v[k], `${p}.${k}`);
        return out;
      }
    ),
    list: (item) => {
      const one = "parse" in item ? item : s.object(item);
      return make(
        { list: one.json },
        (v, p) => Array.isArray(v) ? v.map((x, i) => one.parse(x, `${p}[${i}]`)) : fail(p, "列表")
      );
    }
  };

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
  function errorMessage(e) {
    const { code, permission: key } = e ?? {};
    if (code === "not_permitted" && key) refusals.set(e.message, key);
    if (code === "not_signed_in") return "登录已过期，请重新登录";
    if (code === "denied") return "没有使用这项功能的权限";
    if (code === "not_available") return e?.message || "此设备不支持这项功能";
    return e?.message || "无法连接，请稍后重试";
  }
  function resource(load, site) {
    return rt.resource(load, errorMessage, site);
  }
  function effect(fn, site) {
    rt.effect(fn, site);
  }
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
  var back = () => rt.back();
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
  var openPage = (to, params) => call("page.open@1", { to, params });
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
      then: (ok, fail2) => begin().then(ok, fail2),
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
  var spaces = {
    rooms: () => call("spaces.rooms@1"),
    /** 从 from（YYYY-MM-DD，默认今天）起 days 天（默认 7，最多 14）。 */
    slots: (room, { from, days } = {}) => call("spaces.slots@1", { room, from, days }),
    /** 约之前 App 会问用户；用户不同意时拒绝，code 是 declined。 */
    book: (room, date, times) => call("spaces.book@1", { room, date, times }),
    /** 取消一条预约（id 来自 mine，cancellable 为 true 的才能取消）。先问用户。要声明 spaces:book。 */
    cancel: (id) => call("spaces.cancel@1", { id }),
    mine: () => call("spaces.mine@1")
  };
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
      const data = JSON.parse(JSON.stringify(cell.raw));
      return options.version ? { $v: options.version, data } : data;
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
  function channels(spec) {
    declaredChannels = spec;
    declarations.channels = spec;
  }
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
  function notifications(fn) {
    notificationsFn = fn;
    notificationsDirty = true;
  }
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
  function every(minutes, run2) {
    everyJobs.push({ minutes: Math.max(15, minutes), run: run2 });
    declarations.every = Math.min(declarations.every ?? Infinity, Math.max(15, minutes));
  }
  function runNow() {
    return Promise.all(loading).then(() => Promise.all(everyJobs.map((_, i) => runJob(i)))).then(() => {
    });
  }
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
  function tile(fn) {
    tileFn = fn;
    declarations.tile = true;
    tileDirty = true;
  }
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
  function view(get, options) {
    return { kind: "view", get, ...options, card: cardOf(options.card) };
  }
  var cards = 0;
  function cardOf(card) {
    if (!card) return void 0;
    const point = `remi.card:${cards++}`;
    wraps.set(point, (value) => card(value));
    if (surface) g.__reg("wrap", point, (props) => renderWrap(point, props, []) ?? null);
    return point;
  }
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
    for (const [key, data] of unsaved) store.set(key, data());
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
  function wire(fields) {
    return Object.assign(new Derived(), fields);
  }
  var clock2 = wire({ $clock: 0 });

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
    const list = Array.isArray(options) ? options : Object.entries(options).map(([value, label2]) => ({ value, label: label2 }));
    return h("Segmented", { ...props, options: list });
  }
  var Tabs = native("Tabs");
  function Chips({ options, ...props }) {
    const list = Array.isArray(options) ? options : Object.entries(options).map(([value, label2]) => ({ value, label: label2 }));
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

  // examples/studyrooms/watch.ts
  var pad = (n) => String(n).padStart(2, "0");
  var ymd = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
  var startsAt = (w) => {
    const [y, m, d] = w.date.split("-").map(Number);
    const [hh, mm] = w.start.split(":").map(Number);
    return new Date(y, m - 1, d, hh, mm);
  };
  var over = (w, now = /* @__PURE__ */ new Date()) => startsAt(w) <= now;
  function allFree(w, slots) {
    return w.times.every((t) => slots.some((s2) => s2.date === w.date && s2.time === t && s2.free));
  }
  function queries(watches2) {
    const byRoom = /* @__PURE__ */ new Map();
    for (const w of watches2) byRoom.set(w.room, [...byRoom.get(w.room) ?? [], w.date]);
    return [...byRoom].map(([room, dates]) => {
      dates.sort();
      const from = dates[0];
      const span = Math.round((+new Date(dates[dates.length - 1]) - +new Date(from)) / 864e5) + 1;
      return { room, from, days: Math.min(14, span) };
    });
  }
  function contiguous(selected, day) {
    if (selected.length <= 1) return true;
    const order = day.map((s2) => s2.time);
    const idx = selected.map((s2) => order.indexOf(s2.time)).sort((a, b) => a - b);
    return idx.every((v, i) => i === 0 || v === idx[i - 1] + 1);
  }
  function dayLabel(date, now = /* @__PURE__ */ new Date()) {
    const [y, m, d] = date.split("-").map(Number);
    const day = new Date(y, m - 1, d);
    const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const n = Math.round((+day - +today) / 864e5);
    if (n === 0) return "今天";
    if (n === 1) return "明天";
    if (n === 2) return "后天";
    return `${m}月${d}日`;
  }

  // examples/studyrooms/App.tsx
  var __LZ0 = ["level"];
  var __LZ1 = ["label", "value"];
  var __LZ2 = ["title", "value"];
  var __LZ3 = ["text"];
  var __LZ4 = ["text"];
  var __LZ5 = ["empty"];
  var __LZ6 = ["title", "value", "valueTone"];
  var __LZ7 = ["title", "value"];
  var __LZ8 = ["title", "meta", "value"];
  var __LZ9 = ["title", "meta"];
  var __LZ10 = ["reload"];
  var __LZ11 = ["title", "valueTone", "selected"];
  var __LZ12 = ["busy"];
  var watches = stored("watches", []);
  var status = state({ error: null, checkedAt: null, note: null }, "App.tsx:13:16");
  var active = () => watches.filter((w) => w.state !== "booked" && !over(w));
  var booked = () => watches.filter((w) => w.state === "booked" && !over(w));
  async function check() {
    for (const w of watches.filter((w2) => over(w2))) watches.splice(watches.indexOf(w), 1);
    const list = active();
    if (!list.length) return;
    try {
      for (const q of queries(list)) {
        const slots = await spaces.slots(q.room, { from: q.from, days: q.days });
        for (const w of list) if (w.room === q.room) w.state = allFree(w, slots) ? "free" : "waiting";
      }
      status.error = null;
      status.checkedAt = /* @__PURE__ */ new Date();
    } catch (e) {
      status.error = errorMessage(e);
    }
  }
  every(15, check);
  async function book(w) {
    status.note = null;
    try {
      const r = await spaces.book(w.room, w.date, w.times);
      if (r.next === "unfinished") {
        status.note = "有一项预约尚未提交申请表，请先在「我的预约」中处理。";
        return;
      }
      w.state = "booked";
      w.needsForm = r.next === "application";
      if (r.next === "application") w.formId = r.id;
    } catch (e) {
      if (e.code === "declined") return;
      status.note = errorMessage(e);
      await check();
    }
  }
  function remove(w) {
    watches.splice(watches.indexOf(w), 1);
  }
  var when = (w) => `${dayLabel(w.date)} ${w.start}–${w.end}`;
  channels({ free: { name: "空位提醒", kind: "reminder" } });
  notifications(
    () => active().filter((w) => w.state === "free").map((w) => ({
      id: "free-" + w.id,
      channel: "free",
      title: `${w.roomName} 有空位`,
      body: when(w),
      actions: [{ label: "预约", open: true, onPress: () => book(w) }]
    }))
  );
  tile(({ w }) => {
    const free = active().filter((x) => x.state === "free");
    const list = [...free, ...active().filter((x) => x.state === "waiting")];
    if (!list.length) return /* @__PURE__ */ __h(Tile, null, /* @__PURE__ */ __h(Text, { role: "bodySmall", tone: "secondary", text: "暂无空位提醒" }));
    return /* @__PURE__ */ __h(Tile, { $lazy: __LZ0, level: __lazy(() => free.length ? "attention" : "calm") }, w === 1 ? /* @__PURE__ */ __h(Stat, { $lazy: __LZ1, label: __lazy(() => free.length ? "有空位" : "空位提醒"), value: __lazy(() => free.length || list.length) }) : /* @__PURE__ */ __h(List, { items: list, more: (n) => `另有 ${n} 项` }, (x) => /* @__PURE__ */ __h(Line, { $lazy: __LZ2, title: __lazy(x, "roomName"), meta: when(x), value: __lazy(() => x.state === "free" ? "有空位" : null) })));
  });
  var watching = view(
    () => active().map(({ roomName, date, start, end, state: state2 }) => ({ room: roomName, date, start, end, free: state2 === "free" })),
    {
      describe: "成长空间空位提醒",
      type: s.list({ room: s.string(), date: s.string("YYYY-MM-DD"), start: s.string("HH:mm"), end: s.string("HH:mm"), free: s.boolean() })
    }
  );
  function Home() {
    const mine = resource(() => spaces.mine(), "App.tsx:109:16");
    effect(() => {
      runNow();
    }, "App.tsx:111:3");
    const list = active();
    const upcoming = (mine.data ?? []).filter(
      __memo("App.tsx:3", [], (b) => b.periods.some(__memo("App.tsx:0", [], (p) => p.date >= ymd(/* @__PURE__ */ new Date()))) && !booked().some(__memo("App.tsx:2", [b], (w) => w.room === b.room && b.periods.some(__memo("App.tsx:1", [w], (p) => p.date === w.date && p.start === w.start)))))
    );
    return /* @__PURE__ */ __h(
      Page,
      {
        title: "研讨间",
        actions: [{ icon: "add", label: "添加空位提醒", to: Rooms }],
        onRefresh: __memo("App.tsx:4", [mine], () => (mine.reload(), runNow()))
      },
      status.note && /* @__PURE__ */ __h(Message, { $lazy: __LZ3, kind: "info", text: __lazy(status, "note") }),
      status.error && /* @__PURE__ */ __h(Message, { $lazy: __LZ4, kind: "error", text: __lazy(status, "error"), actionLabel: "重试", onAction: runNow }),
      /* @__PURE__ */ __h(Section, { $lazy: __LZ5, title: "空位提醒", empty: __lazy(() => list.length ? void 0 : "暂无空位提醒") }, list.map(__memo("App.tsx:7", [], (w) => /* @__PURE__ */ __h(
        Row,
        {
          $lazy: __LZ6,
          key: w.id,
          title: __lazy(w, "roomName"),
          meta: [when(w), w.building],
          value: __lazy(() => w.state === "free" ? "预约" : "已满"),
          valueTone: __lazy(() => w.state === "free" ? "positive" : "tertiary"),
          onPress: w.state === "free" ? __memo("App.tsx:5", [w], () => book(w)) : void 0,
          swipe: [{ label: "删除", icon: "delete", tone: "accent", onPress: __memo("App.tsx:6", [w], () => remove(w)) }]
        }
      )))),
      !list.length && /* @__PURE__ */ __h(Stack, null, /* @__PURE__ */ __h(Button, { primary: true, icon: "add", to: Rooms }, "添加空位提醒")),
      /* @__PURE__ */ __h(Section, { title: "已预约" }, booked().map(__memo("App.tsx:10", [], (w) => /* @__PURE__ */ __h(
        Row,
        {
          $lazy: __LZ7,
          key: w.id,
          title: __lazy(w, "roomName"),
          meta: [when(w), w.building],
          value: __lazy(() => w.needsForm ? "待提交申请表" : void 0),
          valueTone: "warning",
          onPress: w.needsForm && w.formId ? __memo("App.tsx:8", [w], () => openPage("spaces.application", { room: w.room, id: w.formId })) : void 0,
          swipe: [{ label: "移除", tone: "secondary", onPress: __memo("App.tsx:9", [w], () => remove(w)) }]
        }
      ))), upcoming.map(__memo("App.tsx:11", [], (b) => /* @__PURE__ */ __h(Row, { $lazy: __LZ8, key: "m" + b.id, title: __lazy(b, "name"), meta: __lazy(b, "text"), value: __lazy(b, "status") }))))
    );
  }
  var DISCUSSION = "小型研讨室";
  function Rooms() {
    const rooms = resource(() => spaces.rooms(), "App.tsx:158:17");
    const filter = state({ kind: "discussion" }, "App.tsx:159:18");
    const kind = filter.kind;
    return /* @__PURE__ */ __h(Page, { title: "选择房间", onRefresh: rooms.reload }, /* @__PURE__ */ __h(Chips, { value: kind, onChange: __memo("App.tsx:12", [filter], (v) => filter.kind = v), options: { discussion: "研讨室", all: "全部" } }), /* @__PURE__ */ __h(Loaded, { value: rooms }, __memo("App.tsx:19", [kind], (all) => {
      const shown = all.filter(__memo("App.tsx:13", [kind], (r) => kind === "all" || r.category === DISCUSSION));
      return [...new Set(shown.map(__memo("App.tsx:14", [], (r) => r.building)))].map(__memo("App.tsx:18", [shown, kind], (b) => /* @__PURE__ */ __h(Section, { key: b, title: b }, shown.filter(__memo("App.tsx:15", [b], (r) => r.building === b)).map(__memo("App.tsx:17", [kind], (r) => /* @__PURE__ */ __h(
        Row,
        {
          $lazy: __LZ9,
          key: r.id,
          title: __lazy(r, "name"),
          meta: __lazy(() => [kind === "all" ? r.category : null, `${r.capacity} 人`]),
          onPress: __memo("App.tsx:16", [r], () => open(Times, { room: r }))
        }
      ))))));
    })));
  }
  function Times({ room }) {
    const slots = resource(() => spaces.slots(room.id, { days: 7 }), "App.tsx:182:17");
    return /* @__PURE__ */ __h(Page, { title: room.name, onRefresh: slots.reload }, /* @__PURE__ */ __h(Loaded, { value: slots }, __memo("App.tsx:20", [room, slots], (list) => /* @__PURE__ */ __h(Pick, { $lazy: __LZ10, room, slots: list, reload: __lazy(slots, "reload") }))));
  }
  function Pick({ room, slots, reload }) {
    const ui = state({ date: null, picked: [], busy: false }, "App.tsx:191:14");
    const { picked } = ui;
    const dates = [...new Set(slots.filter(__memo("App.tsx:21", [], (s2) => !over(s2))).map(__memo("App.tsx:22", [], (s2) => s2.date)))];
    const date = ui.date && dates.includes(ui.date) ? ui.date : dates[0] ?? ymd(/* @__PURE__ */ new Date());
    const day = slots.filter(__memo("App.tsx:23", [date], (s2) => s2.date === date && !over(s2)));
    const chosen = day.filter(__memo("App.tsx:24", [picked], (s2) => picked.includes(s2.time)));
    const ok = chosen.length > 0 && contiguous(chosen, day);
    const free = ok && chosen.every(__memo("App.tsx:25", [], (s2) => s2.free));
    const draft = __memo("App.tsx:27", [room, date, chosen, free], () => ({
      id: `${room.id}-${date}-${chosen[0].time}-${Date.now()}`,
      room: room.id,
      roomName: room.name,
      building: room.building,
      date,
      times: chosen.map(__memo("App.tsx:26", [], (s2) => s2.time)),
      start: chosen[0].start,
      end: chosen[chosen.length - 1].end,
      state: free ? "free" : "waiting"
    }));
    const toggle = __memo("App.tsx:29", [ui, picked], (t) => ui.picked = picked.includes(t) ? picked.filter(__memo("App.tsx:28", [t], (x) => x !== t)) : [...picked, t]);
    const pickDate = __memo("App.tsx:30", [ui], (d) => {
      ui.date = d;
      ui.picked = [];
    });
    const watch = __memo("App.tsx:31", [draft], async () => {
      watches.push(draft());
      await permission("notify").request();
      back();
      back();
    });
    const bookNow = __memo("App.tsx:32", [draft, ui, reload], async () => {
      const w = draft();
      watches.push(w);
      ui.busy = true;
      await book(w);
      ui.busy = false;
      if (w.state === "booked") {
        back();
        back();
      } else {
        remove(w);
        ui.picked = [];
        reload();
      }
    });
    const label2 = __memo("App.tsx:33", [], (s2) => s2.free ? "可预约" : s2.opensOn ? `${dayLabel(s2.opensOn)}开放` : "已满");
    return /* @__PURE__ */ __h(__Fragment, null, /* @__PURE__ */ __h(Chips, { value: date, onChange: pickDate, options: dates.map(__memo("App.tsx:34", [], (d) => ({ value: d, label: dayLabel(d) }))) }), /* @__PURE__ */ __h(Section, { empty: "当天暂无可选时段" }, day.map(__memo("App.tsx:36", [label2, picked, toggle], (s2) => /* @__PURE__ */ __h(
      Row,
      {
        $lazy: __LZ11,
        key: s2.time,
        title: __lazy(() => `${s2.start}–${s2.end}`),
        value: label2(s2),
        valueTone: __lazy(() => s2.free ? "positive" : "tertiary"),
        selected: __lazy(() => picked.includes(s2.time)),
        onPress: __memo("App.tsx:35", [toggle, s2], () => toggle(s2.time))
      }
    )))), chosen.length > 0 && !ok && /* @__PURE__ */ __h(Message, { kind: "info", text: "请选择连续的时段" }), ok && /* @__PURE__ */ __h(Stack, { gap: "s" }, free ? /* @__PURE__ */ __h(Button, { $lazy: __LZ12, primary: true, busy: __lazy(ui, "busy"), onPress: bookNow }, "预约") : /* @__PURE__ */ __h(Button, { primary: true, onPress: watch }, "有空位时提醒")));
  }
  return __toCommonJS(App_exports);
})();
globalThis.App = (__app || {}).default;
