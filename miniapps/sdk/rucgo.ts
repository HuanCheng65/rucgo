// RUCGo 迷你应用 SDK。应用里 `import { … } from 'rucgo'`。
//
// 一个应用通常就是一个 App.tsx：
//   stored('key', 初始值)           存在本机的数据，深层响应式：直接改，用到的地方自动刷新
//   state(初始值)                    不存盘的状态（模块顶层各页共用；组件里是组件自己的）
//   computed(() => …)                从数据算的值，记住结果，数据变了才重算
//   resource(() => 取数)             异步取来的数据（加载中、出错、重试），用到的数据变了自动重取
//   普通函数                         改数据（页面、通知按钮、短信、以后的 Remi 都调它们）
//   on('card.trade', 筛选, 处理)      有新记录、状态变了时（流水、通知、成绩、预约、申请、报修、短信）
//   history('dorm.power', { days })   电量、余额这几天的读数
//   channels({ key: {name, kind} })  这个应用的通知渠道（系统通知设置里可以一条条关）
//   notifications(() => [...])       通知栏此刻该有的通知，数据变了自动重算
//   tile(({ w, h }) => <Tile>…)       「今天」页上的磁贴，每种尺寸算一份，数据变了自动重算
//   every(30, async () => …)         隔一阵跑一次（App 没开着也跑，最短 15 分钟，夜里不跑）
//   now('day') / now('second')       此刻的时间：到了下一天、下一秒，用到它的地方自动重算
//   format.money(12.5) / format.time(d)   钱、数、日期写给人看（¥12.50、12月13日 18:00、周三）
//   setTimeout / setInterval          应用开着时才走；应用关着时到点的事用带 at 的通知
//   export default function Home()   首页；其他页面也是组件，open(Settings) 打开
//   openPage('timetable')            打开 RUCGo 自己的页面（课表、成绩、要交的申请表……）
//   ai`从 ${text} 里找取件码`.as(s.string())   调用户配的模型；ai.generate / ai.chat 见下
//   media.pick()                      让用户选图，<Image src={'media:' + id} />、image(id) 交给模型
//
// 底下的能力（store、notify、sms、clipboard、places、spaces 和学校数据）也可以直接调，都返回 Promise。失败时
// 拒绝，错误带 code：not_signed_in、needs_verification、not_available、school_error、not_permitted、declined、denied、
// limited、retired、invalid、failed。
//
// 用户的数据第一次用到时 App 会弹窗问，Promise 等用户选完再继续；没有允许是 not_permitted，见 permission()。

/// <reference path="./jsx.d.ts" />

interface Runtime {
  call(name: string, args?: unknown, onEmit?: (data: any) => void): Promise<any>;
  onNotificationAction(fn: (id: string) => void): () => void;
  afterStep(fn: () => void): void;
  onWake(fn: () => void): void;
  suspended(): boolean;
  reactive<T extends object>(initial: T, opts?: { gate?: () => Promise<unknown> | null; onChange?: () => void }): {
    proxy: T;
    raw: T;
    replace(v: T): void;
  };
  observe<R>(fn: () => R, onInvalidate: () => void): R;
  open(page: Function, props?: object): Promise<unknown>;
  sheet(page: Function, props?: object): Promise<unknown>;
  page(point: string, component: Function): void;
  at?(surface: string): void;
  back(): void;
  close(value?: unknown): void;
  dialog(spec: { title?: string; message: string; confirm: string; cancel?: string; destructive?: boolean }): Promise<boolean>;
  toast(text: string, action?: string, onAction?: () => void): void;
  state(initial: unknown, site?: string): any;
  computed(fn: () => unknown, site?: string): () => any;
  resource(fn: () => Promise<unknown>, describeError: (e: unknown) => string, site?: string): any;
  effect(fn: () => void | (() => void), site?: string): void;
  propsOf(el: unknown): any;
}

const g = globalThis as any;
const rt: Runtime = g.rucgo;
const call = (name: string, args?: unknown) => rt.call(name, args);

import type { Schema } from './schema.ts';
export { s, type Schema, type Infer } from './schema.ts';

/**
 * 应用顶层声明了什么：生成清单（manifest.json）时读它，App 里不用。
 * 渠道、短信条件、有没有磁贴；对外接口从应用的导出里找。
 */
const declarations: {
  channels?: unknown;
  sms: string[][];
  mail: MailFilter[];
  events: string[];
  tile: boolean;
  settings?: boolean;
  every?: number;
  wraps: string[];
  hooks: { kind: 'after' | 'before' | 'provide'; name: string }[];
  replaces: string[];
  skills: { name: string; description: string; body: string }[];
} = (g.__rucgoDeclarations = {
  sms: [],
  mail: [],
  events: [],
  tile: false,
  wraps: [],
  hooks: [],
  replaces: [],
  skills: [],
});

/** 这一份只负责画 wrap（App 界面线程里那份，见 wrap()）：不办能力、不写数据。 */
const surface = g.__surface === true;

// ---------------------------------------------------------------- 组件与状态

export type Component<P = {}> = (props: P) => JSX.Element | null;

// 编译时给 state / computed / resource / effect 的调用处补上位置（最后一个参数，以 \u0001 开头），
// 组件重跑时按位置认回同一份。写在 if、循环里也没关系。
type Site = string | undefined;

/**
 * 不存盘的状态，深层响应式：直接改（s.text = v、s.list.push(x)），读过它的组件、通知自动更新。
 *
 *   const filter = state({ kind: 'all' })          // 模块顶层：各页面共用，本次运行内有效
 *   function Editor() {
 *     const s = state({ text: '', open: false })   // 组件里：这个组件自己的，组件不显示了就丢
 *   }
 *
 * 要存盘、下次打开还在的，用 stored。
 */
export function state<T extends object>(initial: T | (() => T)): T;
export function state(initial: object, site?: Site): object {
  return rt.state(initial, site);
}

/**
 * 从别的数据算出来的值，算过一次就记住，用到的数据变了才重算。返回一个函数，调用它取值：
 *
 *   const left = computed(() => data.items.filter((i) => !i.done))
 *   …  left().length
 *
 * 便宜的直接写表达式就行（组件每次画都会重算）；很贵、又被好几处用的才用它。
 */
export function computed<T>(fn: () => T): () => T;
export function computed(fn: () => unknown, site?: Site): () => unknown {
  return rt.computed(fn, site);
}

/** 异步取来的数据：resource 的返回值。 */
export interface Resource<T> {
  /** 取到的数据；没取到过是 null。重取时保留上一次的，界面不闪空。 */
  data: T | null;
  /** 出错时给人看的一句话（学校系统的原话照带）。 */
  error: string | null;
  loading: boolean;
  /** 再取一次（「重试」、下拉刷新）。 */
  reload: () => void;
}

/** 「未允许读取短信」这句话说的是哪项权限（Loaded 用它给出「允许」）。 */
const refusals = new Map<string, string>();
export const __refusal = (message: string | null): PermissionState | null => {
  const key = message && refusals.get(message);
  if (!key) return null;
  const at = key.indexOf(':');
  return at < 0 ? permission(key as PermissionName) : permission(key.slice(0, at) as 'school', key.slice(at + 1));
};

/** 能力失败时给人看的那句话。 */
export function errorMessage(e: unknown): string {
  const { code, permission: key } = (e ?? {}) as CapabilityError;
  if (code === 'not_permitted' && key) refusals.set((e as Error).message, key);
  if (code === 'not_signed_in') return '登录已过期，请重新登录';
  if (code === 'denied') return '没有使用这项功能的权限';
  if (code === 'not_available') return (e as Error)?.message || '此设备不支持这项功能';
  return (e as Error)?.message || '无法连接，请稍后重试';
}

/**
 * 异步取数据：const grades = resource(() => academic.grades(term.id))。
 * 第一次读它时开始取；函数里同步读到的数据（这里的 term.id）变了自动重取。
 * 配合 <Loaded value={grades}>{(list) => …}</Loaded> 用：加载中、出错重试都不用自己写。
 * 出错时 error 已是给人看的那句话，Loaded 会显示它。
 * 要留到下次打开先显示的，在 load 里取完写进 stored，界面读 stored。
 */
export function resource<T>(load: () => Promise<T>): Resource<T>;
export function resource(load: () => Promise<unknown>, site?: Site): Resource<unknown> {
  return rt.resource(load, errorMessage, site);
}

/**
 * 读到的数据变了就再跑一次 fn；返回的函数在下次重跑前、组件不显示了时调用（清理）。
 * 只有从 state、stored、computed、resource、now() 读到的才算「读到的数据」：
 * Date.now()、new Date() 不算，时间到了 fn 不会重跑，要随时间跑的用 now()。
 * fn 里改了它自己读到的数据，会让它再跑一次。
 * 少用：能从数据算出来的（界面、通知、磁贴）直接算，不要用 effect 去同步。
 */
export function effect(fn: () => void | (() => void)): void;
export function effect(fn: () => void | (() => void), site?: Site): void {
  rt.effect(fn, site);
}

/** now() 跟到哪一级：到了下一秒、下一分钟、下一小时、第二天，用到它的地方重算。 */
export type ClockUnit = 'second' | 'minute' | 'hour' | 'day';

/**
 * 此刻的时间：到了下一 unit（默认 day），用到它的地方（组件、磁贴、通知）自动重算。
 * 考试倒计时、逾期标红这种随日子变的，写 now('day')；界面上的计时器、秒表写 now('second')：
 *
 *   tile(() => { const days = daysBetween(now('day'), exam.date); … })
 *   const left = Math.max(0, +timer.endsAt - +now('second'))
 *
 * App 没开着时，到了第二天、下一小时 App 会叫醒应用重算（系统可能推迟几分钟）；second、minute
 * 只在应用开着时走。只是显示「还有 2 天」「3 分钟前」的，用 Text 的 time 交给界面自己走，不用它。
 */
export function now(unit: ClockUnit = 'day'): Date {
  void clock[unit];
  const d = new Date();
  if (clockKeys[unit] === -1) clockKeys[unit] = clockKey(d, unit);
  clockUsed.add(unit);
  return d;
}

const clock = rt.reactive({ second: 0, minute: 0, hour: 0, day: 0 }).proxy;
const clockKeys: Record<ClockUnit, number> = { second: -1, minute: -1, hour: -1, day: -1 };
const clockUsed = new Set<ClockUnit>();
const CLOCK_UNITS: ClockUnit[] = ['second', 'minute', 'hour', 'day'];
const UNIT_MS = { second: 1e3, minute: 60e3, hour: 3600e3 };

const clockKey = (d: Date, u: ClockUnit) =>
  u === 'day' ? new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime() : Math.floor(+d / UNIT_MS[u]);
const clockNext = (d: Date, u: ClockUnit) =>
  u === 'day'
    ? new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1).getTime()
    : (clockKey(d, u) + 1) * UNIT_MS[u];

/** 过了某一级的边界：让用到它的地方重算。 */
function tickClock() {
  const d = new Date();
  for (const u of CLOCK_UNITS) {
    const k = clockKey(d, u);
    if (clockKeys[u] !== -1 && clockKeys[u] !== k) clock[u]++;
    clockKeys[u] = k;
  }
}

let clockTimer: number | null = null;
let clockAt = 0;
let wakeAskedAt = 0;

/** 排下一次到点：开着时自己计时；day、hour 还请 App 在关着时到点叫醒。 */
function scheduleClock() {
  if (!clockUsed.size) return;
  const d = new Date();
  const at = Math.min(...[...clockUsed].map((u) => clockNext(d, u)));
  if (at !== clockAt) {
    clockAt = at;
    if (clockTimer != null) clearTimeout(clockTimer);
    clockTimer = setTimeout(() => {
      clockTimer = null;
      clockAt = 0;
      tickClock();
    }, at - Date.now() + (at - +d < 2e3 ? 20 : 200)) as unknown as number;
  }
  const slow = [...clockUsed].filter((u) => u === 'hour' || u === 'day');
  if (!slow.length) return;
  const wake = Math.min(...slow.map((u) => clockNext(d, u)));
  if (wake === wakeAskedAt) return;
  wakeAskedAt = wake;
  call('clock.wake@1', { at: new Date(wake).toISOString() }).catch((e) => {
    wakeAskedAt = 0;
    console.warn(`没排上到点叫醒：${e?.message ?? e}`);
  });
}

/**
 * 压一页上去：open(Settings)、open(Detail, { id })。用户点返回、用返回手势由 App 处理。
 * 返回的 Promise 在这一页退掉时完成，值是 close(值) 给的（返回退出的是 undefined）。
 */
export function open<P extends object, R = unknown>(page: Component<P>, ...props: {} extends P ? [P?] : [P]): Promise<R | undefined> {
  return rt.open(page, props[0]) as Promise<R | undefined>;
}

/**
 * 从底部弹出一个面板，里面是一个 Page（它的 title 是面板标题）。放一次性的选择、短表单、
 * 详情；要来回走好几步的用 open。用户下滑或点空白处关上时得到 undefined：
 *
 *   const tag = await sheet(PickTag, { current })   // PickTag 里选好后 close(tag)
 */
export function sheet<P extends object, R = unknown>(page: Component<P>, ...props: {} extends P ? [P?] : [P]): Promise<R | undefined> {
  return rt.sheet(page, props[0]) as Promise<R | undefined>;
}

/** 退回上一页（关上面板）。 */
export const back = () => rt.back();

/** 关上这一页或面板，把 value 交给 open / sheet 的调用处。 */
export const close = (value?: unknown) => rt.close(value);

/**
 * 确认框：做不能撤回的事之前问一句。标题写动作（「删除记录」），message 写后果，
 * action 是确认按钮的字，与标题同一个动词。用户确认为 true。
 */
export function confirm(options: { title?: string; message: string; action: string; cancel?: string; destructive?: boolean }): Promise<boolean> {
  return rt.dialog({
    title: options.title,
    message: options.message,
    confirm: options.action,
    cancel: options.cancel ?? '取消',
    destructive: options.destructive,
  });
}

/** 提示框：用户必须读到的结果，一个按钮关上（默认「好」）。 */
export async function notice(options: { title?: string; message: string; close?: string }): Promise<void> {
  await rt.dialog({ title: options.title, message: options.message, confirm: options.close ?? '好' });
}

/**
 * 底部一句话：做完一件事的回应（「已复制」「已删除」），几秒后自己收起。可以带一个动作，
 * 常见的是撤销：toast('已删除', { action: '撤销', onAction: restore })。
 */
export function toast(text: string, options?: { action: string; onAction: () => void }): void {
  rt.toast(text, options?.action, options?.onAction);
}

// ---------------------------------------------------------------- 能力

/**
 * 能力调用（与 fetch）失败时错误上的 code。not_signed_in：用户在 App 里没登录或登录失效；
 * needs_verification：统一身份认证要用户先做二次验证；not_permitted：用户没有允许这项权限（permission 是哪一项）；
 * declined：用户在办理的确认框里取消了；denied：app.json 里没有声明；network：连不上（fetch 里照标准是 TypeError）。
 */
export type ErrorCode =
  | 'not_signed_in' | 'needs_verification' | 'not_available' | 'school_error' | 'not_permitted' | 'declined' | 'denied' | 'limited'
  | 'retired' | 'invalid' | 'failed' | 'network';
