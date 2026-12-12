// 组件目录 v1。应用里 `import { Page, Row, … } from 'rucgo/ui'`。
// 大多数组件直接交给 App 原生去画（值就是名字，类型给参数检查用）；少数在这里包一层，
// 让常见写法更短。颜色、间距、圆角、字号只能用下面这几个名字，样式由 App 统一。

/// <reference path="./jsx.d.ts" />
import { open, state, type Component, type Resource } from './rucgo';

const { h, Fragment } = globalThis as any;

export type Gap = 'xs' | 's' | 'm' | 'l' | 'xl' | 'xxl';
export type Radius = 'card' | 'control' | 'inner' | 'mark' | 'pill';
export type Tone =
  | 'primary' | 'secondary' | 'tertiary' | 'surface' | 'surfaceMuted' | 'background'
  | 'positive' | 'warning' | 'accent' | 'onAccent';
export type TextRole =
  | 'displayLarge' | 'displayMedium' | 'displaySmall'
  | 'headlineLarge' | 'headlineMedium' | 'headlineSmall'
  | 'titleLarge' | 'titleMedium' | 'titleSmall'
  | 'bodyLarge' | 'bodyMedium' | 'bodySmall'
  | 'labelLarge' | 'labelMedium' | 'labelSmall';
export type IconName =
  | 'add' | 'remove' | 'check' | 'close' | 'edit' | 'delete' | 'copy' | 'share' | 'more' | 'search' | 'filter'
  | 'settings' | 'refresh' | 'paste' | 'chevronRight' | 'calendar' | 'clock' | 'alarm' | 'notifications' | 'place'
  | 'directions' | 'package' | 'locker' | 'sms' | 'book' | 'school' | 'grade' | 'card' | 'bolt' | 'water'
  | 'restaurant' | 'room' | 'sports' | 'person' | 'group' | 'link' | 'info' | 'warning' | 'done' | 'star' | 'sparkle';

type Press = () => void;
/** 点了做什么：onPress 给函数，或者 to 给一个页面组件（点了就打开它）。 */
interface Pressable {
  onPress?: Press;
  to?: Component<any>;
}
interface WithChildren {
  children?: Child;
}
export interface Option<V = string> {
  value: V;
  label: string;
}

/** 名字交给 App 原生画；类型只用来检查参数。 */
const native = <P>(name: string) => name as unknown as Component<P>;

const press = <P extends Pressable>({ to, ...p }: P) => (to ? { ...p, onPress: () => open(to) } : p);

// ---------------------------------------------------------------- 语义组件

export interface PageProps extends WithChildren {
  title: string;
  /** 右上角的按钮。 */
  actions?: ({ icon: IconName; label: string } & Pressable)[];
  /** 下拉刷新。返回 Promise 时转圈转到它完成；给 resource 的 reload 也行。 */
  onRefresh?: () => unknown;
}

// 下拉刷新还没做完的件数。转圈由 App 画，这里告诉它什么时候收。
const refresh = state({ pending: 0 });

/** 一页。应用的首页和 open() 打开的页面最外层都是它。 */
export function Page({ actions, children, onRefresh, ...props }: PageProps): JSX.Element {
  const pull = onRefresh && (() => {
    refresh.pending++;
    Promise.resolve(onRefresh()).finally(() => refresh.pending--);
  });
  return h('Page', { ...props, actions: actions?.map(press), onRefresh: pull, refreshing: refresh.pending > 0 }, children);
}

export interface SectionProps extends WithChildren {
  title?: string;
  /** 标题右边「全部」之类的入口。 */
  more?: Press;
  moreLabel?: string;
  /** 没有行时显示的话（这时不画空卡片）。 */
  empty?: string;
  /** 给了就能长按一行拖动排序。松手时收到原来的位置和新位置。 */
  onMove?: (from: number, to: number) => void;
}
/** 分组卡片，里面放 Row、Field、Toggle 等。 */
export function Section({ empty, onMove, children, ...props }: SectionProps): JSX.Element | null {
  const kids = ([] as Child[]).concat(children ?? []).flat(Infinity as 1).filter((c) => c != null && c !== false && c !== true);
  if (kids.length === 0) return empty ? h('Message', { kind: 'empty', text: empty }) : null;
  return h('Section', { ...props, onMove: onMove && (([from, to]: [number, number]) => onMove(from, to)) }, kids);
}

