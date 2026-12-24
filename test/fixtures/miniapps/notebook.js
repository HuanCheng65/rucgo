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

  // examples/notebook/App.tsx
  var App_exports = {};
  __export(App_exports, {
    default: () => Home,
    past: () => past,
    read: () => read,
    write: () => write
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
  function confirm(options) {
    return rt.dialog({
      title: options.title,
      message: options.message,
      confirm: options.action,
      cancel: options.cancel ?? "取消",
      destructive: options.destructive
    });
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
  var files = {
    list: async (folder) => (await call("files.list@1", { folder })).map((f) => ({
      ...f,
      modified: new Date(f.modified)
    })),
    /** 读文字；没有这个文件是 null。 */
    read: (path) => call("files.read@1", { path }),
    readBytes: async (path) => {
      const text = await call("files.read@1", { path, as: "base64" });
      return text === null ? null : Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
    },
    /** 写一个文件，已有的整个换掉。 */
    write: (path, content) => call(
      "files.write@1",
      typeof content === "string" ? { path, text: content } : { path, base64: btoa(Array.from(content, (b) => String.fromCharCode(b)).join("")) }
    ),
    /** 删掉一个文件或整个文件夹。 */
    remove: (path) => call("files.remove@1", { path }),
    /** 找字：几个词用空格分开，要同时出现在一行里。 */
    search: (query, options = {}) => call("files.search@1", { query, ...options })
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
  var exchanges = async (p) => (await p).map((e) => ({ ...e, at: new Date(e.at) }));
  var conversations = {
    /** 各段对话，最近的在前。limit 最多 100，默认 20。 */
    list: async (options = {}) => (await call("remi.conversations.list@1", options)).map((c) => ({
      ...c,
      started: new Date(c.started),
      updated: new Date(c.updated)
    })),
    /** 一段对话里的各问各答，按先后。 */
    read: (id) => exchanges(call("remi.conversations.read@1", { id })),
    /** 几个词用空格分开，要出现在同一问里。最近的在前。 */
    search: (query, options = {}) => exchanges(call("remi.conversations.search@1", { query, ...options }))
  };
  var DAY = 864e5;
  var asDate = (d) => d instanceof Date ? d : new Date(d);
  var pad = (n) => String(n).padStart(2, "0");
  var startOfDay = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate());
  var days = {
    /** 从 d 到现在过了几天（带小数）。 */
    since: (d) => (Date.now() - asDate(d).getTime()) / DAY,
    /** d 是今天之后第几天：今天 0、明天 1、昨天 -1。 */
    from: (d, now = /* @__PURE__ */ new Date()) => Math.round((+startOfDay(asDate(d)) - +startOfDay(now)) / DAY),
    /** 截止时间写给人看：今天 18:00 前、明天前、12月13日前、已过期。没有截止是 null。 */
    due(d, now = /* @__PURE__ */ new Date()) {
      if (d == null) return null;
      const at = asDate(d);
      const n = days.from(at, now);
      const time = at.getHours() === 23 && at.getMinutes() === 59 ? "" : ` ${pad(at.getHours())}:${pad(at.getMinutes())}`;
      if (at < now) return "已过期";
      if (n === 0) return time ? `今天${time} 前` : "今天前";
      if (n === 1) return time ? `明天${time} 前` : "明天前";
      return `${at.getMonth() + 1}月${at.getDate()}日前`;
    },
    /** d 那天的某个钟点：days.at(deadline, '18:00')。 */
    at(d, hhmm) {
      const day = asDate(d);
      const [h2, m] = hhmm.split(":").map(Number);
      return new Date(day.getFullYear(), day.getMonth(), day.getDate(), h2, m);
    }
  };
  var WEEKDAYS = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"];
  function group(text) {
    const [int, frac] = text.split(".");
    const grouped = int.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
    return frac == null ? grouped : `${grouped}.${frac}`;
  }
  var format = {
    /** 金额（元）：12.5 → ¥12.50，1234 → ¥1,234.00，-16.8 → -¥16.80。存的是分就先除以 100。sign: 正数带 +。 */
    money(yuan, { sign = false } = {}) {
      const abs = group(Math.abs(yuan).toFixed(2));
      return `${yuan < 0 ? "-" : sign && yuan > 0 ? "+" : ""}¥${abs}`;
    },
    /** 数：千分位，最多 digits 位小数（默认 2），末尾的 0 去掉。1234.50 → 1,234.5。 */
    number(n, digits = 2) {
      const fixed = Math.abs(n).toFixed(digits).replace(/(\.\d*?)0+$/, "$1").replace(/\.$/, "");
      return (n < 0 && Number(fixed) !== 0 ? "-" : "") + group(fixed);
    },
    /** 比例写成百分数：0.62 → 62%，digits 是小数位（默认 0）。 */
    percent(ratio, digits = 0) {
      return `${format.number(ratio * 100, digits)}%`;
    },
    /** 日期：12月13日；不是今年的写年份 2025年12月13日。 */
    date(d, now = /* @__PURE__ */ new Date()) {
      const at = asDate(d);
      const md = `${at.getMonth() + 1}月${at.getDate()}日`;
      return at.getFullYear() === now.getFullYear() ? md : `${at.getFullYear()}年${md}`;
    },
    /** 日期加钟点：今天 18:00、明天 08:30、昨天 21:10、12月13日 18:00。 */
    time(d, now = /* @__PURE__ */ new Date()) {
      const at = asDate(d);
      const clock3 = `${pad(at.getHours())}:${pad(at.getMinutes())}`;
      const n = days.from(at, now);
      const day = n === 0 ? "今天" : n === 1 ? "明天" : n === -1 ? "昨天" : format.date(at, now);
      return `${day} ${clock3}`;
    },
    /** 钟点：18:00。 */
    clock(d) {
      const at = asDate(d);
      return `${pad(at.getHours())}:${pad(at.getMinutes())}`;
    },
    /** 星期：周三。 */
    weekday(d) {
      return WEEKDAYS[asDate(d).getDay()];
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
  var isObject = (v) => v != null && typeof v === "object" && !Array.isArray(v) && !(v instanceof Date);
  var loading = [];
  var storedCells = /* @__PURE__ */ new Map();
  g.__surfaceSet = (key, json) => storedCells.get(key)?.(JSON.parse(json));
  var unsaved = /* @__PURE__ */ new Map();
  function stored(key, initial, options = {}) {
    let ready2 = false;
    const save2 = () => {
      const data = JSON.parse(JSON.stringify(cell.raw));
      return options.version ? { $v: options.version, data } : data;
    };
    const cell = rt.reactive(structuredCopy(initial), {
      gate: () => ready2 ? null : promise,
      onChange: () => unsaved.set(key, save2)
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
      const after2 = eventCursors[l.key];
      const r = await call(name, { after: after2, filter: l.filter ?? void 0, limit: 100 });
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
  var cards = 0;
  function cardOf(card) {
    if (!card) return void 0;
    const point = `remi.card:${cards++}`;
    wraps.set(point, (value) => card(value));
    if (surface) g.__reg("wrap", point, (props) => renderWrap(point, props, []) ?? null);
    return point;
  }
  function action(options, run2) {
    const fn = async (input) => run2(options.input.parse(input, "参数"));
    return Object.assign(fn, { kind: "action", consequence: options.consequence ?? "local", run: run2, ...options, card: cardOf(options.card) });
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
  function wrap(point, fn) {
    const again = wraps.has(point);
    wraps.set(point, fn);
    if (again) return void twice.add(point);
    declarations.wraps.push(point);
    if (point.startsWith("page.")) return rt.page(point, ({ data }) => wraps.get(point)(data, Original));
    if (surface) g.__reg("wrap", point, (props) => renderWrap(point, props, []) ?? null);
  }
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
  function after(name, fn) {
    declarations.hooks.push({ kind: "after", name });
    hooks.push((args, result) => fn(result, args));
  }
  function replace(id) {
    declarations.replaces.push(id);
  }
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
      const action2 = id === "tile" ? { onPress: tileButtons[a.id] } : current[id]?.actions?.[Number(i)];
      if (action2?.onPress) action2.onPress();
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

  // examples/notebook/App.tsx
  var __LZ0 = ["value"];
  var __LZ1 = ["value"];
  var __LZ2 = ["value"];
  var __LZ3 = ["title", "meta"];
  replace("remi.memory");
  var topics = stored("topics", []);
  var settings = stored("settings", { on: true });
  var fileOf = (name) => `topics/${name.replace(/[\\/:*?"<>|.\s]+/g, "_")}.md`;
  var find = (name) => topics.find((t) => t.name === name);
  async function save(name, summary, content) {
    await files.write(fileOf(name), content);
    const topic = { name, summary, updated: (/* @__PURE__ */ new Date()).toISOString() };
    const i = topics.findIndex((t) => t.name === name);
    if (i < 0) topics.push(topic);
    else topics[i] = topic;
  }
  async function remove(name) {
    const i = topics.findIndex((t) => t.name === name);
    if (i < 0) return;
    topics.splice(i, 1);
    await files.remove(fileOf(name));
  }
  var read = action(
    {
      describe: "读一篇主题文档的全文。<topics> 里只有一句话的说明，要用到细节时先读。",
      input: s.object({ topic: s.string("<topics> 里的主题名") }),
      output: s.object({ content: s.string() }),
      always: true
    },
    async ({ topic }) => {
      const content = find(topic) && await files.read(fileOf(topic));
      if (content == null) throw new Error(`没有「${topic}」这个主题，现有：${topics.map((t) => t.name).join("、") || "无"}`);
      return { content };
    }
  );
  var write = action(
    {
      describe: "新建或改写一篇主题文档。改写要先读出全文，交回改好的整篇；同一件事只写在一个主题里。",
      input: s.object({
        topic: s.string("主题名，如「自习」"),
        summary: s.string("一句话说明里面有什么，30 字以内"),
        content: s.string("整篇正文，Markdown")
      }),
      output: s.object({ topics: s.number("现在有几个主题") }),
      always: true
    },
    async ({ topic, summary, content }) => {
      await save(topic, summary, content);
      return { topics: topics.length };
    }
  );
  var past = action(
    {
      describe: "在以前的对话里找用户说过的话和当时的回答。",
      input: s.object({ query: s.string("几个词，空格分开，要同时出现") }),
      output: s.object({ found: s.list({ at: s.string(), question: s.string(), answer: s.string() }) }),
      always: true
    },
    async ({ query }) => ({
      found: (await conversations.search(query, { limit: 5 })).map((e) => ({
        at: format.time(e.at),
        question: e.question,
        answer: e.answer
      }))
    })
  );
  after(
    "agent.prompt.opening@1",
    (blocks) => settings.on ? [
      ...blocks,
      {
        tag: "topics",
        text: topics.map((t) => `${t.name}：${t.summary}`).join("\n") || "还没有主题。",
        facts: Object.fromEntries(topics.map((t) => [t.name, { label: `主题 ${t.name}`, value: t.summary }]))
      }
    ] : blocks
  );
  after(
    "agent.prompt.session@1",
    (prompt) => settings.on ? {
      ...prompt,
      system: [
        ...prompt.system,
        {
          id: "topics_use",
          text: `<topics_use>
- <topics> 是你按主题写下的关于用户的文档，每行是主题名和一句说明。办理和回答前看有没有相关的，有就先读全文。
- 用户说到以后还用得上、学校系统里查不到的事，写进对应的主题；课表、余额、成绩随时能查，不写。
</topics_use>
`
        }
      ]
    } : prompt
  );
  wrap("remi.settings@1", () => /* @__PURE__ */ __h(Section, { title: "主题记忆" }, /* @__PURE__ */ __h(Toggle, { $lazy: __LZ0, label: "使用主题记忆", value: __lazy(settings, "on"), onChange: (on) => settings.on = on }), /* @__PURE__ */ __h(Row, { $lazy: __LZ1, title: "主题", value: __lazy(() => `${topics.length} 个`), onPress: () => open(Home) })));
  function Document({ name }) {
    const text = resource(() => files.read(fileOf(name)), "App.tsx:124:16");
    const draft = state({ text: null }, "App.tsx:125:17");
    return /* @__PURE__ */ __h(
      Page,
      {
        title: name,
        footer: {
          label: "保存",
          disabled: draft.text === null,
          onPress: __memo("App.tsx:0", [name, draft], async () => {
            await save(name, find(name)?.summary ?? name, draft.text ?? "");
            back();
          })
        }
      },
      /* @__PURE__ */ __h(Loaded, { value: text }, __memo("App.tsx:2", [draft], (content) => /* @__PURE__ */ __h(Section, null, /* @__PURE__ */ __h(Field, { $lazy: __LZ2, type: "text", label: "正文", lines: 8, value: __lazy(() => draft.text ?? content ?? ""), onChange: __memo("App.tsx:1", [draft], (v) => draft.text = v) }))))
    );
  }
  function Home() {
    return /* @__PURE__ */ __h(Page, { title: "主题记忆" }, /* @__PURE__ */ __h(Section, { empty: "Remi 记下的事会按主题列在这里" }, topics.map(__memo("App.tsx:5", [], (t) => /* @__PURE__ */ __h(
      Row,
      {
        $lazy: __LZ3,
        key: t.name,
        title: __lazy(t, "name"),
        meta: __lazy(t, "summary"),
        onPress: __memo("App.tsx:3", [t], () => open(Document, { name: t.name })),
        swipe: [
          {
            label: "删除",
            onPress: __memo("App.tsx:4", [t], async () => {
              if (await confirm({ title: `删除「${t.name}」？`, message: "删除后不能恢复", action: "删除" })) await remove(t.name);
            })
          }
        ]
      }
    )))));
  }
  return __toCommonJS(App_exports);
})();
globalThis.App = (__app || {}).default;