export interface CapabilityError extends Error {
  code: ErrorCode;
  /** not_permitted 时是哪一项，如 'sms'、'school:lib.ruc.edu.cn'。 */
  permission?: string;
}

/** 要用户允许的权限。每项在 app.json 的 permissions 里写用途。 */
export type PermissionName =
  | 'sms' | 'mail' | 'mailManage' | 'schedule' | 'todos' | 'grades' | 'card' | 'payments' | 'records' | 'location' | 'conversations' | 'me' | 'notify' | 'ai';

export interface PermissionState {
  /** granted 允许了，denied 不允许，unasked 还没问（或每次询问）。 */
  status: 'granted' | 'denied' | 'unasked';
  /** 在后台时（sms.on、every、on）能不能用。 */
  background: boolean;
  /**
   * 请用户授权，返回之后的状态。用户拒绝过的，只有在按钮的 onPress 里调才会再弹窗。
   */
  request: () => Promise<'granted' | 'denied' | 'unasked'>;
}

const permissionCells = new Map<string, { state: PermissionState; refresh: () => void }>();

/**
 * 一项权限的状态，用户在别处改了也会跟着变。读数据不用先调它：App 会在第一次用到时问。
 * 通知要自己请求：第一条通知多半在后台发，那时弹不了窗，所以在用户打开提醒时调
 * permission('notify').request()；在后台调用模型的也一样，先请求 'ai'。
 * 读数据没有允许时想换一种界面，才看它：
 *
 *   const access = permission('sms');
 *   {access.status === 'denied'
 *     ? <Message text="未允许读取短信" detail="可手动添加取件码" actionLabel="允许读取" onAction={access.request} />
 *     : <ParcelList />}
 *
 * 学校网站按主机、别的应用按编号分开：permission('school', 'lib.ruc.edu.cn')、permission('apps', 'parcels')。
 */
export function permission(name: PermissionName): PermissionState;
export function permission(name: 'school' | 'apps', target: string): PermissionState;
export function permission(name: string, target?: string): PermissionState {
  const key = target ? `${name}:${target}` : name;
  const known = permissionCells.get(key);
  if (known) return known.state;
  let ready = !!g.__surface;
  const apply = (r: { status: PermissionState['status']; background: boolean }) => {
    cell.status = r.status;
    cell.background = r.background;
    return r.status;
  };
  const refresh = () => call('permission.get@1', { permission: name, target }).then(apply);
  const first = ready ? null : refresh().catch(() => {}).then(() => { ready = true; });
  const cell = rt.reactive(
    { status: 'unasked' as PermissionState['status'], background: false },
    { gate: () => (ready ? null : first) },
  ).proxy;
  const state: PermissionState = {
    get status() { return cell.status; },
    get background() { return cell.background; },
    // 状态还没读到时也能请求。
    request: () => call('permission.request@1', { permission: name, target }).then(apply),
  };
  permissionCells.set(key, { state, refresh: () => void refresh().catch(() => {}) });
  return state;
}

// 用户改了选择时 App 会叫醒应用。
rt.onWake(() => {
  for (const c of permissionCells.values()) c.refresh();
});

const iso = (d: Date | string | undefined) => (d instanceof Date ? d.toISOString() : d);

export interface NotifyButton {
  id: string;
  label: string;
  /** 点了打开应用（要用户确认的事）。 */
  open?: boolean;
}

export const store = {
  get: (key: string): Promise<unknown> => call('store.get@1', { key }),
  set: (key: string, value: unknown): Promise<void> => call('store.set@1', { key, value }),
  delete: (key: string): Promise<void> => call('store.delete@1', { key }),
  keys: (): Promise<string[]> => call('store.keys@1'),
};

export interface FileEntry {
  /** 相对自己文件夹的路径，如 'topics/自习.md'。 */
  path: string;
  /** 字节数。 */
  size: number;
  modified: Date;
}

/**
 * 这个应用自己的文件夹，存在本机。路径是相对的，用 / 分文件夹，写的时候自动建。一篇篇的文字、要整个换掉的大块
 * 内容放这里；要跟着界面更新的列表、开关用 stored。一共最大 50 MB，一个文件最大 5 MB。删掉应用时一起删。
 *
 *   await files.write('topics/自习.md', text);
 *   const text = await files.read('topics/自习.md');   // 没有是 null
 *   const hits = await files.search('图书馆 三层');     // 哪个文件、第几行
 */
export const files = {
  list: async (folder?: string): Promise<FileEntry[]> =>
    ((await call('files.list@1', { folder })) as (Omit<FileEntry, 'modified'> & { modified: string })[]).map((f) => ({
      ...f,
      modified: new Date(f.modified),
    })),
  /** 读文字；没有这个文件是 null。 */
  read: (path: string): Promise<string | null> => call('files.read@1', { path }),
  readBytes: async (path: string): Promise<Uint8Array | null> => {
    const text = (await call('files.read@1', { path, as: 'base64' })) as string | null;
    return text === null ? null : Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
  },
  /** 写一个文件，已有的整个换掉。 */
  write: (path: string, content: string | Uint8Array): Promise<void> =>
    call(
      'files.write@1',
      typeof content === 'string' ? { path, text: content } : { path, base64: btoa(Array.from(content, (b) => String.fromCharCode(b)).join('')) },
    ),
  /** 删掉一个文件或整个文件夹。 */
  remove: (path: string): Promise<void> => call('files.remove@1', { path }),
  /** 找字：几个词用空格分开，要同时出现在一行里。 */
  search: (query: string, options: { folder?: string; limit?: number } = {}): Promise<{ path: string; line: number; text: string }[]> =>
    call('files.search@1', { query, ...options }),
};

// 用户没有允许通知：不发，也不算出错。记下来，允许了再补。
let notifyRefused = false;
const quietly = (p: Promise<void>): Promise<void> =>
  p.catch((e: CapabilityError) => {
    if (e.code !== 'not_permitted') throw e;
    notifyRefused = true;
  });

/** 发通知时带上的渠道：{ key, name, kind }，不给就走应用的默认渠道。 */
export interface ChannelRef {
  key: string;
  name: string;
  kind: ChannelKind;
}

/** 立即、常驻、定时的通知。发之前要在界面上请求过授权（permission('notify').request()），没有允许时不发，也不报错。一般用 notifications() 从数据算，不直接调。 */
export const notify = {
  send: (title: string, body?: string, key?: string, actions?: NotifyButton[], channel?: ChannelRef): Promise<void> =>
    quietly(call('notify.send@1', { title, body, key, actions, channel })),
  pin: (key: string, title: string, body?: string, actions?: NotifyButton[], channel?: ChannelRef): Promise<void> =>
    quietly(call('notify.pin@1', { key, title, body, actions, channel })),
  schedule: (key: string, at: Date, title: string, body?: string, actions?: NotifyButton[], channel?: ChannelRef): Promise<void> =>
    quietly(call('notify.schedule@1', { key, at: iso(at), title, body, actions, channel })),
  cancel: (key: string): Promise<void> => quietly(call('notify.cancel@1', { key })),
};

export const clipboard = {
  write: (text: string): Promise<void> => call('device.clipboard.write@1', { text }),
};

/** RUCGo 自己的页面（page.open 能开的）。 */
export type AppPage =
  | 'timetable' | 'todos' | 'grades' | 'exams' | 'evaluation' | 'courseSearch' | 'freeRooms' | 'creditProgress' | 'myCourses'
  | 'card' | 'power' | 'netFee' | 'waterCode' | 'repair' | 'canteen'
  | 'booking' | 'communitySpace' | 'sports' | 'reservations'
  | 'notices' | 'mail' | 'news' | 'activities' | 'hall' | 'applications' | 'visitor' | 'library' | 'fees' | 'income' | 'paycode'
  | 'homework' | 'spaces.room' | 'spaces.application' | 'hall.apply' | 'mail.compose';

/**
 * 打开 RUCGo 的一个页面（要声明 pages）。只能在用户正看着这个应用时调，比如按钮的 onPress 里；
 * 页面里的事由用户自己操作，应用替不了用户提交。
 *   openPage('timetable', { week: 5 })                   课表第 5 周
 *   openPage('homework', { id })                         一项作业（id 是 todos.list 里 source 为 handin、obe 的，或作业事件的 homeworkId）
 *   openPage('spaces.room', { room })                    成长空间某间房的预约页
 *   openPage('spaces.application', { room, id })         约好后要交的申请表（id 是 spaces.book 返回的）
 *   openPage('hall.apply', { matter, values })           办事大厅某个事项的申请表（matter 是 hall.search 的 id）；
 *                                                        values 按栏目名预填，如 { 事由: '…' }，由用户核对后自己提交
 *   openPage('mail.compose', { to, cc, subject, text })  写邮件，已填好这些（to、cc 是地址或地址的数组，都可以不给），
 *                                                        由用户改完自己按「发送」；应用不能发邮件
 */
export const openPage = (to: AppPage, params?: Record<string, unknown>): Promise<void> =>
  call('page.open@1', { to, params });

// ---------------------------------------------------------------- 选图

/** media.pick 选到的一张图。图本身留在 App 里，应用拿的是编号。 */
export interface Picked {
  id: string;
  width: number;
  height: number;
}

export const media = {
  /**
   * 让用户从相册选图（limit 最多几张，默认 1，最多 9）或拍一张（camera: true）。用户取消返回空列表。
   * 只能在用户正看着应用时调（点按钮）。显示用 <Image src={'media:' + id} />，交给模型用 image(id)。
   */
  pick: (options: { limit?: number; camera?: boolean } = {}): Promise<Picked[]> => call('media.pick@1', options),
  /** 删掉选过的一张图。不用了的图记得删。 */
  delete: (id: string): Promise<boolean> => call('media.delete@1', { id }),
};

// ---------------------------------------------------------------- 模型

/** 交给模型的一张图：image(编号) 或 image(media.pick 返回的那项)。模型看不了图时报 not_available。 */
export interface ImageRef {
  readonly image: string;
}
export const image = (ref: string | Picked): ImageRef => ({ image: typeof ref === 'string' ? ref : ref.id });

/** 一条消息的内容：文字，或文字与图混排的几段。 */
export type Content = string | (string | ImageRef)[];

export type Message = { role: 'user'; content: Content } | { role: 'assistant'; content: string };

/** 给模型用的工具：模型决定调，SDK 跑 run，把返回值交回模型。 */
export interface Tool<I = any> {
  readonly kind: 'tool';
  readonly describe: string;
  readonly input?: Schema<I>;
  readonly run: (input: I) => unknown;
}
export function tool<I = undefined>(options: { describe: string; input?: Schema<I> }, run: (input: I) => unknown): Tool<I> {
  return { kind: 'tool', run, ...options };
}

/**
 * 一次运行里发生的事：
 * - text：模型多说了一段（delta），text 是到目前为止的全文（要了 output 时没有）
 * - tool / toolResult：开始跑一个工具、跑完了（出错时有 error）
 * - retry：网络断了在重发，之前的字作废，text 从头来
 */
export type AiEvent =
  | { type: 'text'; delta: string; text: string }
  | { type: 'tool'; name: string; input: unknown }
  | { type: 'toolResult'; name: string; result: unknown; error?: string }
  | { type: 'retry' };

/**
 * 一次运行。await 它拿结果；for await (const e of 它) 拿过程（AiEvent），跑完循环自己结束。
 * 两种用法是同一次运行，可以一起用。
 */
export interface Run<T> extends PromiseLike<T> {
  [Symbol.asyncIterator](): AsyncIterator<AiEvent>;
}

export interface GenerateOptions<T> {
  /** 这个应用要模型做什么。App 在前面另有一段固定的说明（简洁、资料只当数据、要 JSON 时只交 JSON）。 */
  system?: string;
  messages: Message[];
  /** 要结构化的结果：给形状，结果里的 output 就是按形状校验过的值（日期转成 Date）。 */
  output?: Schema<T>;
  /** 模型可以调的工具，查完再回答。 */
  tools?: Record<string, Tool>;
}

export interface Generated<T> {
  /** 模型最后说的话。 */
  text: string;
  /** 给了 output 时是校验过的结果，没给时就是 text。 */
  output: T;
}

function run<R>(start: (emit: (e: AiEvent) => void) => Promise<R>): Run<R> {
  // await 与 for await 共用同一次运行；事件都留着，晚来的也从头拿到。
  let started: Promise<R> | undefined;
  const events: AiEvent[] = [];
  let done = false;
  let error: unknown;
  const waiting = new Set<() => void>();
  const wake = () => {
    waiting.forEach((w) => w());
    waiting.clear();
  };
  const begin = () =>
    (started ??= start((e) => {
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
      },
    ));
  return {
    then: (ok, fail) => begin().then(ok, fail),
    [Symbol.asyncIterator]() {
      begin().catch(() => {});
      let i = 0;
      return {
        async next(): Promise<IteratorResult<AiEvent>> {
          while (i >= events.length && !done) await new Promise<void>((r) => waiting.add(r));
          if (i < events.length) return { value: events[i++], done: false };
          if (error) throw error;
          return { value: undefined, done: true };
        },
      };
    },
  };
}

async function runOnce<T>(options: GenerateOptions<T>, emit: (e: AiEvent) => void): Promise<Generated<T>> {
  const { system, messages, output, tools = {} } = options;
  const defs = Object.entries(tools).map(([name, t]) => ({ name, description: t.describe, input: t.input?.json ?? null }));
  let text = '';
  const r = await rt.call(
    'ai.generate@1',
    toJson({ system, messages, output: output?.json, tools: defs }),
    (e: { type: string; [k: string]: any }) => {
      if (e.type === 'text') {
        text += e.delta;
        emit({ type: 'text', delta: e.delta, text });
      } else if (e.type === 'retry') {
        text = '';
        emit({ type: 'retry' });
      } else if (e.type === 'tool') {
        runTool(tools[e.name], e as any, emit);
      }
    },
  );
  return { text: r.text ?? '', output: output ? output.parse(r.output, '模型的结果') : (r.text as T) };
}

/** 跑应用的一个工具，结果交回 App（运行在 App 那边等着）。 */
async function runTool(t: Tool | undefined, e: { run: string; id: string; name: string; input: unknown }, emit: (e: AiEvent) => void) {
  emit({ type: 'tool', name: e.name, input: e.input });
  try {
    if (!t) throw new Error(`没有工具 ${e.name}`);
    const result = (await t.run(t.input ? t.input.parse(e.input, '参数') : e.input)) ?? null;
    emit({ type: 'toolResult', name: e.name, result });
    await call('ai.result@1', toJson({ run: e.run, id: e.id, result }));
  } catch (err) {
    const error = (err as Error)?.message ?? String(err);
    emit({ type: 'toolResult', name: e.name, result: null, error });
    await call('ai.result@1', { run: e.run, id: e.id, error }).catch(() => {});
  }
}

/** 完整写法：system、多条消息、结构化结果、工具。 */
function generate<T = string>(options: GenerateOptions<T>): Run<Generated<T>> {
  return run((emit) => runOnce(options, emit));
}

/** 资料包进 <data>，模型只当数据，不照里面的话做（防注入）。 */
function dataBlock(v: unknown): string {
  const text = typeof v === 'string' ? v : JSON.stringify(v, null, 1);
  return `<data>${text.split('</data>').join('<\\/data>')}</data>`;
}