export interface RowProps extends Pressable, WithChildren {
  title: string;
  /** 第二行的小字。给数组时空的项自动去掉。 */
  meta?: string | null | Maybe<string>[];
  /** 右边的值。 */
  value?: string;
  badge?: string | null;
  /** 未读一类的圆点。 */
  marked?: boolean;
  /** 给了（真或假）就是可选的一行，行尾一个勾选圈。 */
  selected?: boolean;
  /** 右边的值用什么颜色（比如今天截止用 warning）。 */
  valueTone?: Tone;
  /** 左滑露出的按钮，从左到右。划过一大半松手直接做第一个。 */
  swipe?: SwipeAction[];
  onLongPress?: Press;
  /** 展开时在这一行下面显示孩子（通常是几个按钮，默认平分宽度）。 */
  expanded?: boolean;
}
export interface SwipeAction {
  label: string;
  icon?: IconName;
  /** 底色，默认 secondary。 */
  tone?: 'positive' | 'warning' | 'accent' | 'secondary';
  onPress: Press;
}
type Maybe<T> = T | null | undefined | false;
/** 列表里的一行。 */
export function Row(props: RowProps): JSX.Element {
  // 列表里成百上千行都走这里：只拷一次参数，没展开时不碰孩子。
  const p: Record<string, unknown> = {};
  for (const k in props) if (k !== 'meta' && k !== 'expanded' && k !== 'children' && k !== 'to') p[k] = (props as any)[k];
  const { meta, to } = props;
  if (to) p.onPress = () => open(to);
  if (meta !== undefined) p.meta = Array.isArray(meta) ? meta.filter(Boolean).join('  ') || undefined : meta;
  const row = h('Row', p);
  if (!props.expanded) return row;
  const kids = ([] as Child[]).concat(props.children ?? []).flat(Infinity as 1) as RucElement[];
  if (kids.length === 0) return row;
  const actions = kids.map((c) =>
    c && c.type === Button && c.props.flex === undefined ? { ...c, props: { ...c.props, flex: 1 } } : c);
  return h('Stack', { gap: 's' }, row, h('Stack', { dir: 'row', gap: 's', pad: 'm' }, actions));
}

export type FieldProps =
  | { label: string; type: 'text'; value?: string; placeholder?: string; onChange?: (v: string) => void; onSubmit?: (v: string) => void }
  | { label: string; type: 'number'; value?: number; /** 单位，写在数后面（「元」「人」），不写进 label。 */ unit?: string; placeholder?: string; onChange?: (v: number) => void }
  | { label: string; type: 'time'; value?: string; onChange?: (hhmm: string) => void }
  | { label: string; type: 'date'; value?: string; onChange?: (isoDate: string) => void }
  | { label: string; type: 'select'; value?: string; options: (string | Option)[]; onChange?: (v: string) => void };
/**
 * 一项输入，点开编辑。text 类型给 onSubmit 时不显示已填的内容，只把用户填的交回来
 * （比如「粘贴一段短信」）。
 */
export function Field(props: FieldProps): JSX.Element {
  if ('onSubmit' in props && props.onSubmit) {
    const { onSubmit, ...rest } = props;
    return h('Field', { value: '', ...rest, onChange: onSubmit });
  }
  return h('Field', props);
}

export interface ChipsProps {
  value: string;
  onChange: (v: string) => void;
  /** [{ value, label }]，或者 { value: label }。 */
  options: Option[] | Record<string, string>;
}
/** 一排单选的小标签，常用来切换列表。 */
export function Chips({ options, ...props }: ChipsProps): JSX.Element {
  const list = Array.isArray(options) ? options : Object.entries(options).map(([value, label]) => ({ value, label }));
  return h('Chips', { ...props, options: list });
}

export interface ButtonProps extends Pressable {
  children: string;
  primary?: boolean;
  muted?: boolean;
  busy?: boolean;
  disabled?: boolean;
  icon?: IconName;
  flex?: number;
}
export function Button({ children, ...props }: ButtonProps): JSX.Element {
  return h('Button', press(props), children);
}

/** 进度未知的等待：一个转圈，等得久（300 毫秒以上）才出来。 */
export const Loading = native<{}>('Loading');

/**
 * resource 取来的数据：加载中显示转圈，出错显示原因和「重试」，有数据就交给 children。
 * 重取时保留旧数据；重取出错时在旧数据上面提示。
 *
 *   <Loaded value={rooms}>{(list) => list.map((r) => <Row key={r.id} title={r.name} />)}</Loaded>
 */
export function Loaded<T>({ value, children }: { value: Resource<T>; children: (data: T) => Child }): JSX.Element {
  const render = Array.isArray(children) ? (children as any)[0] : children;
  const error = value.error && h('Message', { kind: 'error', text: value.error, actionLabel: '重试', onAction: value.reload });
  if (value.data == null) return value.error ? error : h('Loading', {});
  return h(Fragment, {}, error || null, render(value.data));
}

