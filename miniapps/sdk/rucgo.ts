// RUCGo 迷你应用 SDK。应用里 `import { … } from 'rucgo'`。
//
// 一个应用通常就是一个 App.tsx：
//   persisted('key', 初始值)        存在本机的数据，深层响应式：直接改，用到的地方自动刷新
//   普通函数                         改数据（页面、通知按钮、短信、以后的 Remi 都调它们）
//   on('card.trade', 筛选, 处理)      有新记录、状态变了时（流水、通知、成绩、预约、申请、报修、短信）
//   history('dorm.power', { days })   电量、余额这几天的读数
//   channels({ key: {name, kind} })  这个应用的通知渠道（系统通知设置里可以一条条关）
//   notifications(() => [...])       通知栏此刻该有的通知，数据变了自动重算
//   tile(({ w, h }) => <Tile>…)       「今天」页上的磁贴，每种尺寸算一份，数据变了自动重算
//   every(30, async () => …)         隔一阵跑一次（App 没开着也跑，最短 15 分钟，夜里不跑）
//   useNow(1)                         此刻的时间，每 1 秒刷新一次界面（倒计时、计时）
//   now('day')                        磁贴、通知里用的此刻：到了第二天自动重算（App 关着也会叫醒）
//   setTimeout / setInterval          应用开着时才走；应用关着时到点的事用带 at 的通知
//   export default function Home()   首页；其他页面也是组件，open(Settings) 打开
//   openPage('timetable')            打开 RUCGo 自己的页面（课表、成绩、要交的申请表……）
//   ai`从 ${text} 里找取件码`.as(s.string())   调用户配的模型；ai.generate / ai.chat 见下
//   media.pick()                      让用户选图，<Image src={'media:' + id} />、image(id) 交给模型
//
// 底下的能力（store、notify、sms、clipboard、places、spaces 和学校数据）也可以直接调，都返回 Promise。失败时
// 拒绝，错误带 code：not_signed_in、not_available、school_error、declined、denied、limited、
// retired、invalid、failed。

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
  open(page: Function, props?: object): void;
  back(): void;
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
  events: string[];
  tile: boolean;
  every?: number;
  wraps: string[];
  hooks: { kind: 'after' | 'before'; name: string }[];
} = (g.__rucgoDeclarations = {
  sms: [],
  events: [],
  tile: false,
  wraps: [],
  hooks: [],
});

/** 这一份只负责画 wrap（App 界面线程里那份，见 wrap()）：不办能力、不写数据。 */
const surface = g.__surface === true;

// ---------------------------------------------------------------- 组件与 hooks

export type Component<P = {}> = (props: P) => JSX.Element | null;
type SetState<T> = (next: T | ((prev: T) => T)) => void;

export const useState: <T>(initial: T | (() => T)) => [T, SetState<T>] = g.useState;
export const useMemo: <T>(fn: () => T, deps: unknown[]) => T = g.useMemo;
export const useCallback: <F extends Function>(fn: F, deps: unknown[]) => F = g.useCallback;
export const useRef: <T>(initial: T) => { current: T } = g.useRef;
export const useEffect: (fn: () => void | (() => void), deps?: unknown[]) => void = g.useEffect;

/**
 * 此刻的时间，每 seconds 秒（默认 1）重画一次用到它的组件。倒计时、计时器显示用它：
 *
 *   const now = useNow();
 *   const left = Math.max(0, +timer.endsAt - +now);
 *
 * 只在应用开着时走。应用关着时也要到点提醒，另用 notifications 返回带 at 的通知。
 */
export function useNow(seconds = 1): Date {
  const [now, setNow] = useState(() => new Date());
  useEffect(() => {
    const t = setInterval(() => setNow(new Date()), Math.max(0.05, seconds) * 1000);
    return () => clearInterval(t);
  }, [seconds]);
  return now;
}