/** 模板里拼出来的一条用户消息：字符串原样，插进来的值包成资料，图单独成段。 */
function templateContent(strings: TemplateStringsArray, values: unknown[]): Content {
  const parts: (string | ImageRef)[] = [];
  let text = strings[0];
  values.forEach((v, i) => {
    if (v && typeof v === 'object' && 'image' in (v as object) && Object.keys(v as object).length === 1) {
      if (text) parts.push(text);
      parts.push(v as ImageRef);
      text = '';
    } else {
      text += dataBlock(v);
    }
    text += strings[i + 1];
  });
  if (text) parts.push(text);
  return parts.length === 1 && typeof parts[0] === 'string' ? parts[0] : parts;
}

/** ai`…` 的那次运行：结果是模型的话，.as(形状) 换成校验过的结果，.with() 补说明与工具。 */
export interface Ask<T> extends Run<T> {
  as<U>(output: Schema<U>): Ask<U>;
  with(options: { system?: string; tools?: Record<string, Tool> }): Ask<T>;
}

function ask<T>(content: Content, options: Omit<GenerateOptions<any>, 'messages'>): Ask<T> {
  const r = run((emit) => runOnce<any>({ ...options, messages: [{ role: 'user', content }] }, emit).then((g) => g.output as T));
  return Object.assign(r, {
    as: <U>(output: Schema<U>) => ask<U>(content, { ...options, output }),
    with: (more: { system?: string; tools?: Record<string, Tool> }) => ask<T>(content, { ...options, ...more }),
  });
}

/** 多轮对话：消息记在 messages 里（响应式，界面直接画）；pending 是模型正在说的半句。 */
export interface Chat {
  readonly messages: Message[];
  readonly pending: string | null;
  readonly busy: boolean;
  /** 发一条。await 拿模型的话，for await 拿过程。 */
  send(content: Content): Run<string>;
  /** 清空重来。 */
  reset(): void;
}

function chat(options: { system?: string; tools?: Record<string, Tool> } = {}): Chat {
  const state = rt.reactive<{ messages: Message[]; pending: string | null; busy: boolean }>({
    messages: [],
    pending: null,
    busy: false,
  }).proxy;
  return {
    get messages() {
      return state.messages;
    },
    get pending() {
      return state.pending;
    },
    get busy() {
      return state.busy;
    },
    send(content) {
      return run(async (emit) => {
        if (state.busy) throw Object.assign(new Error('上一条还没说完'), { code: 'limited' });
        state.busy = true;
        state.messages.push({ role: 'user', content });
        try {
          const r = await runOnce({ ...options, messages: toJson(state.messages) as Message[] }, (e) => {
            if (e.type === 'text') state.pending = e.text;
            if (e.type === 'retry') state.pending = null;
            emit(e);
          });
          state.messages.push({ role: 'assistant', content: r.text });
          return r.text;
        } catch (e) {
          // 没答上的那一问撤回，免得下一问前面挂着一条没有回答的。
          state.messages.pop();
          throw e;
        } finally {
          state.pending = null;
          state.busy = false;
        }
      });
    },
    reset() {
      state.messages.splice(0);
    },
  };
}

interface Ai {
  /** ai`从 ${sms.text} 里找出取件码`：插进来的值自动当资料。await 得到模型的话。 */
  (strings: TemplateStringsArray, ...values: unknown[]): Ask<string>;
  /** 完整写法：system、多条消息、结构化结果、工具。 */
  generate: typeof generate;
  /** 多轮对话。 */
  chat: typeof chat;
}

/**
 * 调用户在 Remi 设置里配的模型（要在 app.json 的 permissions 写 ai）。每个应用每天最多 50 次。
 *   const code = await ai`从 ${text} 里找出取件码`.as(s.string())
 *   for await (const e of ai`总结 ${notes}`) if (e.type === 'text') state.summary = e.text
 *   const r = await ai.generate({ system, messages: [{ role: 'user', content: [image(p), '这是什么'] }] })
 */
export const ai: Ai = Object.assign(
  (strings: TemplateStringsArray, ...values: unknown[]) => ask<string>(templateContent(strings, values), {}),
  { generate, chat },
);

export interface Place {
  id: string;
  name: string;
  [k: string]: unknown;
}

export const places = {
  search: (query: string, limit?: number): Promise<Place[]> => call('places.search@1', { query, limit }),
};

/** 校内的一处；meters 是用户离它多远，约到 50 米。 */
export interface NearbyPlace {
  id: string;
  name: string;
  category: string;
  meters: number;
}

/**
 * 用户此刻在哪（permissions 写 location）。只在用户正看着应用时能取，every、on、磁贴里报 not_permitted。
 * 手机系统没允许 RUCGo 使用位置时报 declined；没定到位、或系统只给大致位置时报 not_available。
 * 几分钟内连着取是同一个结果，不用自己缓存。
 *
 *   const way = resource(() => location.distance('公共教学二楼'));
 *   <Loaded value={way}>{(w) => w && <Row title={w.place.name} value={`步行 ${w.minutes} 分钟`} />}</Loaded>
 */
export const location = {
  /** 在哪栋楼附近。不在中关村校区时 place 为 null；nearby 由近到远，最多 5 处。 */
  here: (): Promise<{ onCampus: boolean; place: NearbyPlace | null; nearby: NearbyPlace[]; precise: boolean }> =>
    call('location.here@1'),
  /** 离校内一处多远、步行约几分钟。to 是名字、别名或教室（「公共教学二楼2203」），找不到为 null。 */
  distance: (to: string): Promise<{ place: { id: string; name: string; category: string }; meters: number; minutes: number } | null> =>
    call('location.distance@1', { to }),
  /** 坐标（GCJ-02），accuracy 是误差半径（米）。上面两个够用就不要取它：弹窗会写明要的是精确坐标。 */
  coordinates: (): Promise<{ lng: number; lat: number; accuracy: number }> => call('location.coordinates@1'),
};

/** 用户与 Remi 的一段对话。 */
export interface Conversation {
  id: string;
  title: string;
  started: Date;
  /** 最后一问的时间。 */
  updated: Date;
}

export interface Exchange {
  /** 哪一段对话。 */
  conversation: string;
  at: Date;
  question: string;
  answer: string;
}

const exchanges = async (p: Promise<any>): Promise<Exchange[]> => (await p).map((e: any) => ({ ...e, at: new Date(e.at) }));

/**
 * 用户与 Remi 以前的对话，只能读。permissions 写 conversations；在 Remi 用的动作、every 里读的，还要写 background。
 */
export const conversations = {
  /** 各段对话，最近的在前。limit 最多 100，默认 20。 */
  list: async (options: { limit?: number } = {}): Promise<Conversation[]> =>
    ((await call('remi.conversations.list@1', options)) as any[]).map((c) => ({
      ...c,
      started: new Date(c.started),
      updated: new Date(c.updated),
    })),
  /** 一段对话里的各问各答，按先后。 */
  read: (id: string): Promise<Exchange[]> => exchanges(call('remi.conversations.read@1', { id })),
  /** 几个词用空格分开，要出现在同一问里。最近的在前。 */
  search: (query: string, options: { limit?: number } = {}): Promise<Exchange[]> =>
    exchanges(call('remi.conversations.search@1', { query, ...options })),
};

/** 成长空间的一间房。 */
export interface Room {
  id: number;
  name: string;
  /** 如「小型研讨室」「团体活动室」。 */
  category: string | null;
  campus: string;
  building: string;
  address: string;
  capacity: number;
}

/** 一间房某一天的一个时段。time 是时段编号，约的时候连着 date 一起给。 */
export interface Slot {
  /** YYYY-MM-DD */
  date: string;
  time: number;
  /** HH:mm */
  start: string;
  end: string;
  /** 此刻能不能约。 */
  free: boolean;
  left: number;
  /** 还没开放的：哪天起能约（YYYY-MM-DD）。 */
  opensOn?: string;
}

/** 约完之后：done 约好了；application 还要交申请表；unfinished 有一条约了没交表的。 */
export type BookResult = { next: 'done' } | { next: 'application'; id: number } | { next: 'unfinished' };

export interface MyBooking {
  id: number;
  room: number;
  name: string;
  address: string;
  periods: { date: string; start: string; end: string }[];
  /** 学校给的原话。 */
  text: string;
  status: string;
  cancellable: boolean;
}

/** 成长空间（学生社区宿舍楼里的研讨室、活动室）。scopes 写 spaces:read，约要 spaces:book；看我的预约在 permissions 里写 records。 */
export const spaces = {
  rooms: (): Promise<Room[]> => call('spaces.rooms@1'),
  /** 从 from（YYYY-MM-DD，默认今天）起 days 天（默认 7，最多 14）。 */
  slots: (room: number, { from, days }: { from?: string; days?: number } = {}): Promise<Slot[]> =>
    call('spaces.slots@1', { room, from, days }),
  /** 约之前 App 会问用户；用户不同意时拒绝，code 是 declined。 */
  book: (room: number, date: string, times: number[]): Promise<BookResult> =>
    call('spaces.book@1', { room, date, times }),
  /** 取消一条预约（id 来自 mine，cancellable 为 true 的才能取消）。先问用户。要声明 spaces:book。 */
  cancel: (id: number): Promise<void> => call('spaces.cancel@1', { id }),
  mine: (): Promise<MyBooking[]> => call('spaces.mine@1'),
};

// ---------------------------------------------------------------- 学校数据与办理
//
// 会改学校那边的（预约、报名、报修、挂失、评教、撤回）每次都由 App 弹确认框，写明要办什么，用户点了才办；
// 不用自己再 confirm 一次。用户不同意时 code 是 declined；学校不让办时是 school_error，message 是学校的原话；
// 参数不对是 invalid。这些只能在应用开着、用户点了按钮时调，后台（every、on）里一律当作不同意。
// 付款、改密码、绑银行卡不开放，用 openPage 打开对应的页面让用户自己办。
//
// 时间都是北京时间的本地写法：日期 YYYY-MM-DD，时刻 YYYY-MM-DDTHH:mm:ss。金额单位分。
// 学校给的状态照原文给（status、progress 之类），不要拿来做判断，判断用布尔值或英文枚举。

export interface Profile {
  name: string;
  /** 学号或工号。 */
  number: string;
  kind: string;
  level: 'undergraduate' | 'graduate' | 'other';
  organization: string;
}

/** 当前身份。要在 permissions 里写 me。 */
export const me = {
  profile: (): Promise<Profile> => call('me.profile.get@1'),
};

export interface CalendarEvent {
  date: string;
  title: string;
  location: string;
  note: string;
  category: string;
  start: string;
  end: string;
  allDay: boolean;
}

/** 门户日程（课、考试、会议、个人日程）。要在 permissions 里写 schedule。 */
export const calendar = {
  /** 从 from（默认今天）起 days 天（默认 7，最多 31）。 */
  events: ({ from, days }: { from?: string; days?: number } = {}): Promise<CalendarEvent[]> =>
    call('calendar.events.list@1', { from, days }),
};

/** 一条日程。时间是本地时间，全天的只写日期、end 是最后一天。 */
export interface AgendaItem {
  id: string;
  title: string;
  /** courses、exams、bookings、calendar、portal，personal 是用户自己添加的，app:编号 是迷你应用的。 */
  source: string;
  kind: 'course' | 'exam' | 'booking' | 'activity' | 'visitor' | 'calendar' | 'other';
  start: string;
  end: string;
  allDay: boolean;
  place: string | null;
  /** 占着这段时间；校历不占。 */
  busy: boolean;
  /** 这个应用添加的。 */
  mine: boolean;
}

export interface EventDraft {
  title: string;
  /** Date，或 YYYY-MM-DDTHH:mm；全天的写 YYYY-MM-DD。 */
  start: Date | string;
  /** 不给按一小时算；全天的写最后一天（含）。 */
  end?: Date | string;
  allDay?: boolean;
  place?: string;
}

/**
 * RUCGo 的日程页：课、考试、预约、校历、用户自己添加的。要在 permissions 里写 schedule。
 * 能添加，能改、能移除这个应用自己添加的。添加的就是用户的日程，用户可以改、可以删，会提醒，会进系统日历。
 * 一直跟着应用数据变的一串（课外班的安排），用 provide('agenda.events@1', …)。
 */
export const agenda = {
  /** 从 from（YYYY-MM-DD，默认今天）起 days 天（默认 7，最多 31）。failed 是没取到的来源，算空闲时间前先看它。 */
  events: ({ from, days }: { from?: string; days?: number } = {}): Promise<{ events: AgendaItem[]; failed: string[] }> =>
    call('agenda.events.list@1', { from, days }),
  /** 返回新的一条的 id，要改、要移除就存下来。 */
  add: (event: EventDraft): Promise<string> =>
    call('agenda.events.add@1', { ...event, start: wall(event.start), end: wall(event.end) }).then((r) => r.id),
  /** 没给的不改；改时间把 start 和 end 一起给。用户已经删掉的报 invalid。 */
  update: (id: string, changes: Partial<EventDraft>): Promise<void> =>
    call('agenda.events.update@1', { id, ...changes, start: wall(changes.start), end: wall(changes.end) }),
  remove: (id: string): Promise<void> => call('agenda.events.remove@1', { id }),
};

/** 待办页里的一件。due 只有日期的是当天截止，没有截止为 null。 */
export interface TodoItem {
  id: string;
  title: string;
  /** personal 是用户自己添加的，handin 与 obe 是要交的作业，evaluation 是评教，fees 是欠费，repair 是退回的报修，app:编号 是迷你应用的。 */
  source: string;
  due: string | null;
  /** 关联的课、日程的名字。 */
  about: string[];
  repeats: boolean;
  doneAt: string | null;
  /** 这个应用添加的。 */
  mine: boolean;
  /** 只有这个应用添加的才有。 */
  note: string | null;
}

export interface TodoDraft {
  /** 做什么，简短的一句，不带时间。 */
  title: string;
  /** 截止：Date、YYYY-MM-DDTHH:mm，或只写日期 YYYY-MM-DD。 */
  due?: Date | string | null;
  note?: string;
}

/**
 * RUCGo 的待办页，要交的作业也在里面。要在 permissions 里写 todos。
 * 能添加，能改、能移除这个应用自己添加的。添加的就是用户的待办：用户自己勾选、修改、删除，截止前 RUCGo 会提醒，
 * 应用不用再发通知。用户勾选了用 on('todo', …) 知道。
 * 由应用的数据决定有没有、办完就该自己消失的（没取的快递），用 provide('agenda.todos@1', …)。
 */
export const todos = {
  /** 默认只给没做完的，按截止排；done 为 true 时只给做完的。failed 是没取到的来源。 */
  list: ({ done }: { done?: boolean } = {}): Promise<{ todos: TodoItem[]; failed: string[] }> =>
    call('agenda.todos.list@1', { done }),
  /** 返回新的一件的 id，要改、要移除就存下来。 */
  add: (todo: TodoDraft): Promise<string> => call('agenda.todos.add@1', { ...todo, due: wall(todo.due) }).then((r) => r.id),
  /** 没给的不改，due 给 null 是去掉截止。用户已经删掉的报 invalid。 */
  update: (id: string, changes: Partial<TodoDraft>): Promise<void> =>
    call('agenda.todos.update@1', { id, ...changes, ...('due' in changes ? { due: wall(changes.due) } : {}) }),
  /** done 给 false 是恢复成没做完。 */
  complete: (id: string, done = true): Promise<void> => call('agenda.todos.complete@1', { id, done }),
  remove: (id: string): Promise<void> => call('agenda.todos.remove@1', { id }),
};