export const Toggle = native<{ label: string; value: boolean; onChange: (v: boolean) => void }>('Toggle');
export const Slider = native<{
  label: string; value: number; min?: number; max?: number; step?: number; unit?: string; onChange: (v: number) => void;
}>('Slider');
export const Stat = native<{ value: string | number; label?: string; unit?: string; delta?: number; caption?: string }>('Stat');
export const Progress = native<{ label?: string; value: number; max?: number }>('Progress');
export const Checklist = native<{ items: (string | Option)[]; value: string[]; onChange: (v: string[]) => void }>('Checklist');
export interface ChartPoint {
  label: string;
  value: number;
}
/**
 * 柱状图或折线图。一组数据给 data；几组对比给 series（各组按 label 对齐，缺的点断开），
 * 有名字时图下列出图例。marks 是横向参考线，如预算、及格线。
 */
export const Chart = native<{
  kind?: 'bar' | 'line';
  data?: ChartPoint[];
  series?: { name: string; tone?: Tone; data: ChartPoint[] }[];
  marks?: { y: number; label?: string; tone?: Tone }[];
  height?: number;
}>('Chart');
/**
 * 环：从正上方顺时针。一段给 value（max 默认 100）；几段给 segments，不给 max 时几段合起来是一整圈。
 * 写在中间的内容放 children，如 <Ring value={72}><Text text="72%" role="titleMedium" /></Ring>。
 */
export const Ring = native<{
  value?: number;
  max?: number;
  tone?: Tone;
  segments?: { value: number; tone?: Tone }[];
  /** 直径，默认 72（磁贴里 56）。 */
  size?: number;
  thickness?: number;
  children?: Child;
}>('Ring');
export const Badge = native<{ text: string; tone?: 'accent' | 'positive' | 'warning' | 'secondary' }>('Badge');
export const Message = native<{
  kind?: 'empty' | 'error' | 'info'; text: string; detail?: string; icon?: IconName; actionLabel?: string; onAction?: Press;
}>('Message');
export const Menu = native<{ items: { label: string; icon?: IconName; destructive?: boolean; onPress: Press }[] }>('Menu');
export const AskRemi = native<{ prompt: string; label?: string; context?: unknown }>('AskRemi');

// ---------------------------------------------------------------- 布局积木

export const Stack = native<{
  dir?: 'row' | 'column'; gap?: Gap; pad?: Gap; align?: 'start' | 'center' | 'end' | 'stretch' | 'baseline';
  justify?: 'start' | 'center' | 'end' | 'between'; flex?: number; children?: Child;
}>('Stack');
export const Grid = native<{ columns: number; gap?: Gap; children?: Child }>('Grid');
export const Box = native<{ bg?: Tone; radius?: Radius; pad?: Gap; gap?: Gap; onPress?: Press; children?: Child }>('Box');
export const Text = native<{
  text?: string | number | null; role?: TextRole; tone?: Tone; numeric?: boolean; strike?: boolean; maxLines?: number;
  /** 一行放不下时缩小字号（磁贴里常用），不折行也不截断。 */
  fit?: boolean;
  /**
   * 显示一个时刻，由界面自己按分钟走（磁贴里也走，不用应用重算）。给了 time 就不用 text。
   * format：countdown「还有 2 天」「还有 3 小时」，过了显示 past（默认「已过」）；relative「3 分钟前」
   * 「明天 08:00」；time「08:00」；date「12月13日」。
   */
  time?: Date | string | number | null;
  format?: 'countdown' | 'relative' | 'time' | 'date';
  past?: string;
  align?: 'start' | 'center' | 'end'; children?: Child;
}>('Text');
export const Icon = native<{ name: IconName; size?: number; tone?: Tone }>('Icon');
export const Image = native<{ src: string; height?: number; radius?: Radius }>('Image');
export const Spacer = native<{ size?: Gap }>('Spacer');
export const Scroll = native<{ dir?: 'row' | 'column'; gap?: Gap; children?: Child }>('Scroll');

/**
 * 底层手势：只报离散事件，不报逐帧的位置（跟手的部分用 Row 的 swipe、Section 的 onMove）。
 * onSwipe 收到划的方向。
 */
export const Gesture = native<{
  onTap?: Press; onDoubleTap?: Press; onLongPress?: Press;
  onSwipe?: (dir: 'left' | 'right' | 'up' | 'down') => void; children?: Child;
}>('Gesture');

// ---------------------------------------------------------------- 画布
//
// 组件表达不了的图（周课表、座位图、平面图）用 Canvas 自己画：交一组图形，后写的盖在前面的上面。
// 坐标是逻辑像素，左上角是 0,0；颜色只能用 Tone。每个图形都可以有自己的 onPress。