/** now() 跟到哪一级：到了下一分钟、下一小时、第二天，用到它的地方重算。 */
export type ClockUnit = 'minute' | 'hour' | 'day';

/**
 * 此刻的时间，给磁贴、通知、对外数据这类「从数据算出来」的地方用：到了下一 unit（默认 day），
 * 用到它的地方自动重算。考试倒计时、逾期标红这种随日子变的，写 now('day')：
 *
 *   tile(() => { const days = daysBetween(now('day'), exam.date); … })
 *
 * App 没开着时，到了第二天、下一小时 App 会叫醒应用重算（系统可能推迟几分钟）；minute 只在
 * 应用开着时走。只是显示「还有 2 天」「3 分钟前」的，用 Text 的 time 交给界面自己走，不用它。
 */
export function now(unit: ClockUnit = 'day'): Date {
  void clock[unit];
  clockUsed.add(unit);
  return new Date();
}

const clock = rt.reactive({ minute: 0, hour: 0, day: 0 }).proxy;
const clockKeys: Record<ClockUnit, number> = { minute: -1, hour: -1, day: -1 };
const clockUsed = new Set<ClockUnit>();
const CLOCK_UNITS: ClockUnit[] = ['minute', 'hour', 'day'];

const clockKey = (d: Date, u: ClockUnit) =>
  u === 'day' ? new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime() : Math.floor(+d / (u === 'hour' ? 3600e3 : 60e3));
const clockNext = (d: Date, u: ClockUnit) =>
  u === 'day'
    ? new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1).getTime()
    : (clockKey(d, u) + 1) * (u === 'hour' ? 3600e3 : 60e3);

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
    }, at - Date.now() + 200) as unknown as number;
  }
  const slow = [...clockUsed].filter((u) => u !== 'minute');
  if (!slow.length) return;
  const wake = Math.min(...slow.map((u) => clockNext(d, u)));
  if (wake === wakeAskedAt) return;
  wakeAskedAt = wake;
  call('clock.wake@1', { at: new Date(wake).toISOString() }).catch((e) => {
    wakeAskedAt = 0;
    console.warn(`没排上到点叫醒：${e?.message ?? e}`);
  });
}

/** 异步取来的数据：useLoad 的返回值。 */
export interface Loaded<T> {
  /** 取到的数据；没取到过是 null。重取时保留上一次的，界面不闪空。 */
  data: T | null;
  /** 出错时给人看的一句话（学校系统的原话照带）。 */
  error: string | null;
  loading: boolean;
  /** 再取一次（「重试」、下拉刷新）。 */
  reload: () => void;
}

/** 能力失败时给人看的那句话。 */
export function errorMessage(e: unknown): string {
  const code = (e as CapabilityError)?.code;
  if (code === 'not_signed_in') return '登录已过期，请重新登录';
  if (code === 'denied') return '没有使用这项功能的权限';
  if (code === 'not_available') return (e as Error)?.message || '此设备不支持这项功能';
  return (e as Error)?.message || '无法连接，请稍后重试';
}

/**
 * 页面里取异步数据：const rooms = useLoad(() => spaces.rooms())。deps 变了重取。
 * 配合 <Loaded value={rooms}>{(list) => …}</Loaded> 用：加载中、出错重试都不用自己写。
 */
export function useLoad<T>(load: () => Promise<T>, deps: unknown[] = []): Loaded<T> {
  const [state, set] = useState<{ data: T | null; error: string | null; loading: boolean }>({
    data: null,
    error: null,
    loading: true,
  });
  const [tick, setTick] = useState(0);
  useEffect(() => {
    let alive = true;
    set((s) => ({ ...s, loading: true, error: null }));
    load().then(
      (data) => alive && set({ data, error: null, loading: false }),
      (e) => alive && set((s) => ({ ...s, error: errorMessage(e), loading: false })),
    );
    return () => {
      alive = false;
    };
  }, [...deps, tick]);
  return { ...state, reload: () => setTick((t) => t + 1) };
}