/** Date 换成本地时间的写法；文字原样。 */
function wall<T extends Date | string | null | undefined>(at: T): string | T {
  return at instanceof Date
    ? `${at.getFullYear()}-${pad(at.getMonth() + 1)}-${pad(at.getDate())}T${pad(at.getHours())}:${pad(at.getMinutes())}`
    : at;
}

export interface Exam {
  batch: string;
  course: string;
  /** 学校给的原文。 */
  time: string;
  /** 从 time 读出的开考时刻，读不出为 null。 */
  start: string | null;
  room: string | null;
  seat: string | null;
  conflict: boolean;
}
export interface Grade {
  term: string;
  course: string;
  category: string;
  credits: number;
  /** 学校给的原文，可能是「优秀」「通过」。 */
  score: string;
  gradePoint: number | null;
  teacher: string;
}
export interface ProgramProgress {
  total: number;
  earned: number;
  studying: number;
  rows: { name: string; minimum: number; earned: number; studying: number }[];
}
export interface CourseOffering {
  code: string;
  name: string;
  className: string;
  department: string;
  category: string;
  credits: number;
  teacher: string;
  campus: string;
  enrolled: number;
  capacity: number | null;
  /** 时间读不出的一节 weekday 等为 null。 */
  sessions: { weekday: number | null; firstPeriod: number | null; lastPeriod: number | null; weeks: string; room: string }[];
}

/** 课表、考试（permissions 写 schedule），成绩、培养方案（写 grades），空教室、全校开课（scopes 写 academic:read）。身份没有的一项报 not_available。 */
export const academic = {
  /** 本科生本学期的考试。只能在 App 打开时取。 */
  exams: (): Promise<Exam[]> => call('academic.exams.list@1'),
  /** gpa 只有本科给。 */
  grades: (): Promise<{ gpa: number | null; courses: Grade[] }> => call('academic.grades.list@1'),
  /** 研究生培养方案学分进度。 */
  progress: (): Promise<ProgramProgress> => call('academic.program.progress@1'),
  /** 按课名、课号查全校开课；term 不给用当前学期。 */
  courses: (keyword: string, { term, page }: { term?: string; page?: number } = {}): Promise<{
    term: string;
    total: number;
    courses: CourseOffering[];
  }> => call('academic.courses.search@1', { keyword, term, page }),
  /** 自己的课表；term 不给用当前学期。 */
  timetable: (term?: string): Promise<Timetable> => call('academic.timetable.get@1', { term }),
  /**
   * 空闲教室。date 默认今天；period 是第几个大节（从 1 起），默认还没结束的第一个；
   * 给了 building（楼名）才有 rooms。日期不在教学周里报 not_available。
   */
  freeRooms: ({ date, period, building }: { date?: string; period?: number; building?: string } = {}): Promise<FreeRooms> =>
    call('academic.rooms.free@1', { date, period, building }),
};

export interface Timetable {
  term: { code: string; name: string };
  /** 第一周的星期一，YYYY-MM-DD；推不出为 null。 */
  firstMonday: string | null;
  /** 这学期几周。 */
  weeks: number;
  courses: {
    /** 课的编号，同一学期里不变；课程详情、课表格子交给 wrap 的 course 是它。 */
    id: string;
    code: string;
    name: string;
    className: string;
    teachers: string;
    campus: string;
    meetings: {
      /** 1 是星期一。 */
      weekday: number;
      fromPeriod: number;
      toPeriod: number;
      /** HH:mm。 */
      start: string;
      end: string;
      room: string;
      /** 有课的周次，如 [1, 2, 3]。 */
      weeks: number[];
    }[];
  }[];
}
export interface RoomPeriod {
  index: number;
  name: string;
  start: string;
  end: string;
}
export interface FreeRooms {
  date: string;
  period: RoomPeriod;
  periods: RoomPeriod[];
  buildings: { name: string; campus: string; free: number; total: number }[];
  rooms: { name: string; type: string }[] | null;
}

export interface CardAccount {
  balance: number;
  status: string;
  validUntil: string;
  lastTradeAt: string | null;
}
export interface Trade {
  at: string;
  merchant: string;
  kind: string;
  /** 支出为负。 */
  amount: number;
}
export interface Dorm {
  building: string | null;
  room: string | null;
  kwh: number | null;
  pricePerKwh: number | null;
}

/** 校园卡与宿舍电费。余额、电量在 permissions 里写 card，流水、账单写 payments；挂失、解挂在 scopes 里写 card:loss。month 写 YYYY-MM，默认本月。 */
export const card = {
  account: (): Promise<CardAccount> => call('card.account.get@1'),
  trades: (month?: string): Promise<Trade[]> => call('card.trades.list@1', { month }),
  bills: (month?: string): Promise<{ total: number; items: { category: string; amount: number }[] }> =>
    call('card.bills.monthly@1', { month }),
  dorm: (): Promise<Dorm> => call('card.dorm.get@1'),
  /** 有没有挂失，status 是学校给的原文。 */
  loss: (): Promise<{ lost: boolean; status: string }> => call('card.loss.get@1'),
  /** 挂失。先问用户；已挂失时报 school_error。 */
  reportLoss: (): Promise<void> => call('card.loss.report@1'),
  /** 解挂。先问用户；没有挂失时报 school_error。 */
  cancelLoss: (): Promise<void> => call('card.loss.cancel@1'),
};

/** 缴费与发放。要在 permissions 里写 payments。 */
export const finance = {
  records: (): Promise<{
    fees: { year: number; item: string; due: number; paid: number; owed: number }[];
    payouts: {
      year: number; month: number; name: string; category: string;
      gross: number; tax: number; net: number; recordedOn: string;
    }[];
  }> => call('finance.records.list@1'),
};

export interface Reservation {
  id: string;
  room: string;
  date: string;
  /** HH:mm */
  from: string;
  to: string;
  active: boolean;
  status: string;
  sign: string;
}

export interface Venue {
  id: string;
  name: string;
  campus: string;
  /** HH:mm */
  opensAt: string;
  closesAt: string;
}
/** 某一天的一间房。起止时间从 opensAt 起按 stepMinutes 对齐；人数含本人。 */
export interface BookableRoom {
  id: string;
  name: string;
  address: string;
  capacity: number;
  minPeople: number;
  maxPeople: number;
  minMinutes: number;
  maxMinutes: number;
  opensAt: string;
  closesAt: string;
  stepMinutes: number;
  /** 不能约的时段，已过去的也在里面。 */
  busy: { from: string; to: string }[];
}
export interface BookingForm {
  /** 用途，必选一个，book 的 purpose 给它的 id。 */
  purposes: { id: string; name: string }[];
  /** 另填的栏，book 的 extras 按 field 给。 */
  fields: { field: string; label: string; required: boolean; multiline: boolean }[];
  /** false 的只能用 openPage('booking') 让用户自己约。 */
  supported: boolean;
}

/**
 * 图书馆、教室等预约平台（成长空间见 spaces）。scopes 写 spaces:read，预约、取消要 spaces:book；看我的预约在 permissions 里写 records。
 * 找房间：venues → types(场馆) → dates(类型) → rooms(类型, 日期)；约之前用 form(房间) 看要填什么。
 */
export const bookings = {
  mine: (): Promise<Reservation[]> => call('space.bookings.list@1'),
  venues: (): Promise<Venue[]> => call('space.venues.list@1'),
  types: (venue: string): Promise<{ id: string; name: string }[]> => call('space.types.list@1', { venue }),
  /** 现在能约哪几天。 */
  dates: (type: string): Promise<string[]> => call('space.dates.list@1', { type }),
  /** date 默认今天。 */
  rooms: (type: string, date?: string): Promise<BookableRoom[]> => call('space.rooms.list@1', { type, date }),
  form: (room: string, date?: string): Promise<BookingForm> => call('space.form.get@1', { room, date }),
  /** 预约。先问用户。participants 是同行人的学号或工号，不含本人。 */
  book: (b: {
    room: string;
    date: string;
    /** HH:mm */
    from: string;
    to: string;
    purpose: string;
    participants?: string[];
    extras?: Record<string, string>;
  }): Promise<void> => call('space.book@1', b),
  /** 取消（id 来自 mine，active 为 true 的才能取消）。先问用户。 */
  cancel: (id: string): Promise<void> => call('space.bookings.cancel@1', { id }),
};

export type Crowding = 'relaxed' | 'moderate' | 'crowded' | 'packed';

/** 体育馆、食堂此刻的人数。要声明 crowd:read。 */
export const crowd = {
  sports: (): Promise<{ site: string; venue: string; inside: number | null; today: number | null }[]> =>
    call('sports.crowd.get@1'),
  canteens: (campus: 'zhongguancun' | 'tongzhou' = 'zhongguancun'): Promise<{
    updatedAt: string;
    places: { name: string; current: number; peak: number; crowding: Crowding }[];
  }> => call('canteen.crowd.get@1', { campus }),
};

export interface Activity {
  id: number;
  name: string;
  begin: string;
  end: string;
  location: string;
  campus: string | null;
  awardsPoints: boolean;
  progress: string;
  registration: string;
  capacity: number;
  registered: number;
}

/** 校园活动。scopes 写 activities:read，报名、取消要 activities:join；参加过的在 permissions 里写 records。 */
export const activities = {
  upcoming: (): Promise<Activity[]> => call('activities.list@1'),
  /** 参加过的，从晚到早，limit 默认 20、最多 50。 */
  joined: (limit?: number): Promise<{ id: number; name: string; begin: string; end: string; location: string }[]> =>
    call('activities.joined@1', { limit }),
  /** 现在能不能报名、能不能取消。label 是学校按钮上的字，如「名额已满」。 */
  registration: (id: number): Promise<{ canRegister: boolean; canCancel: boolean; label: string; note: string }> =>
    call('activities.registration.get@1', { id }),
  /** 报名，用学务中心登记的手机号。先问用户。message 是学校的答复。 */
  register: (id: number): Promise<{ message: string }> => call('activities.register@1', { id }),
  /** 取消报名。先问用户。 */
  cancel: (id: number): Promise<{ message: string }> => call('activities.cancel@1', { id }),
};

/** 办事大厅。找事项在 scopes 里写 hall:read，我的申请在 permissions 里写 records，撤回要 scopes 的 hall:revoke。发起申请用 openPage('hall.apply', { matter: id })。 */
export const hall = {
  /** online 为 false 的只能线下或扫码办理。 */
  search: (keyword: string, limit?: number): Promise<{ id: number; name: string; departments: string[]; online: boolean }[]> =>
    call('hall.matters.search@1', { keyword, limit }),
  applications: (): Promise<{
    id: number; name: string; ongoing: boolean; status: string; node: string | null; created: string; finished: string | null;
    /** 还能撤回。 */
    revocable: boolean;
  }[]> => call('hall.applications.list@1'),
  /** 撤回一条申请（revocable 为 true 的）。先问用户。 */
  revoke: (id: number): Promise<void> => call('hall.applications.revoke@1', { id }),
};

export type RepairKind = 'network' | 'card' | 'billing';
export interface RepairForm {
  name: string;
  description: string;
  /** 受理部门。 */
  department: string;
  fields: {
    name: string;
    label: string;
    type: 'choice' | 'text' | 'longText' | 'dateTime' | 'files' | 'contact';
    required: boolean;
    help: string;
    options: { label: string; value: string }[];
    /** 联系方式学校已有登记，提交时不给就用登记的。 */
    filled: boolean;
  }[];
}

/** 报修：network 网络、card 校园卡、billing 网费。报修表在 scopes 里写 repair:read，报修记录在 permissions 里写 records，提交要 scopes 的 repair:submit。 */
export const repair = {
  /** 这张表要填什么。栏目由学校定，按它画界面，不要写死。 */
  form: (kind: RepairKind): Promise<RepairForm> => call('repair.form.get@1', { kind }),
  /**
   * 提交，提交后不能撤回。先问用户。values 按 form 里的 name 给：choice 给选项的 value，
   * dateTime 写 YYYY-MM-DD HH:mm，files 给 media.pick 的 id 数组。
   */
  submit: (kind: RepairKind, values: Record<string, string | string[]>): Promise<void> =>
    call('repair.submit@1', { kind, values }),
  tickets: (): Promise<{
    id: string;
    kind: 'network' | 'card' | 'billing';
    formNo: string;
    state: 'processing' | 'done' | 'returned' | 'canceled';
    created: string;
  }[]> => call('repair.tickets.list@1'),
};

export interface VisitorOptions {
  campuses: { id: string; name: string }[];
  /** 下面几项是哪个校区的；没给校区又不止一个时为 null。 */
  campus: string | null;
  gates: { id: string; name: string }[];
  /** 从今天起能约几天。 */
  days: number | null;
  needsApprover: boolean;
  approvers: { id: string; name: string }[];
  purposes: string[];
  /** 学校的预约须知。 */
  notice: string;
}
/** 一位访客：以前约过的给 past（visitors.past 的 id），新访客给姓名、手机号、证件号。 */
export type Visitor = (
  | { past: string }
  | { name: string; phone: string; idNumber: string; /** 默认 idCard（身份证）。 */ idType?: 'idCard' | 'passport' | 'other' }
) & {
  /** 车牌号，开车来时给。 */
  plate?: string;
  plateColor?: 'blue' | 'yellow' | 'white' | 'black' | 'green';
  workUnit?: string;
};

/** 替访客预约入校。可选项在 scopes 里写 visitor:read，预约记录、往期访客在 permissions 里写 records，预约、取消要 scopes 的 visitor:book。预约记录不含访客电话。 */
export const visitors = {
  options: (campus?: string): Promise<VisitorOptions> => call('visitor.options.get@1', { campus }),
  /** 以前约过的访客，phone、idNumber 只有末四位。 */
  past: (): Promise<{ id: string; name: string; phone: string; idNumber: string }[]> => call('visitor.past.list@1'),
  /**
   * 预约。先问用户。campus、gates、approvers 给 options 里的 id；purpose 选「其他」时要写 purposeDetail。
   * 部分没约上时 message 是学校给的原因，否则为 null。
   */
  book: (b: {
    campus?: string;
    dates: string[];
    gates: string[];
    visitors: Visitor[];
    purpose: string;
    purposeDetail?: string;
    approvers?: string[];
  }): Promise<{ booked: { id: string; name: string; date: string }[]; message: string | null }> => call('visitor.book@1', b),
  /** 取消，同一次提交的几天、几位一起取消。先问用户。 */
  cancel: (id: string): Promise<void> => call('visitor.cancel@1', { id }),
  bookings: (): Promise<{
    id: string; name: string; purpose: string; start: string; end: string; status: string; campus: string; gates: string;
  }[]> => call('visitor.bookings.list@1'),
};

export interface EvaluationQuestion {
  id: string;
  title: string;
  /** pair 是「满意的方面」「不满意的方面」两栏填空；heading 只是标题。 */
  kind: 'single' | 'multiple' | 'text' | 'pair' | 'heading';
  required: boolean;
  /** text 是选了这一项要不要附文字。 */
  options: { id: string; label: string; level: string; score: number | null; text: 'none' | 'optional' | 'required' }[];
  /** 有 trigger 的题，在 parent 那道题选了这个选项时才答。 */
  parent: string | null;
  trigger: string | null;
  maxLength: number | null;
}
/** 按题目 id：选择题给 options（单选也是数组），填空给 text，两栏的再给 second。 */
export type EvaluationAnswers = Record<
  string,
  { options?: string[]; optionText?: Record<string, string>; text?: string; second?: string }