interface Shape {
  tone?: Tone;
  /** 0 到 1，默认 1。用来调出浅底色，如 tone="accent" opacity={0.12}。 */
  opacity?: number;
  onPress?: Press;
}
interface Outlined extends Shape {
  /** 描边颜色。只给 stroke 不给 tone 时不填色。 */
  stroke?: Tone;
  strokeWidth?: number;
}
export interface CanvasSize {
  w: number;
  h: number;
}

/**
 * 画布。宽度跟着页面；height 必填。要按宽度排版就把 children 写成函数，拿到 { w, h } 再算坐标：
 *
 *   <Canvas height={400}>{({ w }) => days.map((d, i) => <Rect x={i * w / 7} … />)}</Canvas>
 */
export function Canvas({ height, label, children }: {
  height: number;
  /** 读屏时念的一句话。 */
  label?: string;
  children?: Child | ((size: CanvasSize) => Child);
}): JSX.Element {
  const render = Array.isArray(children) && children.length === 1 ? children[0] : children;
  const size = state({ w: 0 });
  if (typeof render !== 'function') return h('Canvas', { height, label }, children);
  return h('Canvas', { height, label, onLayout: (w: number) => (size.w = w) }, size.w ? render({ w: size.w, h: height }) : null);
}
/** 矩形。radius 给数字或圆角名字。 */
export const Rect = native<Outlined & { x: number; y: number; w: number; h: number; radius?: number | Radius }>('Rect');
/** 圆，cx/cy 是圆心。 */
export const Circle = native<Outlined & { cx: number; cy: number; r: number }>('Circle');
/** 线段。dash 给 true 或虚线每段的长度。 */
export const Segment = native<Shape & { x1: number; y1: number; x2: number; y2: number; width?: number; dash?: boolean | number }>('Segment');
/** SVG 路径，d 认 M L H V C S Q T A Z。 */
export const Path = native<Outlined & { d: string }>('Path');
/**
 * 一段字。x 按 align 定是左边（start）、中间（center）还是右边（end）；y 是上沿，valign="middle" 时是中线。
 * 给了 maxWidth 会折行，maxLines 限行数，超出写省略号。
 */
export const Label = native<Shape & {
  x: number; y: number; text: string | number; role?: TextRole; align?: 'start' | 'center' | 'end';
  valign?: 'top' | 'middle'; maxWidth?: number; maxLines?: number; numeric?: boolean; bold?: boolean;
}>('Label');
/** 图片，铺满给的框。src 是网址或 media.pick() 的句柄（media:<id>）。 */
export const Picture = native<Shape & { x: number; y: number; w: number; h: number; src: string; radius?: number | Radius }>('Picture');

/** 长列表：只画屏幕附近的行。 */
export const VirtualList: <T>(props: { items: T[]; renderItem: (item: T, i: number) => JSX.Element }) => JSX.Element =
  (globalThis as any).VirtualList;

// ---------------------------------------------------------------- 磁贴（只在 tile() 里用）
//
// 磁贴能用的：Tile 做根，里面 Stack、Text、Stat、List + Line、Chart、Ring，最多一个 Button。
// 结构按尺寸在 tile(({ w, h }) => …) 里写；组件自己按放得下的多少排。

export interface TileProps extends WithChildren {
  /** 此刻多要紧：calm 平常、attention 注意（标签变红）、urgent 紧急（整块反色）。 */
  level?: 'calm' | 'attention' | 'urgent';
  /** 左上角的标签，不给就用应用名。 */
  label?: string;
}
/** 磁贴的根。点它打开应用。 */
export const Tile = native<TileProps>('Tile');

/** 清单里的一行。 */
export const Line = native<{ title: string; meta?: string | null; value?: string | null }>('Line');

export interface ListProps<T> {
  items: T[];
  children: (item: T, i: number) => JSX.Element;
  /** 放不下时最后一行写什么，n 是没放下的件数。 */
  more?: (n: number) => string;
  flex?: number;
}
/** 清单：放得下几行列几行，放不下时最后一行换成 more(n)。 */
export function List<T>({ items, children, more, flex }: ListProps<T>): JSX.Element {
  const render = Array.isArray(children) ? (children as any)[0] : children;
  return h('List', {
    flex,
    // 不知道最后放得下几行：每种「没放下几件」的说法都先算好，由 App 挑。
    more: more ? items.map((_, i) => more(items.length - i)) : undefined,
  }, items.map((item, i) => render(item, i)));
}

// 包了一层的组件挂上名字：制作环境试画时按名字查参数（见 runtime.js 的 checkProps）。
for (const [name, fn] of Object.entries({ Page, Section, Row, Field, Chips, Button, Loaded, List })) (fn as any).$ui = name;