/** 压一页上去：open(Settings)、open(Detail, { id })。返回由 App 处理。 */
export function open<P extends object>(page: Component<P>, ...props: {} extends P ? [P?] : [P]): void {
  rt.open(page, props[0]);
}

/** 退回上一页。 */
export const back = () => rt.back();

// ---------------------------------------------------------------- 能力

export type ErrorCode =
  | 'not_signed_in' | 'not_available' | 'school_error' | 'declined' | 'denied' | 'limited' | 'retired' | 'invalid' | 'failed';
export interface CapabilityError extends Error {
  code: ErrorCode;
}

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

/** 发通知时带上的渠道：{ key, name, kind }，不给就走应用的默认渠道。 */
export interface ChannelRef {
  key: string;
  name: string;
  kind: ChannelKind;
}

export const notify = {
  send: (title: string, body?: string, key?: string, actions?: NotifyButton[], channel?: ChannelRef): Promise<void> =>
    call('notify.send@1', { title, body, key, actions, channel }),
  pin: (key: string, title: string, body?: string, actions?: NotifyButton[], channel?: ChannelRef): Promise<void> =>
    call('notify.pin@1', { key, title, body, actions, channel }),
  schedule: (key: string, at: Date, title: string, body?: string, actions?: NotifyButton[], channel?: ChannelRef): Promise<void> =>
    call('notify.schedule@1', { key, at: iso(at), title, body, actions, channel }),
  cancel: (key: string): Promise<void> => call('notify.cancel@1', { key }),
};

export const clipboard = {
  write: (text: string): Promise<void> => call('device.clipboard.write@1', { text }),
};

/** RUCGo 自己的页面（page.open 能开的）。 */
export type AppPage =
  | 'timetable' | 'grades' | 'exams' | 'evaluation' | 'courseSearch' | 'freeRooms' | 'creditProgress'
  | 'card' | 'power' | 'netFee' | 'waterCode' | 'repair' | 'canteen'
  | 'booking' | 'communitySpace' | 'sports' | 'reservations'
  | 'notices' | 'news' | 'activities' | 'hall' | 'applications' | 'visitor' | 'fees' | 'income' | 'paycode'
  | 'spaces.room' | 'spaces.application';

/**
 * 打开 RUCGo 的一个页面（要声明 pages）。只能在用户正看着这个应用时调，比如按钮的 onPress 里；
 * 页面里的事由用户自己操作，应用替不了用户提交。
 *   openPage('timetable', { week: 5 })                   课表第 5 周
 *   openPage('spaces.room', { room })                    成长空间某间房的预约页
 *   openPage('spaces.application', { room, id })         约好后要交的申请表（id 是 spaces.book 返回的）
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
 * 调用户在 Remi 设置里配的模型（要在 app.json 的 scopes 写 ai）。每个应用每天最多 50 次。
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

/** 成长空间（学生社区宿舍楼里的研讨室、活动室）。要声明 spaces:read，约要 spaces:book。 */
export const spaces = {
  rooms: (): Promise<Room[]> => call('spaces.rooms@1'),
  /** 从 from（YYYY-MM-DD，默认今天）起 days 天（默认 7，最多 14）。 */
  slots: (room: number, { from, days }: { from?: string; days?: number } = {}): Promise<Slot[]> =>
    call('spaces.slots@1', { room, from, days }),
  /** 约之前 App 会问用户；用户不同意时拒绝，code 是 declined。 */
  book: (room: number, date: string, times: number[]): Promise<BookResult> =>
    call('spaces.book@1', { room, date, times }),
  mine: (): Promise<MyBooking[]> => call('spaces.mine@1'),
};

// ---------------------------------------------------------------- 学校数据（只读）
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

/** 当前身份。要声明 me:read。 */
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