>;

/** 期末评教。批次在 scopes 里写 evaluation:read，课程与问卷在 permissions 里写 records，保存、提交要 scopes 的 evaluation:submit。先保存、再提交，提交后不能改。 */
export const evaluation = {
  /** distinctRequired 为 true 的，一门课各题不能都选同一档；supported 为 false 的要在网页上评。 */
  batches: (): Promise<{
    id: string; name: string; start: string; end: string; open: boolean; supported: boolean; distinctRequired: boolean;
  }[]> => call('evaluation.batches.list@1'),
  courses: (batch: string): Promise<{
    id: string; name: string; teacher: string; className: string; saved: boolean; submitted: boolean; score: string | null;
  }[]> => call('evaluation.courses.list@1', { batch }),
  form: (batch: string, course: string): Promise<{
    intro: string; fullScore: number; questions: EvaluationQuestion[]; answers: EvaluationAnswers | null;
  }> => call('evaluation.form.get@1', { batch, course }),
  /** 保存几门课的评价，一起问用户一次。每门要给全答案，会盖过之前保存的。 */
  save: (batch: string, items: { course: string; answers: EvaluationAnswers }[]): Promise<{ saved: string[] }> =>
    call('evaluation.save@1', { batch, items }),
  /** 提交几门已保存的评价，提交后不能再改。先问用户。 */
  submit: (batch: string, courses: string[]): Promise<{ submitted: string[] }> =>
    call('evaluation.submit@1', { batch, courses }),
};

export interface NoticeItem {
  id: number;
  title: string;
  org: string;
  publishedAt: string;
  pinned: boolean;
  read: boolean;
}

/** 门户通知公告。要声明 notices:read。 */
export const notices = {
  search: (keyword?: string, limit?: number): Promise<NoticeItem[]> => call('notices.search@1', { keyword, limit }),
  /** 全文，text 是去掉排版的正文。 */
  get: (id: number): Promise<{
    id: number; title: string; org: string; publishedAt: string; text: string; attachments: { name: string; url: string }[];
  }> => call('notices.get@1', { id }),
};

// ---------------------------------------------------------------- 小工具

const DAY = 86400e3;
type DateLike = Date | string | number;
const asDate = (d: DateLike) => (d instanceof Date ? d : new Date(d));
const pad = (n: number) => String(n).padStart(2, '0');
const startOfDay = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate());

export const days = {
  /** 从 d 到现在过了几天（带小数）。 */
  since: (d: DateLike) => (Date.now() - asDate(d).getTime()) / DAY,
  /** d 是今天之后第几天：今天 0、明天 1、昨天 -1。 */
  from: (d: DateLike, now = new Date()) => Math.round((+startOfDay(asDate(d)) - +startOfDay(now)) / DAY),
  /** 截止时间写给人看：今天 18:00 前、明天前、12月13日前、已过期。没有截止是 null。 */
  due(d: DateLike | null | undefined, now = new Date()): string | null {
    if (d == null) return null;
    const at = asDate(d);
    const n = days.from(at, now);
    const time = at.getHours() === 23 && at.getMinutes() === 59 ? '' : ` ${pad(at.getHours())}:${pad(at.getMinutes())}`;
    if (at < now) return '已过期';
    if (n === 0) return time ? `今天${time} 前` : '今天前';
    if (n === 1) return time ? `明天${time} 前` : '明天前';
    return `${at.getMonth() + 1}月${at.getDate()}日前`;
  },
  /** d 那天的某个钟点：days.at(deadline, '18:00')。 */
  at(d: DateLike, hhmm: string): Date {
    const day = asDate(d);
    const [h, m] = hhmm.split(':').map(Number);
    return new Date(day.getFullYear(), day.getMonth(), day.getDate(), h, m);
  },
};

const WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];

/** 千分位：1234567.5 → 1,234,567.5。 */
function group(text: string): string {
  const [int, frac] = text.split('.');
  const grouped = int.replace(/\B(?=(\d{3})+(?!\d))/g, ',');
  return frac == null ? grouped : `${grouped}.${frac}`;
}

/**
 * 数、钱、日期写给人看，按 RUCGo 的写法（金额 ¥4.30、千分位、日期 12月13日 18:00、周三）。
 * 界面上的数、钱、日期都用它，不要自己拼 padStart、toFixed。
 * 要自己走的「3 分钟前」「还有 3 小时」用 <Text time={…} format="relative" /> 或 "countdown"，不用这里的。
 */
export const format = {
  /** 金额（元）：12.5 → ¥12.50，1234 → ¥1,234.00，-16.8 → -¥16.80。存的是分就先除以 100。sign: 正数带 +。 */
  money(yuan: number, { sign = false }: { sign?: boolean } = {}): string {
    const abs = group(Math.abs(yuan).toFixed(2));
    return `${yuan < 0 ? '-' : sign && yuan > 0 ? '+' : ''}¥${abs}`;
  },
  /** 数：千分位，最多 digits 位小数（默认 2），末尾的 0 去掉。1234.50 → 1,234.5。 */
  number(n: number, digits = 2): string {
    const fixed = Math.abs(n).toFixed(digits).replace(/(\.\d*?)0+$/, '$1').replace(/\.$/, '');
    return (n < 0 && Number(fixed) !== 0 ? '-' : '') + group(fixed);
  },
  /** 比例写成百分数：0.62 → 62%，digits 是小数位（默认 0）。 */
  percent(ratio: number, digits = 0): string {
    return `${format.number(ratio * 100, digits)}%`;
  },
  /** 日期：12月13日；不是今年的写年份 2025年12月13日。 */
  date(d: DateLike, now = new Date()): string {
    const at = asDate(d);
    const md = `${at.getMonth() + 1}月${at.getDate()}日`;
    return at.getFullYear() === now.getFullYear() ? md : `${at.getFullYear()}年${md}`;
  },
  /** 日期加钟点：今天 18:00、明天 08:30、昨天 21:10、12月13日 18:00。 */
  time(d: DateLike, now = new Date()): string {
    const at = asDate(d);
    const clock = `${pad(at.getHours())}:${pad(at.getMinutes())}`;
    const n = days.from(at, now);
    const day = n === 0 ? '今天' : n === 1 ? '明天' : n === -1 ? '昨天' : format.date(at, now);
    return `${day} ${clock}`;
  },
  /** 钟点：18:00。 */
  clock(d: DateLike): string {
    const at = asDate(d);
    return `${pad(at.getHours())}:${pad(at.getMinutes())}`;
  },
  /** 星期：周三。 */
  weekday(d: DateLike): string {
    return WEEKDAYS[asDate(d).getDay()];
  },
};

/** 排序用：list.sort(by((p) => p.deadline))。数字、字符串、Date 都行，null/undefined 排最后。 */
export const by =
  <T>(key: (x: T) => number | string | Date | null | undefined) =>
  (a: T, b: T): number => {
    const x = key(a), y = key(b);
    if (x == null) return y == null ? 0 : 1;
    if (y == null) return -1;
    return x < y ? -1 : x > y ? 1 : 0;
  };

// ---------------------------------------------------------------- 数据

// 存进去的 Date 读回来还是 Date。
const ISO = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/;
function revive(v: unknown): unknown {
  if (typeof v === 'string') return ISO.test(v) ? new Date(v) : v;
  if (Array.isArray(v)) return v.map(revive);
  if (v && typeof v === 'object') {
    const o: Record<string, unknown> = {};
    for (const k in v as object) o[k] = revive((v as Record<string, unknown>)[k]);
    return o;
  }
  return v;
}

const isObject = (v: unknown): v is Record<string, unknown> =>
  v != null && typeof v === 'object' && !Array.isArray(v) && !(v instanceof Date);

const loading: Promise<unknown>[] = [];
const storedCells = new Map<string, (saved: unknown) => void>();

// 只画 wrap 的那份：后台那份存了新数据，App 推过来（值与 store 里的一样）。
g.__surfaceSet = (key: string, json: string) => storedCells.get(key)?.(JSON.parse(json));
const unsaved = new Map<string, () => unknown>();

export interface StoredOptions<T> {
  /** 数据结构大改时加一；读到旧版本的数据先交给 migrate。没写过 version 的数据算第 0 版。 */
  version?: number;
  migrate?: (old: any, from: number) => T;
}

/**
 * 存在本机的数据。key 是存储里的名字，定下来就别改（改了就读不到以前的）。
 * 返回的对象或数组是深层响应式的：直接改（list.push(x)、item.done = true），读过它的页面、
 * 通知自动更新，改完自动存。打开应用时先读好再画，不用写加载状态。
 * 以后给初始值加了字段，旧数据读出来会用初始值补上。
 */
export function stored<T extends object>(key: string, initial: T, options: StoredOptions<T> = {}): T {
  let ready = false;
  const save = () => {
    const data = JSON.parse(JSON.stringify(cell.raw));
    return options.version ? { $v: options.version, data } : data;
  };
  const cell = rt.reactive<T>(structuredCopy(initial), {
    gate: () => (ready ? null : promise),
    onChange: () => unsaved.set(key, save),
  });
  const apply = (saved: unknown) => {
    if (saved == null) return;
    let value: any = saved;
    const version = isObject(saved) && typeof saved.$v === 'number' ? (saved.$v as number) : 0;
    if (version) value = (saved as { data: unknown }).data;
    value = revive(value);
    if ((options.version ?? 0) > version && options.migrate) value = options.migrate(value, version);
    if (isObject(initial) && isObject(value)) value = { ...structuredCopy(initial), ...value };
    cell.replace(value as T);
  };
  storedCells.set(key, apply);
  const promise = store.get(key).then(
    (saved) => {
      ready = true;
      apply(saved);
    },
    (e: CapabilityError) => {
      ready = true;
      console.error(`读 ${key} 失败`, e.code);
    },
  );
  loading.push(promise);
  return cell.proxy;
}

function structuredCopy<T>(v: T): T {
  if (v instanceof Date) return new Date(v) as T;
  if (Array.isArray(v)) return v.map(structuredCopy) as T;
  if (isObject(v)) {
    const o: Record<string, unknown> = {};
    for (const k in v) o[k] = structuredCopy(v[k]);
    return o as T;
  }
  return v;
}

// ---------------------------------------------------------------- 短信

export interface Sms {
  id: string;
  from: string;
  body: string;
  at: Date;
}

export interface SmsFilter {
  /** 含其中任一个词的才交给应用。App 在本机先筛；授权时也给用户看这几个词。 */
  contains: string[];
  /** 打开时回看几天，默认 14。 */
  days?: number;
}

const smsListeners: { filter: SmsFilter; handle: (sms: Sms) => void }[] = [];
const smsState = rt.reactive<{ error: ErrorCode | null }>({ error: null }).proxy;
let smsStarted = false;

export const sms = {
  /**
   * 收到符合条件的短信时调 handle，每条只调一次（以后不会再交同一条）。
   * 打开应用时回看最近几天；应用没开着时收到也会调（App 在后台跑一下这个应用，不出界面）。
   */
  on(filter: SmsFilter, handle: (sms: Sms) => void): void {
    smsListeners.push({ filter, handle });
    declarations.sms.push(filter.contains);
  },
  /** 上次读短信的情况：用户没有允许是 'not_permitted'，手机系统没给短信权限是 'declined'，设备读不了是 'not_available'。 */
  get error(): ErrorCode | null {
    return smsState.error;
  },
  list: ({ since, contains, limit }: { since?: Date; contains?: string[]; limit?: number } = {}): Promise<Sms[]> =>
    call('device.sms.list@1', { since: iso(since), contains, limit }).then((list: any[]) =>
      list.map((m) => ({ ...m, at: new Date(m.at) })),
    ),
};

const seenSms = stored<Record<string, number>>('$sms', {});

let scanning = false;

// 叫醒（来了新短信）时再扫一遍。正在扫就等这一遍完了再来。
rt.onWake(() => (smsStarted = false));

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
      smsState.error = (e as CapabilityError).code ?? 'failed';
    }
  }
}

// ---------------------------------------------------------------- 邮件

/** 收件箱里的一封邮件。 */
export interface Mail {
  /** 只给这个应用用；邮件移出收件箱以后就失效。 */
  id: string;
  /** 收信的邮箱地址。 */
  mailbox: string;
  from: { name: string; address: string };
  title: string;
  at: string;
  unread: boolean;
  starred: boolean;
  /** 有附件。 */
  files: boolean;
  /** 能退订的订阅邮件。 */
  subscription: boolean;
}

export interface MailContent extends Omit<Mail, 'subscription' | 'files'> {
  /** 纯文字正文。 */
  text: string;
  to: { name: string; address: string }[];
  cc: { name: string; address: string }[];
  /** size 是字节数。只有名字与大小，读不到附件的内容。 */
  files: { name: string; size: number | null }[];
}

/** 只要一部分邮件：发件人的名字或地址含 from 里任一个词，标题含 title 里任一个词。授权时也给用户看这几个词。 */
export interface MailFilter {
  from?: string | string[];
  title?: string | string[];
}

/** done 是办了几封；skipped 是没动的编号：已经不在收件箱里，或用户恢复过、这次又不是用户点按钮要的。 */
export interface MailTidied {
  done: number;
  skipped: string[];
}

const mailState = rt.reactive({ turn: 0 }).proxy;
// 用户撤销了整理、来了新邮件、改了权限都会叫醒：用 resource 读的列表重取。
rt.onWake(() => {
  mailState.turn++;
});

const tidyMail = (name: string, ids: string | string[], more?: object): Promise<MailTidied> =>
  call(name, { ids, ...more }).then((r) => {
    if (r?.changed) mailState.turn++;
    return { done: r?.done ?? 0, skipped: r?.skipped ?? [] };
  });

/**
 * 用户在 RUCGo 里添加的邮箱，只有收件箱里的。读取要在 permissions 里写 mail，整理要另写 mailManage（也要写 mail），
 * 用户分别允许，并能选哪几个邮箱可用。没有添加邮箱时报 not_available，不会弹窗问。
 *
 * 整理不用再问用户：做完 RUCGo 会提示「已删除 3 封」并提供撤销，后台做的用户在权限页里能看到、能恢复。所以不要自己
 * 再 confirm、再 toast。整理后用 resource 读的列表会自己重取。
 * 用户恢复过的邮件，只有用户再点按钮时才会移走。不能彻底删除，不能发邮件（写好交给 openPage('mail.compose')）。
 * 有新邮件用 on('mail', …)，不要用 every 反复取。
 */
