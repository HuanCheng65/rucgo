// 组件目录 v1。应用里 `import { Page, Row, … } from 'rucgo/ui'`。
// 大多数组件直接交给 App 原生去画（值就是名字，类型给参数检查用）；少数在这里包一层，
// 让常见写法更短。颜色、间距、圆角、字号只能用下面这几个名字，样式由 App 统一。

/// <reference path="./jsx.d.ts" />
import { open, type Component } from './rucgo';

const { h } = globalThis as any;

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
}
/** 一页。应用的首页和 open() 打开的页面最外层都是它。 */
export function Page({ actions, children, ...props }: PageProps): JSX.Element {
  return h('Page', { ...props, actions: actions?.map(press) }, children);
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
  marked?: boolean;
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
export function Row({ meta, expanded, children, ...props }: RowProps): JSX.Element {
  const row = h('Row', { ...press(props), meta: Array.isArray(meta) ? meta.filter(Boolean).join('  ') || undefined : meta });
  const kids = ([] as Child[]).concat(children ?? []).flat(Infinity as 1) as RucElement[];
  if (!expanded || kids.length === 0) return row;
  const actions = kids.map((c) =>
    c && c.type === Button && c.props.flex === undefined ? { ...c, props: { ...c.props, flex: 1 } } : c);
  return h('Stack', { gap: 's' }, row, h('Stack', { dir: 'row', gap: 's', pad: 'm' }, actions));
}

export type FieldProps =
  | { label: string; type: 'text'; value?: string; placeholder?: string; onChange?: (v: string) => void; onSubmit?: (v: string) => void }
  | { label: string; type: 'number'; value?: number; placeholder?: string; onChange?: (v: number) => void }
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

export const Toggle = native<{ label: string; value: boolean; onChange: (v: boolean) => void }>('Toggle');
export const Slider = native<{
  label: string; value: number; min?: number; max?: number; step?: number; unit?: string; onChange: (v: number) => void;
}>('Slider');
export const Stat = native<{ value: string | number; label?: string; unit?: string; delta?: number; caption?: string }>('Stat');
export const Progress = native<{ label?: string; value: number; max?: number }>('Progress');
export const Checklist = native<{ items: (string | Option)[]; value: string[]; onChange: (v: string[]) => void }>('Checklist');
export const Chart = native<{ kind?: 'bar' | 'line'; data: { label: string; value: number }[]; height?: number }>('Chart');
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

/** 长列表：只画屏幕附近的行。 */
export const VirtualList: <T>(props: { items: T[]; renderItem: (item: T, i: number) => JSX.Element }) => JSX.Element =
  (globalThis as any).VirtualList;