/** 门户日程（课、考试、会议、个人日程）。要声明 calendar:read。 */
export const calendar = {
  /** 从 from（默认今天）起 days 天（默认 7，最多 31）。 */
  events: ({ from, days }: { from?: string; days?: number } = {}): Promise<CalendarEvent[]> =>
    call('calendar.events.list@1', { from, days }),
};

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

/** 考试、成绩、培养方案、全校开课。要声明 academic:read。身份没有的一项报 not_available。 */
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

/** 校园卡与宿舍电费。要声明 card:read。month 写 YYYY-MM，默认本月。 */
export const card = {
  account: (): Promise<CardAccount> => call('card.account.get@1'),
  trades: (month?: string): Promise<Trade[]> => call('card.trades.list@1', { month }),
  bills: (month?: string): Promise<{ total: number; items: { category: string; amount: number }[] }> =>
    call('card.bills.monthly@1', { month }),
  dorm: (): Promise<Dorm> => call('card.dorm.get@1'),
};

/** 缴费与发放。要声明 finance:read。 */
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

/** 图书馆、教室等预约平台上我的预约（成长空间见 spaces.mine）。要声明 spaces:read。 */
export const bookings = {
  mine: (): Promise<Reservation[]> => call('space.bookings.list@1'),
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

/** 校园活动。要声明 activities:read。 */
export const activities = {
  upcoming: (): Promise<Activity[]> => call('activities.list@1'),
  /** 参加过的，从晚到早，limit 默认 20、最多 50。 */
  joined: (limit?: number): Promise<{ id: number; name: string; begin: string; end: string; location: string }[]> =>
    call('activities.joined@1', { limit }),
};

/** 办事大厅。要声明 hall:read。 */
export const hall = {
  /** online 为 false 的只能线下或扫码办理。 */
  search: (keyword: string, limit?: number): Promise<{ id: number; name: string; departments: string[]; online: boolean }[]> =>
    call('hall.matters.search@1', { keyword, limit }),
  applications: (): Promise<{
    id: number; name: string; ongoing: boolean; status: string; node: string | null; created: string; finished: string | null;
  }[]> => call('hall.applications.list@1'),
};

/** 我提交过的报修。要声明 repair:read。 */
export const repair = {
  tickets: (): Promise<{
    id: string;
    kind: 'network' | 'card' | 'billing';
    formNo: string;
    state: 'processing' | 'done' | 'returned' | 'canceled';
    created: string;
  }[]> => call('repair.tickets.list@1'),
};

/** 我替访客登记的入校预约（不含访客电话）。要声明 visitor:read。 */
export const visitors = {
  bookings: (): Promise<{
    id: string; name: string; purpose: string; start: string; end: string; status: string; campus: string; gates: string;
  }[]> => call('visitor.bookings.list@1'),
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
  /** 截止时间写给人看：今天 18:00前、明天前、12月13日前、已过期。没有截止是 null。 */
  due(d: DateLike | null | undefined, now = new Date()): string | null {
    if (d == null) return null;
    const at = asDate(d);
    const n = days.from(at, now);
    const time = at.getHours() === 23 && at.getMinutes() === 59 ? '' : ` ${pad(at.getHours())}:${pad(at.getMinutes())}`;
    if (at < now) return '已过期';
    if (n === 0) return `今天${time}前`;
    if (n === 1) return `明天${time}前`;
    return `${at.getMonth() + 1}月${at.getDate()}日前`;
  },
  /** d 那天的某个钟点：days.at(deadline, '18:00')。 */
  at(d: DateLike, hhmm: string): Date {
    const day = asDate(d);
    const [h, m] = hhmm.split(':').map(Number);
    return new Date(day.getFullYear(), day.getMonth(), day.getDate(), h, m);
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
const persistedCells = new Map<string, (saved: unknown) => void>();

// 只画 wrap 的那份：后台那份存了新数据，App 推过来（值与 store 里的一样）。
g.__surfaceSet = (key: string, json: string) => persistedCells.get(key)?.(JSON.parse(json));
const unsaved = new Map<string, () => unknown>();

export interface PersistOptions<T> {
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
export function persisted<T extends object>(key: string, initial: T, options: PersistOptions<T> = {}): T {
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
  persistedCells.set(key, apply);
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

/** 不存的共享数据（同样深层响应式），比如几个页面都要看的筛选条件。 */
export function shared<T extends object>(initial: T): T {
  return rt.reactive<T>(initial).proxy;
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
const smsState = shared<{ error: ErrorCode | null }>({ error: null });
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
  /** 读短信的情况：没权限是 'declined'，设备读不了是 'not_available'。 */
  get error(): ErrorCode | null {
    return smsState.error;
  },
  list: ({ since, contains, limit }: { since?: Date; contains?: string[]; limit?: number } = {}): Promise<Sms[]> =>
    call('device.sms.list@1', { since: iso(since), contains, limit }).then((list: any[]) =>
      list.map((m) => ({ ...m, at: new Date(m.at) })),
    ),
};

const seenSms = persisted<Record<string, number>>('$sms', {});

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

export interface Events {
  /** 要声明 card:read。 */
  'card.trade': CardTradeEvent;
  /** 要声明 notices:read。 */
  notice: NoticeEvent;
  /** 要声明 academic:read。 */
  grade: GradeEvent;
  /** 要声明 spaces:read。 */
  booking: BookingEvent;
  /** 要声明 hall:read。 */
  application: ApplicationEvent;
  /** 要声明 repair:read。 */
  repair: RepairEvent;
  /** 要声明 sms:read。 */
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
};

const eventListeners: { kind: string; filter: object | null; key: string; handle: (e: any) => unknown }[] = [];
const eventCursors = persisted<Record<string, number>>('$events', {});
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
 *   on('sms', { contains: ['取件码'] }, (m) => …)   // 同 sms.on
 *
 * handle 可以是 async 的：等它做完才算交过；出错只记日志，不再重交。
 */
export function on<K extends keyof Events>(
  kind: K,
  filter: K extends 'sms' ? SmsFilter : EventFilter<Events[K]> | null,
  handle: (event: Events[K]) => unknown,
): void {
  if (kind === 'sms') return sms.on(filter as SmsFilter, handle as (m: Sms) => void);
  if (!(kind in eventCapability)) throw new Error(`没有 ${String(kind)} 这类事件`);
  eventListeners.push({ kind, filter: filter ?? null, key: `${kind}${JSON.stringify(filter ?? {})}`, handle });
  declarations.events.push(kind);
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
    eventCursors[l.key] = (await call(name, {})).latest;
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

/** 读数的名字：dorm.power 宿舍剩余电量（度），card.balance 校园卡余额（分）。都要声明 card:read。 */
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
const sentNotifications = persisted<Record<string, string>>('$notify', {});

/**
 * 通知栏此刻该有的通知。fn 用到的数据一变就重算：新的发出去，变了的更新，没了的撤掉。
 * 到期提醒也写在这里（给 at），件处理掉了、提醒时间改了，都会跟着撤或改期。
 */
export function notifications(fn: () => Maybe<NotificationSpec>[]): void {
  notificationsFn = fn;
  notificationsDirty = true;
}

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
const lastRun = persisted<Record<string, number>>('$every', {});
const runningJobs = new Set<number>();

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
const publishedTile = persisted<{ sig: string }>('$tile', { sig: '' });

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
    const props = el.children.length ? { ...el.props, children: el.children } : el.props;
    return expand(el.type(props), buttons);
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
export function view<T>(get: () => T, options: { describe: string; type: Schema<T> }): View<T> {
  return { kind: 'view', get, ...options };
}

/**
 * 对外公开的动作。别的应用、Remi 调它时，App 把这个应用叫起来（不出界面）跑 run。
 * consequence：local 只改本机（默认），write 改了别处的东西（调之前要用户确认）。
 */
export interface Action<I> {
  readonly kind: 'action';
  readonly describe: string;
  readonly input: Schema<I>;
  readonly consequence: 'local' | 'write';
  readonly run: (input: I) => void | Promise<void>;
  (input: I): Promise<void>;
}
export function action<I>(
  options: { describe: string; input: Schema<I>; consequence?: 'local' | 'write' },
  run: (input: I) => void | Promise<void>,
): Action<I> {
  // 在自己应用里直接调就是调函数本身。
  const fn = (async (input: I) => run(options.input.parse(input, '参数'))) as Action<I>;
  return Object.assign(fn, { kind: 'action' as const, consequence: options.consequence ?? 'local', run, ...options });
}

/** 应用导出的 view / action（打包时挂在 globalThis.__app 上）。 */
function exported(): Record<string, View<unknown> | Action<unknown>> {
  const out: Record<string, any> = {};
  for (const [k, v] of Object.entries(g.__app ?? {})) {
    if (v && ((v as any).kind === 'view' || (v as any).kind === 'action')) out[k] = v;
  }
  return out;
}

const toJson = (v: unknown): unknown => JSON.parse(JSON.stringify(v ?? null));

let viewsDirty = true;
const publishedViews = persisted<{ sig: string }>('$views', { sig: '' });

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

/** 别人调了这个应用的动作：编号是 `export:名字`，参数跟在第一个换行后面。 */
function runExport(id: string): boolean {
  const nl = id.indexOf('\n');
  const name = id.slice('export:'.length, nl < 0 ? undefined : nl);
  const a = exported()[name];
  if (!a || a.kind !== 'action') return false;
  const input = nl < 0 ? undefined : JSON.parse(id.slice(nl + 1));
  Promise.resolve(a(input)).catch((e) => console.error(`动作 ${name} 出错：${e?.message ?? e}`));
  return true;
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
    action<I>(name: string): (input: I) => Promise<void> {
      return (input: I) => call('app.action@1', { app: id, name, input });
    },
  };
}

// ---------------------------------------------------------------- 改 App

/** 课表上的一节课（课表周网格上的一块、按天看的一行）。 */
export interface Lesson {
  name: string;
  room: string;
  /** 老师，几位之间用顿号隔开。 */
  teachers: string;
  /** 1 是星期一。 */
  weekday: number;
  fromPeriod: number;
  toPeriod: number;
}

/** App 里能包住的组件：名字对交给你的数据。名字带版本，数据改了会升版本。 */
export interface WrapPoints {
  /** 课表周网格上的一块课。地方小，加的东西要放得下。 */
  'timetable.block@1': Lesson;
  /** 按天看课表时的一节课。 */
  'timetable.lesson@1': Lesson;
  /** Remi 设置里的一个空位：放这个应用自己的一组设置。 */
  'remi.settings@1': null;
}

export interface PromptSection {
  id: string;
  text: string;
}

/** 能在前后插一手的 App 服务：名字对 [参数, 结果]。 */
export interface Services {
  /** Remi 每个会话的系统提示与工具（工具只给名字，可以删、排序，不能加）。 */
  'agent.prompt.session@1': [
    { now: string; features: Record<string, string> },
    { system: PromptSection[]; tools: string[]; turn: PromptSection[] },
  ];
  /** Remi 每一问附在用户话后面的几段（时间、刚到的消息之类）。 */
  'agent.prompt.turn@1': [{ now: string; features: Record<string, string> }, PromptSection[]];
}

/** wrap 里的原组件：放在哪里，App 原来的样子就画在哪里。 */
export function Original(props: { flex?: number } = {}): JSX.Element {
  return g.__h('Original', props);
}

const wraps = new Map<string, (props: any, original: typeof Original) => JSX.Element | null>();

/**
 * 包住 App 里的一个组件（point），交回新的样子；<Original /> 是原来的样子。用到的数据（参数和
 * persisted）一变就重画。
 *
 * 画是在 App 的界面线程里算的，每次滚动、重建都可能再算：只读数据、算界面，不要在里面改数据、
 * 调能力、取「此刻」。按钮（onPress 等）照常写，点了会交给应用在后台跑，那里改数据、调能力都行。
 *
 *   wrap('timetable.block@1', (lesson, Original) => <Stack><Original />{early(lesson) && <Badge text="早八" />}</Stack>)
 */
export function wrap<K extends keyof WrapPoints>(
  point: K,
  fn: (props: WrapPoints[K], Original: (props: { flex?: number }) => JSX.Element) => JSX.Element | null,
): void {
  wraps.set(point, fn);
  declarations.wraps.push(point);
  if (surface) g.__reg('wrap', point, (props: unknown) => renderWrap(point, props, []) ?? null);
}

/** 画一次：交回 {t, p, c} 树，处理函数换成 {$h: 第几个}（点了按编号回放）。 */
function renderWrap(point: string, props: unknown, handlers: Function[]): unknown {
  const fn = wraps.get(point);
  if (!fn) return null;
  const [tree] = expandWrap(fn(props, Original), handlers);
  return tree;
}

function expandWrap(el: any, handlers: Function[]): any[] {
  if (el == null || el === false || el === true) return [];
  if (Array.isArray(el)) return el.flatMap((x) => expandWrap(x, handlers));
  if (typeof el === 'string' || typeof el === 'number') return [{ t: 'Text', p: { text: String(el) }, c: [] }];
  if (typeof el.type === 'function') {
    const props = el.children.length ? { ...el.props, children: el.children } : el.props;
    return expandWrap(el.type(props), handlers);
  }
  const p: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(el.props ?? {})) {
    if (k === 'children' || v === undefined) continue;
    p[k] = handlersIn(v, handlers);
  }
  return [{ t: el.type, p, c: expandWrap(el.children, handlers) }];
}

/** 参数里的函数（包括 swipe 这类数组里的 onPress）换成编号。 */
function handlersIn(v: unknown, handlers: Function[]): unknown {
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
  const handlers: Function[] = [];
  renderWrap(point, props, handlers);
  const fn = handlers[handler];
  if (!fn) return console.warn(`${point} 的第 ${handler} 个按钮不在了`);
  Promise.resolve(fn(value)).catch((e) => console.error(`${point} 的按钮出错：${e?.message ?? e}`));
}

const hooks: ((args: any, result: any) => unknown)[] = [];

/**
 * App 的服务给出结果之后，改它再交出去：fn(结果, 参数) 返回改过的结果。在后台那份应用里跑，
 * 可以读 persisted、调能力；要快（每次 Remi 提问都会过一遍），慢了这次当没装。
 *
 *   after('agent.prompt.turn@1', (sections) => [...sections, { id: 'diet', text: `今天吃了 ${log.length} 顿` }])
 */
export function after<K extends keyof Services>(
  name: K,
  fn: (result: Services[K][1], args: Services[K][0]) => Services[K][1] | Promise<Services[K][1]>,
): void {
  declarations.hooks.push({ kind: 'after', name });
  hooks.push((args, result) => fn(result, args));
}

/** App 的服务开始做之前，改它的参数：fn(参数) 返回改过的参数。 */
export function before<K extends keyof Services>(
  name: K,
  fn: (args: Services[K][0]) => Services[K][0] | Promise<Services[K][0]>,
): void {
  declarations.hooks.push({ kind: 'before', name });
  hooks.push((args) => fn(args));
}

/** App 调了这个应用的 after/before：编号是 `hook:第几个`，换行后是 {call, args, result}。 */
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
      (e) => done(false, String(e?.message ?? e)),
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

// 所有 persisted 都读好之后才对通知、扫短信（应用的数据在 App.tsx 顶层声明，比 SDK 晚）。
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