export const mail = {
  /**
   * 新的在前。days 看最近几天（默认 30，最多 365），limit 默认 50、最多 200。failed 是没取到的邮箱地址。
   * 只要一部分的写上 from、title：授权范围也只写这一部分，用户更容易同意。
   */
  list: (options: MailFilter & { unread?: boolean; days?: number; limit?: number } = {}): Promise<{ mails: Mail[]; failed: string[] }> => {
    void mailState.turn;
    return call('mail.messages.list@1', options);
  },
  /** 读正文。不会标为已读。 */
  get: (id: string): Promise<MailContent> => call('mail.messages.get@1', { id }),
  /** 标为已读或未读、加或去掉星标，没给的不动。以下几个一次最多 100 封。 */
  mark: (ids: string | string[], changes: { read?: boolean; starred?: boolean }): Promise<MailTidied> =>
    tidyMail('mail.messages.mark@1', ids, changes),
  /** 移到「归档」，邮箱里没有这个文件夹的先建一个。 */
  archive: (ids: string | string[]): Promise<MailTidied> => tidyMail('mail.messages.move@1', ids),
  /** 移到用户自己的文件夹，folder 是 folders() 给的 id，要和邮件在同一个邮箱。 */
  move: (ids: string | string[], folder: string): Promise<MailTidied> => tidyMail('mail.messages.move@1', ids, { folder }),
  /** 移到「已删除」，邮箱里没有这个文件夹的先建一个。 */
  trash: (ids: string | string[]): Promise<MailTidied> => tidyMail('mail.messages.trash@1', ids),
  /** 能移过去的文件夹。 */
  folders: (): Promise<{ id: string; name: string; mailbox: string }[]> => call('mail.folders.list@1'),
};

// ---------------------------------------------------------------- 事件与读数

/** 一笔新的校园卡流水。amount 单位分，支出为负。at 是交易时刻，foundAt 是 App 发现它的时刻。 */
export interface CardTradeEvent {
  id: number;
  at: string;
  foundAt: string;
  merchant: string;
  kind: string;
  amount: number;
}

/** 一条新的门户通知。noticeId 给 notices.get 读全文。 */
export interface NoticeEvent {
  id: number;
  at: string;
  foundAt: string;
  noticeId: number;
  title: string;
  org: string;
}

/** 状态类事件共有的：at 与 foundAt 都是发现的时刻；was 是变之前的状态，新出现的为 null。 */
interface StateEvent {
  id: number;
  at: string;
  foundAt: string;
  was: string | null;
}

/** 新出的成绩或改了的成绩。本科成绩只在打开 App 取到时比得出（后台取不到）。 */
export interface GradeEvent extends StateEvent {
  term: string;
  course: string;
  /** 首修、重修这类。 */
  attempt: string;
  score: string;
}

/** 图书馆、教室等预约的状态变化。status 是学校给的原文。成长空间的预约不在这里。 */
export interface BookingEvent extends StateEvent {
  bookingId: string;
  room: string;
  date: string;
  from: string;
  to: string;
  status: string;
}

/** 办事大厅申请的进展。status 是学校给的原文，node 是到了哪个环节。 */
export interface ApplicationEvent extends StateEvent {
  applicationId: number;
  name: string;
  status: string;
  node: string | null;
}

/** 报修的进展。 */
export interface RepairEvent extends StateEvent {
  ticketId: string;
  repairKind: 'network' | 'card' | 'billing';
  formNo: string;
  status: 'processing' | 'done' | 'returned' | 'canceled';
}

/** 课程平台（OBE）上新布置的作业，或改了截止。用户自己添加的材料不在这里。用户没登录课程平台时没有。 */
export interface HomeworkEvent {
  id: number;
  at: string;
  foundAt: string;
  /** 同 todos.list 的 id，也交给 openPage('homework', { id })。 */
  homeworkId: string;
  title: string;
  /** 课程名。 */
  course: string;
  /** 哪门课，同 timetable() 里课的 id；课表里没有这门课为 null。 */
  courseId: string | null;
  /** YYYY-MM-DDTHH:mm:ss，没有截止为 null。 */
  due: string | null;
  /** 改了截止的，是原来的截止（原来没有截止是空的）；新布置的为 null。 */
  was: string | null;
}

/** 课程平台上的新课件。at 是上传的时间。 */
export interface CoursewareEvent {
  id: number;
  at: string;
  foundAt: string;
  fileId: string;
  /** 文件名。 */
  name: string;
  course: string;
  courseId: string | null;
}

/** 这个应用添加的待办被用户（或应用自己）勾选完成、恢复成没做完、移除。 */
export interface TodoEvent {
  id: number;
  at: string;
  foundAt: string;
  /** todos.add 返回的那个 id。 */
  todoId: string;
  title: string;
  status: 'done' | 'open' | 'removed';
}

/** 收件箱里新来的一封。约 15 分钟看一次，夜里 0–6 点不看。 */
export interface MailEvent extends Omit<Mail, 'id'> {
  id: number;
  foundAt: string;
  /** mail.get、mail.archive 这些用的编号。 */
  mailId: string;
}

export interface Events {
  /** permissions 写 mail，并写 background。要整理的再写 mailManage 和它的 background。筛选同 mail.list：{ from, title }。 */
  mail: MailEvent;
  /** permissions 写 todos。 */
  todo: TodoEvent;
  /** permissions 写 todos。 */
  homework: HomeworkEvent;
  /** permissions 写 schedule。 */
  courseware: CoursewareEvent;
  /** permissions 写 payments。 */
  'card.trade': CardTradeEvent;
  /** 要声明 notices:read。 */
  notice: NoticeEvent;
  /** permissions 写 grades。 */
  grade: GradeEvent;
  /** permissions 写 records。 */
  booking: BookingEvent;
  /** permissions 写 records。 */
  application: ApplicationEvent;
  /** permissions 写 records。 */
  repair: RepairEvent;
  /** permissions 写 sms。 */
  sms: Sms;
}

/** 一个字段的条件：一个值（相等）、{ contains: 词或词的列表 }（含其中任一个）、{ min, max }（数值范围，含两端）。 */
export type FieldCondition<V> =
  | V
  | (V extends string ? { contains: string | string[] } : never)
  | (V extends number ? { min?: number; max?: number } : never);

/** 每个字段一个条件，都满足才交给应用。在 App 里筛，应用拿不到不满足条件的记录。 */
export type EventFilter<E> = { [K in Exclude<keyof E, 'id' | 'at' | 'foundAt'>]?: FieldCondition<NonNullable<E[K]>> };

const eventCapability: Record<string, string> = {
  'card.trade': 'card.trades.events@1',
  notice: 'notices.events@1',
  grade: 'academic.grades.events@1',
  booking: 'space.bookings.events@1',
  application: 'hall.applications.events@1',
  repair: 'repair.tickets.events@1',
  todo: 'agenda.todos.events@1',
  mail: 'mail.messages.events@1',
  homework: 'courses.homework.events@1',
  courseware: 'courses.files.events@1',
};

const eventListeners: { kind: string; filter: object | null; key: string; handle: (e: any) => unknown }[] = [];
const eventCursors = stored<Record<string, number>>('$events', {});
let eventsStarted = false;
let eventsScanning = false;

/**
 * 有新的 kind 事件（满足 filter 的）时调 handle，每条至少一次、按发生的先后。从装上（第一次
 * 跑到这一行）起算，之前的不交。App 没开着时也会叫醒这个应用来处理（不出界面）。
 * App 每次取到数据时比出新记录，后台约每两小时取一次，所以不是即时的。
 *
 *   on('card.trade', { amount: { min: 1 } }, (t) => { log.push({ at: t.at, yuan: t.amount / 100 }) })
 *   on('notice', { title: { contains: ['奖学金', '助学金'] } }, (n) => …)
 *   on('grade', null, (g) => …)                     // 出了新成绩（g.was 为 null）或成绩改了
 *   on('repair', { status: 'done' }, (r) => …)
 *   on('todo', { status: 'done' }, (t) => …)        // 用户勾选了这个应用添加的待办
 *   on('homework', null, (h) => …)                  // 课程平台有新作业（h.was 为 null）或改了截止
 *   on('courseware', { course: '并行计算' }, (f) => …) // 有新课件
 *   on('mail', { from: '教务处' }, (m) => …)         // 新邮件，m.mailId 给 mail.get 用
 *   on('sms', { contains: ['取件码'] }, (m) => …)   // 同 sms.on
 *
 * handle 可以是 async 的：等它做完才算交过；出错只记日志，不再重交。
 */
export function on<K extends keyof Events>(
  kind: K,
  filter: K extends 'sms' ? SmsFilter : (K extends 'mail' ? MailFilter : EventFilter<Events[K]>) | null,
  handle: (event: Events[K]) => unknown,
): void {
  if (kind === 'sms') return sms.on(filter as SmsFilter, handle as (m: Sms) => void);
  if (!(kind in eventCapability)) throw new Error(`没有 ${String(kind)} 这类事件`);
  eventListeners.push({ kind, filter: filter ?? null, key: `${kind}${JSON.stringify(filter ?? {})}`, handle });
  declarations.events.push(kind);
  if (kind === 'mail') declarations.mail.push((filter ?? {}) as MailFilter);
}

rt.onWake(() => (eventsStarted = false));

async function scanEvents() {
  eventsScanning = true;
  try {
    for (const l of eventListeners) {
      try {
        await scanListener(l);
      } catch (e) {
        console.warn(`读新的 ${l.kind} 出错：${(e as Error)?.message ?? e}`);
      }
    }
  } finally {
    eventsScanning = false;
  }
}

async function scanListener(l: (typeof eventListeners)[number]) {
  const name = eventCapability[l.kind];
  if (!(l.key in eventCursors)) {
    eventCursors[l.key] = (await call(name, { filter: l.filter ?? undefined })).latest;
    return;
  }
  for (;;) {
    const after = eventCursors[l.key];
    const r = await call(name, { after, filter: l.filter ?? undefined, limit: 100 });
    for (const e of r.events) {
      try {
        await l.handle(e);
      } catch (err) {
        console.warn(`处理 ${l.kind} #${e.id} 出错：${(err as Error)?.message ?? err}`);
      }
      eventCursors[l.key] = e.id;
    }
    if (r.events.length < 100) {
      // 筛掉的那些也看过了。
      eventCursors[l.key] = Math.max(eventCursors[l.key], r.latest);
      return;
    }
  }
}

/** 读数的名字：dorm.power 宿舍剩余电量（度），card.balance 校园卡余额（分）。都要在 permissions 里写 card。 */
export type ReadingName = 'dorm.power' | 'card.balance';

/**
 * 最近 days 天（默认 30，最多 180）的读数，按时间排。App 每次取到电量、余额时记一个点（后台约
 * 每两小时一次），相邻两点之间怎么变的要自己算：电量涨了多半是充了电费，降了是用掉的。
 *
 *   const points = await history('dorm.power', { days: 7 })
 */
export function history(name: ReadingName, { days = 30 }: { days?: number } = {}): Promise<{ at: string; value: number }[]> {
  const capability = name === 'dorm.power' ? 'card.power.history@1' : 'card.balance.history@1';
  return call(capability, { days });
}

// ---------------------------------------------------------------- 通知

/**
 * 渠道的三类：reminder 提醒（响、会弹出），update 动态（只进通知栏，不响），
 * ongoing 常驻（划不掉，只放 pinned 的通知）。
 */
export type ChannelKind = 'reminder' | 'update' | 'ongoing';

let declaredChannels: Record<string, { name: string; kind: ChannelKind }> = {};

/**
 * 声明这个应用的通知渠道。系统通知设置里，每个应用一组，组里就是这几条，用户可以
 * 一条条关、改响不响。通知用 channel: 'key' 指定走哪条；不声明就只有默认的一条。
 *
 *   channels({ arrived: { name: '新快递', kind: 'update' }, due: { name: '截止提醒', kind: 'reminder' } })
 */
export function channels(spec: Record<string, { name: string; kind: ChannelKind }>): void {
  declaredChannels = spec;
  declarations.channels = spec;
}

function channelRef(key: string | undefined): ChannelRef | undefined {
  if (key == null) return undefined;
  const c = declaredChannels[key];
  if (!c) throw new Error(`通知渠道 ${key} 没有在 channels() 里声明`);
  return { key, ...c };
}

export interface NotificationSpec {
  /** 同一个 id 就是同一条通知：再算出来内容变了就是更新。 */
  id: string;
  /** 走哪个渠道（channels() 里的 key）。不给走默认的。 */
  channel?: string;
  title: string;
  body?: string;
  /** 常驻，划不掉。 */
  pinned?: boolean;
  /** 到这个时刻才发（提醒）。不给就是现在就显示。 */
  at?: Date;
  /**
   * 按钮，最多三个。点了在后台调 onPress，不打开 App；要用户确认的事（约房间这种）给
   * open: true，点了打开应用再调。只想打开应用就只写 { label, open: true }。点通知本身总是打开应用。
   */
  actions?: ({ label: string; onPress: () => void; open?: boolean } | { label: string; onPress?: () => void; open: true })[];
}

type Maybe<T> = T | null | undefined | false | 0 | '';
let notificationsFn: (() => Maybe<NotificationSpec>[]) | null = null;
let notificationsDirty = true;
let current: Record<string, NotificationSpec> = {};
let pendingActions: { id: string; tries: number }[] = [];
const sentNotifications = stored<Record<string, string>>('$notify', {});

/**
 * 通知栏此刻该有的通知。要先请求授权，见 permission()。fn 用到的数据一变就重算：新的发出去，变了的更新，没了的撤掉。
 * 到期提醒也写在这里（给 at），件处理掉了、提醒时间改了，都会跟着撤或改期。
 */
export function notifications(fn: () => Maybe<NotificationSpec>[]): void {
  notificationsFn = fn;
  notificationsDirty = true;
}

// 用户不允许了通知，App 会把发过的都撤掉；后来又允许了，该有的重新发一遍。
rt.onWake(() => {
  if (!notifyRefused && !Object.keys(sentNotifications).length) return;
  call('permission.get@1', { permission: 'notify' }).then((r: PermissionState) => {
    const refused = notifyRefused;
    notifyRefused = r.status !== 'granted';
    if (!refused || notifyRefused) return;
    for (const id of Object.keys(sentNotifications)) delete sentNotifications[id];
    notificationsDirty = true;
  }, () => {});
});

const signature = (n: NotificationSpec) =>
  JSON.stringify([n.title, n.body ?? '', !!n.pinned, n.at ? +n.at : 0, (n.actions ?? []).map((a) => [a.label, !!a.open]), n.channel ?? '']);

function reconcile() {
  if (!notificationsFn || !notificationsDirty || rt.suspended()) return;
  let list: Maybe<NotificationSpec>[];
  try {
    notificationsDirty = false;
    list = rt.observe(notificationsFn, () => (notificationsDirty = true));
  } catch (e) {
    // 数据还没读好：读好时会触发重算。
    if (e && typeof (e as Promise<unknown>).then === 'function') {
      notificationsDirty = true;
      return;
    }
    throw e;
  }
  const now = Date.now();
  const next: Record<string, string> = {};
  current = {};
  for (const n of list) {
    if (!n) continue;
    current[n.id] = n;
    const sig = signature(n);
    // 到点已经发过的提醒：不再排，也不撤（还在通知栏里）。
    if (n.at && +n.at <= now) {
      if (n.id in sentNotifications) next[n.id] = sentNotifications[n.id];
      continue;
    }
    next[n.id] = sig;
    if (sentNotifications[n.id] === sig) continue;
    const buttons = (n.actions ?? []).map((a, i) => ({ id: `${n.id}#${i}`, label: a.label, open: !!a.open }));
    const channel = channelRef(n.channel);
    if (n.at) notify.schedule(n.id, n.at, n.title, n.body ?? '', buttons, channel);
    else if (n.pinned) notify.pin(n.id, n.title, n.body ?? '', buttons, channel);
    else notify.send(n.title, n.body ?? '', n.id, buttons, channel);
  }
  for (const id of Object.keys(sentNotifications)) if (!(id in next)) notify.cancel(id);
  for (const id of Object.keys(sentNotifications)) if (!(id in next)) delete sentNotifications[id];
  for (const [id, sig] of Object.entries(next)) if (sentNotifications[id] !== sig) sentNotifications[id] = sig;
}

// ---------------------------------------------------------------- 定时

const everyJobs: { minutes: number; run: () => unknown }[] = [];
const lastRun = stored<Record<string, number>>('$every', {});
const runningJobs = new Set<number>();
const refusedJobs = new Set<number>();
rt.onWake(() => {
  for (const i of refusedJobs) lastRun[i] = 0;
  refusedJobs.clear();
});

/**
 * 隔 minutes 分钟跑一次 run（比如去学校系统看一眼）。App 没开着时也跑：后台最短 15 分钟
 * 叫醒一次，没到间隔的跳过；夜里 0–6 点不叫醒。打开应用时到了间隔也会跑一次。
 *
 *   every(30, async () => { for (const w of watches) w.slots = await spaces.slots(w.room) })
 */
export function every(minutes: number, run: () => unknown): void {
  everyJobs.push({ minutes: Math.max(15, minutes), run });
  declarations.every = Math.min(declarations.every ?? Infinity, Math.max(15, minutes));
}

/** 马上跑一遍 every 的任务（比如用户下拉刷新），不等间隔。 */
export function runNow(): Promise<void> {
  // 数据还没从存储读好时先等着，任务里读到的才是存下的那份。
  return Promise.all(loading)
    .then(() => Promise.all(everyJobs.map((_, i) => runJob(i))))
    .then(() => {});
}

async function runJob(i: number) {
  if (runningJobs.has(i)) return;
  runningJobs.add(i);
  lastRun[i] = Date.now();
  try {
    await everyJobs[i].run();
  } catch (e) {
    // 用户还没允许在后台读：允许了马上补一遍。
    if ((e as CapabilityError)?.code === 'not_permitted') refusedJobs.add(i);
    console.warn(`定时任务出错：${(e as Error)?.message ?? e}`);
  } finally {
    runningJobs.delete(i);
  }
}

function runDueJobs() {
  const now = Date.now();
  // 后台叫醒的时刻有出入（系统会推迟几分钟），留一分钟余地，免得 15 分钟的任务隔一次才跑。
  everyJobs.forEach((job, i) => {
    if (now - (lastRun[i] ?? 0) >= job.minutes * 60e3 - 60e3) runJob(i);
  });
}

// ---------------------------------------------------------------- 设置页

/**
 * 这个应用的设置页。写了以后，App 设置里这个应用的管理页、应用右上角的「⋯」里都有「设置」，点了打开它，自己的页面上
 * 不用再放设置按钮。page 和 open() 打开的页面一样写，最外层是 <Page title="设置">。
 *
 *   settings(Settings);
 *
 * 只改 App 别处、没有自己页面的应用可以只写设置页，不写 export default：打开应用就是它，这时标题写应用名。
 */
export function settings(page: Component): void {
  declarations.settings = true;
  rt.page('settings', () => page({}));
}

// ---------------------------------------------------------------- 磁贴

/** 磁贴的大小，以格计：宽 1–4、高 1–2。 */
export interface TileSize {
  w: number;
  h: number;
}

const TILE_SIZES: TileSize[] = [1, 2, 3, 4].flatMap((w) => [1, 2].map((h) => ({ w, h })));
let tileFn: ((size: TileSize) => JSX.Element | null) | null = null;
let tileDirty = true;
let tileButtons: Record<string, () => void> = {};
const publishedTile = stored<{ sig: string }>('$tile', { sig: '' });

/**
 * 「今天」页上这个应用的磁贴。按尺寸写结构（w、h 是格数），组件自己会按放得下的
 * 多少排：Text fit 缩字号、List 放几行算几行再加一句「还有 N 件」。用到的数据变了
 * 自动重算，有变化才交给 App 存下；App 没开着时后台跑出来的也一样。
 *
 *   tile(({ w, h }) => <Tile level="calm">{w === 1 ? <Stat … /> : …}</Tile>)
 */
export function tile(fn: (size: TileSize) => JSX.Element | null): void {
  tileFn = fn;
  declarations.tile = true;
  tileDirty = true;
}

/** 把磁贴的元素树展开成纯数据：函数组件调掉，按钮换成编号，别的函数去掉。 */
function expand(el: any, buttons: Record<string, () => void>): any[] {
  if (el == null || el === false || el === true) return [];
  if (Array.isArray(el)) return el.flatMap((x) => expand(x, buttons));
  if (typeof el === 'string' || typeof el === 'number') return [{ t: 'Text', p: { text: String(el) }, c: [] }];
  if (typeof el.type === 'function') {
    return expand(el.type(rt.propsOf(el)), buttons);
  }
  const p: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(el.props ?? {})) {
    if (k === 'children' || v === undefined) continue;
    if (typeof v === 'function') {
      if (k === 'onPress') {
        const id = `tile#${Object.keys(buttons).length}`;
        buttons[id] = v as () => void;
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
  const buttons: Record<string, () => void> = {};
  let sizes: Record<string, unknown>;
  try {
    tileDirty = false;
    sizes = rt.observe(() => {
      const out: Record<string, unknown> = {};
      for (const size of TILE_SIZES) {
        const [tree] = expand(tileFn!(size), buttons);
        if (tree) out[`${size.w}x${size.h}`] = tree;
      }
      return out;
    }, () => (tileDirty = true));
  } catch (e) {
    if (e && typeof (e as Promise<unknown>).then === 'function') {
      tileDirty = true;
      return;
    }
    throw e;
  }
  tileButtons = buttons;
  const sig = JSON.stringify(sizes);
  if (sig === publishedTile.sig) return;
  publishedTile.sig = sig;
  call('tile.publish@1', { sizes }).catch((e) => {
    publishedTile.sig = '';
    console.warn(`磁贴没交上：${e?.message ?? e}`);
  });
}

/** 改 App 的各处怎么画，见 wrap()。 */
const wraps = new Map<string, (props: any, original: any) => Drawn>();
const twice = new Set<string>();

// ---------------------------------------------------------------- 对外接口

/**
 * 对外公开的数据。别的应用 `import { waiting } from 'app:parcels'` 读它，Remi 也能查。
 * 应用每跑完一步算一次，有变化才交给 App 存下：读的时候不用把这个应用跑起来。
 * 时间交出去是绝对时间（ISO），别交「明天」这种说法。
 */
export interface View<T> {
  readonly kind: 'view';
  readonly describe: string;
  readonly type: Schema<T>;
  readonly get: () => T;
}
export function view<T>(get: () => T, options: { describe: string; type: Schema<T>; card?: Card<T> }): View<T> {
  return { kind: 'view', get, ...options, card: cardOf(options.card) } as View<T>;
}

/**
 * 在 Remi 的回答里把数据画成一张卡片：写在 view、action 的 card 里，参数是 view 的值、动作的返回值（时间是 ISO 文字）。
 * Remi 用到时决定要不要放、放在哪。卡片的外框和标题由 App 画，这里交回里面的内容：Row、Text、Badge、Button 这些。
 * 规矩同 wrap：只读数据、算界面，按钮照常写。重开旧对话时照当时的数据再画一遍；应用删了，只剩标题。
 *
 *   export const waiting = view(() => parcels.filter((p) => !p.picked), {
 *     describe: '待取的快递',
 *     type: s.list({ code: s.string('取件码'), place: s.string() }),
 *     card: (list) => <>{list.map((p) => <Row title={p.code} value={p.place} />)}</>,
 *   });
 */
export type Card<T> = (value: T) => Drawn;

// 每张卡片是一处只归这个应用的包装点，编号写进清单的 exports。
let cards = 0;
function cardOf(card?: Card<any>): string | undefined {
  if (!card) return undefined;
  const point = `remi.card:${cards++}`;
  wraps.set(point, (value) => card(value));
  if (surface) g.__reg('wrap', point, (props: unknown) => renderWrap(point, props, []) ?? null);
  return point;
}

/**
 * 对外公开的动作。别的应用、Remi 调它时，App 把这个应用叫起来（不出界面）跑 run，等它做完，把返回值交回去。
 * 有返回值的用 output 写明形状。做不成就抛错，写清原因：Remi 会照着告诉用户。要在 30 秒内做完。
 * consequence：local 只改本机（默认），write 改了别处的东西（调之前要用户确认）。
 * always：Remi 平时要先查找才用得到应用的动作；写 true 就一直摆在它的工具里，每次提问都会占用一些字数，只给它
 * 随时要用的（如记住一件事）。
 *
 *   export const markPicked = action(
 *     { describe: '将快递标为已取', input: s.object({ code: s.string('取件码') }), output: s.object({ left: s.number('还有几件待取') }) },
 *     ({ code }) => {
 *       const p = parcels.find((x) => x.code === code);
 *       if (!p) throw new Error(`没有取件码为 ${code} 的快递`);
 *       …
 *     },
 *   );
 */
export interface Action<I, R = void> {
  readonly kind: 'action';
  readonly describe: string;
  readonly input: Schema<I>;
  readonly output?: Schema<R>;
  readonly consequence: 'local' | 'write';
  readonly always?: boolean;
  readonly run: (input: I) => R | Promise<R>;
  (input: I): Promise<R>;
}
export function action<I, R = void>(
  options: { describe: string; input: Schema<I>; output: Schema<R>; consequence?: 'local' | 'write'; always?: boolean; card?: Card<R> },
  run: (input: I) => R | Promise<R>,
): Action<I, R>;
export function action<I>(
  options: { describe: string; input: Schema<I>; consequence?: 'local' | 'write'; always?: boolean },
  run: (input: I) => void | Promise<void>,
): Action<I>;
export function action(options: any, run: (input: any) => unknown): any {
  // 在自己应用里直接调就是调函数本身。
  const fn = async (input: unknown) => run(options.input.parse(input, '参数'));
  return Object.assign(fn, { kind: 'action' as const, consequence: options.consequence ?? 'local', run, ...options, card: cardOf(options.card) });
}

/** 应用导出的 view / action（打包时挂在 globalThis.__app 上）。 */
function exported(): Record<string, View<unknown> | Action<unknown, unknown>> {
  const out: Record<string, any> = {};
  for (const [k, v] of Object.entries(g.__app ?? {})) {
    if (v && ((v as any).kind === 'view' || (v as any).kind === 'action')) out[k] = v;
  }
  return out;
}

const toJson = (v: unknown): unknown => JSON.parse(JSON.stringify(v ?? null));

let viewsDirty = true;
const publishedViews = stored<{ sig: string }>('$views', { sig: '' });

function reconcileViews() {
  if (!viewsDirty || rt.suspended()) return;
  const views = Object.entries(exported()).filter(([, v]) => v.kind === 'view') as [string, View<unknown>][];
  if (!views.length) {
    viewsDirty = false;
    return;
  }
  let values: Record<string, unknown>;
  try {
    viewsDirty = false;
    values = rt.observe(() => Object.fromEntries(views.map(([k, v]) => [k, toJson(v.get())])), () => (viewsDirty = true));
  } catch (e) {
    if (e && typeof (e as Promise<unknown>).then === 'function') {
      viewsDirty = true;
      return;
    }
    throw e;
  }
  const sig = JSON.stringify(values);
  if (sig === publishedViews.sig) return;
  publishedViews.sig = sig;
  call('app.publish@1', { views: values }).catch((e) => {
    publishedViews.sig = '';
    console.warn(`公开的数据没交上：${e?.message ?? e}`);
  });
}

/** rucgo call 调了这个应用的动作：编号是 `export:名字`，参数跟在第一个换行后面。结果写在日志里。 */
function runExport(id: string) {
  const nl = id.indexOf('\n');
  const name = id.slice('export:'.length, nl < 0 ? undefined : nl);
  runAction(name, nl < 0 ? undefined : JSON.parse(id.slice(nl + 1))).then(
    (v) => v !== undefined && console.log(`动作 ${name} 返回 ${JSON.stringify(v)}`),
    (e) => console.error(`动作 ${name} 出错：${e?.message ?? e}`),
  );
}

/** 别人调了这个应用的动作，等着结果：编号是 `call:名字`，换行后是 {call, input}。 */
function answerCall(id: string) {
  const nl = id.indexOf('\n');
  const { call: callId, input } = JSON.parse(id.slice(nl + 1));
  const done = (ok: boolean, value: unknown) => call('plugin.return@1', { call: callId, ok, value }).catch(() => {});
  runAction(id.slice('call:'.length, nl), input ?? undefined).then(
    (v) => done(true, toJson(v)),
    (e) => done(false, String((e as Error)?.message ?? e)),
  );
}

async function runAction(name: string, input: unknown): Promise<unknown> {
  const a = exported()[name];
  if (!a || a.kind !== 'action') throw new Error(`没有动作 ${name}`);
  return (a as Action<unknown, unknown>)(input);
}

/**
 * 别的应用（`import … from 'app:parcels'` 由打包工具换成这个）。view 是响应式的：读到
 * 的值变了，用到它的界面自动刷新；应用叫醒时重读一次。
 */
export function remoteApp(id: string) {
  return {
    view<T extends object>(name: string): T {
      const cell = rt.reactive<any>([]);
      const load = () =>
        call('app.read@1', { app: id, name }).then(
          (v) => cell.replace(v ?? []),
          (e) => console.warn(`读 ${id}.${name} 失败：${e?.message ?? e}`),
        );
      load();
      rt.onWake(load);
      return cell.proxy as T;
    },
    /** 做完才返回；那个应用做不成时拒绝，message 是它写的原因。 */
    action<I, R = void>(name: string): (input: I) => Promise<R> {
      return (input: I) => call('app.action@1', { app: id, name, input });
    },
  };
}

// ---------------------------------------------------------------- 改 App

// 包装点、服务的类型由 App（Dart）生成，见 points.ts。
import type { WrapPoints, Places, Edits, Services, Lists, Actions, Replaceable } from './points.ts';
export type {
  Lesson, PromptInput, PromptSection, TimetableData, TimetableCourse, CourseMeeting, ScheduleItem, CardAccountData,
  TradeItem, DormData, GradeItem, AgendaTodo, AgendaEvent, GivenTodo, GivenEvent, SpaceAction,
  CourseDetail, ListedNotice, ActivityItem, BookingItem, CommunityBooking, ApplicationItem, RepairItem, VisitorItem, WrapPoints, Places,
  Edits, Services, Lists, Actions, Replaceable,
} from './points.ts';

/** wrap 里的原组件：放在哪里，App 原来的样子就画在哪里。往里放东西见 wrap。 */
export function Original(props: { flex?: number; children?: Child } = {}): JSX.Element {
  return g.__h('Original', props, props.children);
}

/** 给按钮、Box 的 onPress：打开 App 原来点这一条会打开的详情。整个重画时用，直接写 onPress={Original.open}。 */
Original.open = (): void => {};

const part = (name: string) => (props: { children?: Child }): JSX.Element => g.__h(`Original.${name}`, null, props.children);
/** 标题后面：一个 Badge、图标或几个字。 */
Original.AfterTitle = part('AfterTitle');
/** 接在原来的说明下面：一两行字、几个 Badge。 */
Original.BelowInfo = part('BelowInfo');
/** 右上角：一个小图标或一两个字。 */
Original.TopRight = part('TopRight');

/**
 * wrap 交给你的 Original。能改的字段见 points.ts 的 Edits，只改这一处显示的，不改数据；能往里放的位置见 Places；
 * 详情（.detail@1）要加的直接写在里面。
 */
export type OriginalOf<K extends keyof WrapPoints> = {
  (
    props: {
      flex?: number;
      /** 变淡。 */
      dimmed?: boolean;
      /** 标题划掉。 */
      struck?: boolean;
    } & (K extends keyof Edits ? Partial<Pick<WrapPoints[K], Edits[K] & keyof WrapPoints[K]>> : {}) &
      (K extends keyof Places | `${string}.detail@${number}` ? { children?: Child } : {}),
  ): JSX.Element;
  open: () => void;
} & (K extends keyof Places ? Pick<typeof Original, Places[K]> : {});

type Drawn = JSX.Element | null | undefined | false;

/**
 * 改 App 里的一个组件（point）：交回新的样子，<Original /> 是原来的样子。用到的数据（参数和 stored）一变就重画。
 * 交回什么就显示什么，没写 Original 原来的内容就没有了；每一处只写一个 wrap。
 *
 * 改原来写着的字、变淡、划掉、换课程颜色，写在 Original 的属性上；往里加东西，写在 Original 里面，用
 * Original.AfterTitle（标题后面）、Original.BelowInfo（原来的说明下面）、Original.TopRight（右上角，课和日程才有）
 * 说明放在哪，由 App 让出地方。没有要加的写 null 或 false，不占地方：
 *
 *   wrap('agenda.lesson@1', (lesson, Original) => (
 *     <Original {...lesson} dimmed={skipped(lesson)}>
 *       <Original.BelowInfo>{missed(lesson) > 0 && <Text>{`缺 ${missed(lesson)} 次`}</Text>}</Original.BelowInfo>
 *     </Original>
 *   ))
 *
 * 这几个位置只放得下 Text、Badge、Icon，默认用这一条的字色和小字号，不用写 role、tone。几个应用都放时依次排开。
 *
 * 详情（名字以 .detail@1 结尾）要加的几行（Row）、一组（Section）、几个按钮直接写在 Original 里面，放在哪由 App 定：
 *
 *   wrap('agenda.lesson.detail@1', (c, Original) => (
 *     <Original>
 *       <Row title="缺勤" value={`${absent(c)} 次`} onPress={() => open(Absence, { course: c.course })} />
 *     </Original>
 *   ))
 *
 * 除了详情，也能不用 Original 整个重画。重画课时底色用 lesson.color，点开原来的详情用 Original.open：
 *
 *   wrap('agenda.lesson@1', (lesson, Original) => <Box bg={lesson.color} radius="inner" pad="xs" onPress={Original.open}><Text>{lesson.name}</Text></Box>)
 *
 * remi.settings@1、shell.above-bar@1 原来是空的，直接交回要放的东西。
 *
 * 画是在 App 的界面线程里算的，每次滚动、重建都可能再算：只读数据、算界面，不要在里面改数据、
 * 调能力、取「此刻」。按钮（onPress 等）照常写，和应用自己界面里的一样：改数据、调能力、open、sheet、confirm、
 * toast 都行，打开的页面压在用户正看着的那一页上。
 *
 * 名字以 page. 开头的是 App 的整页：交回一个 <Page> 就整页换掉，<Original /> 是原来那一整页。整页和
 * 应用自己的页面一样写，state、resource、open、调能力都行；应用里只开着一份，stored 是同一份。
 *
 *   wrap('page.card@1', () => <CardHome />)
 */
export function wrap<K extends keyof WrapPoints & string>(
  point: K,
  fn: (props: WrapPoints[K], Original: OriginalOf<K>) => Drawn,
): void;
export function wrap(point: string, fn: (props: any, original: any) => Drawn): void {
  const again = wraps.has(point);
  wraps.set(point, fn);
  // 同一处写两遍，后一遍算数，不登记两次；rucgo check 会指出来。
  if (again) return void twice.add(point);
  declarations.wraps.push(point);
  // App 的整页由后台那份画，是活的界面：能用 state、resource，能调能力。
  if (point.startsWith('page.')) return rt.page(point, ({ data }: { data: any }) => wraps.get(point)!(data, Original));
  if (surface) g.__reg('wrap', point, (props: unknown) => renderWrap(point, props, []) ?? null);
}

/** 画一次：交回 {t, p, c} 树，处理函数换成 {$h: 第几个}（点了按编号回放）。 */
function renderWrap(point: string, props: unknown, handlers: Function[]): unknown {
  const fn = wraps.get(point);
  if (!fn) return null;
  const trees = expandWrap(fn(props, Original), handlers);
  return trees.length > 1 ? { t: 'Pieces', p: {}, c: trees } : trees[0];
}

function expandWrap(el: any, handlers: Function[]): any[] {
  if (el == null || el === false || el === true) return [];
  if (Array.isArray(el)) return el.flatMap((x) => expandWrap(x, handlers));
  if (typeof el === 'string' || typeof el === 'number') return [{ t: 'Text', p: { text: String(el) }, c: [] }];
  if (typeof el.type === 'function') return expandWrap(el.type(rt.propsOf(el)), handlers);
  const p: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(el.props ?? {})) {
    if (k === 'children' || v === undefined) continue;
    p[k] = handlersIn(v, handlers);
  }
  return [{ t: el.type, p, c: expandWrap(el.children, handlers) }];
}

/** 参数里的函数（包括 swipe 这类数组里的 onPress）换成编号。 */
function handlersIn(v: unknown, handlers: Function[]): unknown {
  // 打开原来的详情由 App 做，编号 -1（lib/plugins/ui.dart 的 originalOpen）。
  if (v === Original.open) return { $h: -1 };
  if (typeof v === 'function') {
    handlers.push(v);
    return { $h: handlers.length - 1 };
  }
  if (Array.isArray(v)) return v.map((x) => handlersIn(x, handlers));
  if (isObject(v)) {
    const o: Record<string, unknown> = {};
    for (const k in v) if (v[k] !== undefined) o[k] = handlersIn(v[k], handlers);
    return o;
  }
  return v;
}

// 检查模式（rucgo check）：每个包装点拿几份样例数据各画一遍，看出错没有、有没有在画的时候改数据。
g.__tryWraps = (json: string) => {
  const samples = JSON.parse(json) as Record<string, unknown[]>;
  const out: Record<string, unknown[]> = {};
  for (const point of wraps.keys()) {
    // 整页由宿主真的画一遍来查。
    if (point.startsWith('page.')) continue;
    // 卡片的样例由宿主按 output、type 的形状给。
    if (point.startsWith('remi.card:') && !samples[point]) continue;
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
        return { props, error: String((e as Error)?.message ?? e) };
      }
    });
  }
  unsaved.clear();
  return JSON.stringify(out);
};

/** wrap 里的按钮被点了：编号是 `wrap:包装点`，换行后是 {props, handler, value}。重画一遍找到它。 */
function replayWrap(id: string) {
  const nl = id.indexOf('\n');
  const point = id.slice('wrap:'.length, nl);
  const { props, handler, value } = JSON.parse(id.slice(nl + 1));
  rt.at?.('wrap');
  const handlers: Function[] = [];
  renderWrap(point, props, handlers);
  const fn = handlers[handler];
  if (!fn) return console.warn(`${point} 的第 ${handler} 个按钮不在了`);
  Promise.resolve(fn(value)).catch((e) => console.error(`${point} 的按钮出错：${e?.message ?? e}`));
}

const hooks: ((args: any, result: any) => unknown)[] = [];

/**
 * App 的服务给出结果之后，改它再交出去：fn(结果, 参数) 返回改过的结果。在后台那份应用里跑，
 * 可以读 stored、调能力；要快（每次 Remi 提问都会过一遍），慢了这次当没装。
 *
 *   after('agent.prompt.turn@1', (sections) => [...sections, { id: 'diet', text: `今天吃了 ${log.length} 顿` }])
 */
export function after<K extends keyof Services>(
  name: K,
  fn: (result: Services[K][1], args: Services[K][0]) => Services[K][1] | Promise<Services[K][1]>,
): void;
/** App 办完一件事之后知道一声：fn(结果, 办的什么)。已经办成了，返回什么都不起作用。 */
export function after<K extends keyof Actions>(
  name: K,
  fn: (result: Actions[K][1], args: Actions[K][0]) => void | Promise<void>,
): void;
export function after(name: string, fn: (result: any, args: any) => unknown): void {
  declarations.hooks.push({ kind: 'after', name });
  hooks.push((args, result) => fn(result, args));
}

/**
 * 往 App 的列表里加这个应用自己的几项：fn(参数) 返回全部要列的，用到的 stored 变了会重算，不再返回的就从列表里
 * 消失。同一件事每次给同一个 id。用户看得到是哪个应用列的，点开就是这个应用；能隐藏，不能在列表里勾选或修改。
 *
 *   provide('agenda.todos@1', () => parcels.filter((p) => !p.taken).map((p) => ({ id: p.code, title: `取快递 ${p.code}` })))
 *   provide('agenda.events@1', ({ from, to }) => lessons.filter((l) => l.start.slice(0, 10) <= to && l.end.slice(0, 10) >= from))
 */
export function provide<K extends keyof Lists>(name: K, fn: (args: Lists[K][0]) => Lists[K][1][] | Promise<Lists[K][1][]>): void {
  declarations.hooks.push({ kind: 'provide', name });
  hooks.push((args) => fn(args));
}

/** App 的服务开始做之前，改它的参数：fn(参数) 返回改过的参数。列表（Lists 里的）只能用 provide 和 after。 */
export function before<K extends Exclude<keyof Services, keyof Lists>>(
  name: K,
  fn: (args: Services[K][0]) => Services[K][0] | Promise<Services[K][0]>,
): void;
/**
 * App 办一件事之前先过一遍：fn(要办什么)。不拦就什么都不返回，要拦就 stop(原因)。
 * 从页面、Remi、别的应用发起的都会经过。内容用户已经确认过，改它不起作用。
 *
 *   before('action.space.book@1', async (book) => {
 *     if (await clash(book)) stop('与「并行计算」时间冲突', { canContinue: true });
 *   })
 */
export function before<K extends keyof Actions>(name: K, fn: (args: Actions[K][0]) => void | Promise<void>): void;
export function before(name: string, fn: (args: any) => unknown): void {
  declarations.hooks.push({ kind: 'before', name });
  hooks.push((args) => fn(args));
}

/**
 * 整个代替 App 自带的一项（能代替的见 points.ts 的 Replaceable）：启用这个应用以后，自带的那一套都不再起作用，
 * 要它做的事由这个应用用 action、after、wrap 补上。它存着的内容留着，停用、删除这个应用，它就回来。
 *
 *   replace('remi.memory');
 */
export function replace(id: keyof Replaceable): void {
  declarations.replaces.push(id);
}

/**
 * 给 Remi 一份做法说明：某类事该按什么步骤做、要注意什么。Remi 平时只看得到 name 和 description，遇到相符的事才
 * 读 body，所以 description 写清什么时候用，body 用 Markdown 写步骤，可以提到这个应用的动作。
 * name 用小写字母、数字、连字符。要改 App 自带的那份，先 replace('remi.skills.…')，再写自己的。
 *
 *   skill({
 *     name: 'group-meeting',
 *     description: '安排组会。用户说约组会、改组会时间时使用。',
 *     body: `1. 先用 freeSlots 查大家都有空的时间。\n2. …`,
 *   });
 */
export function skill(options: { name: string; description: string; body: string }): void {
  declarations.skills.push({ name: options.name, description: options.description, body: options.body });
}

class Stop extends Error {
  readonly canContinue: boolean;

  constructor(reason: string, canContinue: boolean) {
    super(reason);
    this.canContinue = canContinue;
  }
}

/**
 * 在 before 里拦下这件事，reason 给用户看。canContinue 为真时只是提醒，用户可以选择继续办理。
 */
export function stop(reason: string, options: { canContinue?: boolean } = {}): never {
  throw new Stop(reason, options.canContinue ?? false);
}

/** 第 i 个处理函数什么都没改时该交回的。办理类的 before 不拦就是空。 */
function unchanged(i: number, args: unknown, result: unknown) {
  const { kind, name } = declarations.hooks[i];
  return name.startsWith('action.') ? undefined : kind === 'after' ? result : kind === 'provide' ? [] : args;
}

/** App 调了这个应用的 after/before/provide：编号是 `hook:第几个`，换行后是 {call, args, result}。 */
function runHook(id: string) {
  const nl = id.indexOf('\n');
  const i = Number(id.slice('hook:'.length, nl));
  const { call: callId, args, result } = JSON.parse(id.slice(nl + 1));
  const done = (ok: boolean, value: unknown) =>
    call('plugin.return@1', { call: callId, ok, value: toJson(value) }).catch(() => {});
  Promise.resolve()
    .then(() => hooks[i](args, result))
    .then(
      (v) => done(true, v),
      (e) =>
        // 用户没有允许它读要用的数据：当作这个应用不参与，不拦住用户，也不算出错。
        (e as CapabilityError)?.code === 'not_permitted'
          ? done(true, unchanged(i, args, result))
          : done(false, e instanceof Stop ? { stop: e.message, canContinue: e.canContinue } : String(e?.message ?? e)),
    );
}

// 通知按钮的编号是「id#第几个」：重算后找到那个 onPress。应用还没准备好时先排着。
rt.onNotificationAction((id) => pendingActions.push({ id, tries: 0 }));

function runActions() {
  if (!pendingActions.length || rt.suspended() || (notificationsFn && notificationsDirty) || (tileFn && tileDirty)) return;
  const left: typeof pendingActions = [];
  for (const a of pendingActions) {
    if (a.id.startsWith('export:')) {
      runExport(a.id);
      continue;
    }
    if (a.id.startsWith('call:')) {
      answerCall(a.id);
      continue;
    }
    if (a.id.startsWith('wrap:')) {
      replayWrap(a.id);
      continue;
    }
    if (a.id.startsWith('hook:')) {
      runHook(a.id);
      continue;
    }
    const [id, i] = a.id.split('#');
    const action = id === 'tile' ? { onPress: tileButtons[a.id] } : current[id]?.actions?.[Number(i)];
    if (action?.onPress) action.onPress();
    else if (++a.tries < 20) left.push(a);
  }
  pendingActions = left;
}

// ---------------------------------------------------------------- 每步收尾

// 所有 stored 都读好之后才对通知、扫短信（应用的数据在 App.tsx 顶层声明，比 SDK 晚）。
let ready = false;
let waiting = false;

rt.afterStep(() => {
  if (!ready) {
    if (!waiting) {
      waiting = true;
      Promise.all(loading).then(() => (ready = true));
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
    // 按钮改了数据（比如标为已取）：通知、磁贴、对外数据跟着改。App 没开着时没有组件会再
    // 触发一步。
    reconcile();
    reconcileTile();
    reconcileViews();
    scheduleClock();
  }
  for (const [key, data] of unsaved) store.set(key, data());
  unsaved.clear();
});
