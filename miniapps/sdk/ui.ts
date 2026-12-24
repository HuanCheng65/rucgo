// 组件目录 v1。应用里 `import { Page, Row, … } from 'rucgo/ui'`。
// 大多数组件直接交给 App 原生去画（值就是名字，类型给参数检查用）；少数在这里包一层，
// 让常见写法更短。颜色、间距、圆角、字号只能用下面这几个名字，样式由 App 统一。

/// <reference path="./jsx.d.ts" />
import { open, state, __refusal, type Component, type Resource } from './rucgo';
import type { Derived, MotionValue, Move, Num } from './motion.ts';
export { clock, Derived, follow, frame, loop, motion, MotionValue, type Move, type Num } from './motion.ts';

const { h, Fragment } = globalThis as any;

export type Gap = 'xs' | 's' | 'm' | 'l' | 'xl' | 'xxl';
export type Radius = 'card' | 'control' | 'inner' | 'mark' | 'pill';
export type Tone =
  | 'primary' | 'secondary' | 'tertiary' | 'surface' | 'surfaceMuted' | 'background'
  | 'positive' | 'warning' | 'accent' | 'onAccent'
  /** 课程的颜色，取自课表上那节课的 color；做底色时里面的字自动用配套的字色。 */
  | `course${number}`;
export type TextRole =
  | 'displayLarge' | 'displayMedium' | 'displaySmall'
  | 'headlineLarge' | 'headlineMedium' | 'headlineSmall'
  | 'titleLarge' | 'titleMedium' | 'titleSmall'
  | 'bodyLarge' | 'bodyMedium' | 'bodySmall'
  | 'labelLarge' | 'labelMedium' | 'labelSmall';
export type IconName =
  | 'add' | 'remove' | 'check' | 'close' | 'edit' | 'delete' | 'copy' | 'share' | 'more' | 'search' | 'filter'
  | 'sort' | 'settings' | 'refresh' | 'sync' | 'undo' | 'redo' | 'paste' | 'chevronRight' | 'chevronLeft'
  | 'chevronDown' | 'chevronUp' | 'arrowUp' | 'arrowDown' | 'arrowForward' | 'openInNew' | 'download' | 'upload'
  | 'send' | 'login' | 'logout' | 'home' | 'list' | 'grid' | 'dashboard' | 'inbox' | 'history' | 'bookmark'
  | 'favorite' | 'star' | 'flag' | 'tag' | 'pin' | 'lock' | 'unlock' | 'key' | 'visibility' | 'visibilityOff'
  | 'info' | 'help' | 'warning' | 'error' | 'block' | 'done' | 'task' | 'checklist' | 'pending' | 'calendar'
  | 'today' | 'event' | 'clock' | 'alarm' | 'timer' | 'hourglass' | 'repeat' | 'notifications' | 'notificationsOff'
  | 'campaign' | 'place' | 'map' | 'navigation' | 'directions' | 'run' | 'bike' | 'bus' | 'car' | 'train' | 'flight'
  | 'parking' | 'building' | 'room' | 'store' | 'restaurant' | 'coffee' | 'shopping' | 'cart' | 'laundry' | 'shower'
  | 'hospital' | 'medical' | 'health' | 'fitness' | 'sports' | 'sleep' | 'sun' | 'moon' | 'cloud' | 'umbrella'
  | 'thermometer' | 'bolt' | 'water' | 'eco' | 'pets' | 'package' | 'locker' | 'card' | 'wallet' | 'payments'
  | 'receipt' | 'gift' | 'trendingUp' | 'trendingDown' | 'chart' | 'pie' | 'timeline' | 'book' | 'library'
  | 'school' | 'grade' | 'assignment' | 'quiz' | 'science' | 'computer' | 'article' | 'newspaper' | 'description'
  | 'folder' | 'attach' | 'link' | 'print' | 'qrCode' | 'scan' | 'image' | 'camera' | 'video' | 'music' | 'mic'
  | 'volume' | 'play' | 'pause' | 'stop' | 'skipNext' | 'sms' | 'chat' | 'mail' | 'phone' | 'wifi' | 'person'
  | 'group' | 'id' | 'celebration' | 'trophy' | 'lightbulb' | 'palette' | 'translate' | 'language' | 'sparkle';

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
  /** 第二行的小字（Choice 里用）。 */
  detail?: string;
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
  /** 固定在页面底部、不跟着滚的主按钮（提交表单、「提交 3 门」）。 */
  footer?: { label: string; busy?: boolean; disabled?: boolean } & Pressable;
  /** 页面滚了多远（逻辑像素），写进这个 motion：头图跟着滚动缩小、标题渐隐。 */
  scroll?: MotionValue;
}

// 下拉刷新还没做完的件数。转圈由 App 画，这里告诉它什么时候收。
const refresh = state({ pending: 0 });

/** 一页。应用的首页和 open() 打开的页面最外层都是它。 */
export function Page({ actions, children, onRefresh, footer, ...props }: PageProps): JSX.Element {
  const pull = onRefresh && (() => {
    refresh.pending++;
    Promise.resolve(onRefresh()).finally(() => refresh.pending--);
  });
  return h('Page', {
    ...props,
    actions: actions?.map(press),
    footer: footer && press(footer),
    onRefresh: pull,
    refreshing: refresh.pending > 0,
  }, children);
}

export interface SectionProps extends WithChildren {
  title?: string;
  /** 标题右边「全部」之类的入口。 */
  more?: Press;
  moreLabel?: string;
  /** 没有行时显示的话（这时不画空卡片）。 */
  empty?: string;
  /** 卡片下面的一句话：里面几项合起来有什么后果、有什么限制。标题说清了就不写。 */
  note?: string;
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
  /** 行尾的状态标签（「处理中」「已逾期」），比 value 更醒目；颜色给 statusTone。 */
  status?: string | null;
  /** 状态的颜色：warning 要注意、positive 已完成、accent 强调；不给是中性灰。 */
  statusTone?: 'positive' | 'warning' | 'accent';
  /** 左滑露出的按钮，从左到右。划过一大半松手直接做第一个。 */
  swipe?: SwipeAction[];
  /** 长按弹出的菜单。 */
  menu?: MenuItem[];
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

interface FieldBase {
  label: string;
  /** 填得不对时那一项下面的一句话（怎么填），没问题时不给。 */
  error?: string | null;
}
export type FieldProps = FieldBase & (
  | {
      type: 'text';
      value?: string;
      placeholder?: string;
      /** 多行输入（备注、粘贴一段短信）：至少显示几行，名字放在输入框上面。 */
      lines?: number;
      onChange?: (v: string) => void;
      /** 用户按了键盘上的回车（完成）。不给 value 时，交出去以后输入框清空，好接着填下一条。 */
      onSubmit?: (v: string) => void;
    }
  /** 密钥、口令：输入的字不显示，右边有按钮可以看。 */
  | { type: 'password'; value?: string; placeholder?: string; onChange?: (v: string) => void }
  | {
      type: 'number';
      /** 空着是 null。 */
      value?: number | null;
      /** 单位，写在数后面（「元」「人」），不写进 label。 */
      unit?: string;
      placeholder?: string;
      onChange?: (v: number | null) => void;
    }
  | { type: 'time'; value?: string; onChange?: (hhmm: string) => void }
  | { type: 'date'; value?: string; onChange?: (isoDate: string) => void }
  | { type: 'select'; value?: string; options: (string | Option)[]; onChange?: (v: string) => void }
);
/**
 * 表单里的一项，放在 Section 里，名字在左。文字和数字就在这一行里直接输入（每改一个字
 * 交一次 onChange）；时间、日期、选项点开选择器。
 */
export function Field(props: FieldProps): JSX.Element {
  return h('Field', props);
}

export interface SearchProps {
  placeholder: string;
  value?: string;
  /** 搜着呢：清除键的位置转圈。 */
  busy?: boolean;
  /** 按键盘上的「搜索」才交；点清除键交 ''。去学校系统、网上搜的放这里。 */
  onSubmit: (query: string) => void;
  /** 每改一个字交一次，只用来筛选手上已有的数据。 */
  onChange?: (text: string) => void;
}
/** 搜索框。放在页面最上面（Page 的第一个孩子）；结果放在它下面。 */
export const Search = native<SearchProps>('Search');

export type ChoiceProps = {
  /** 文字、{ value, label }，或带第二行小字的 { value, label, detail }。 */
  options: (string | Option)[];
} & (
  | { multiple?: false; value: string; onChange: (v: string) => void }
  | { multiple: true; value: string[]; onChange: (v: string[]) => void }
);
/** 从几项里选一项，或选几项（multiple）：一项一行，选中的右边打勾。放在 Section 里。 */
export function Choice({ options, ...props }: ChoiceProps): JSX.Element {
  return h('Choice', { ...props, options: options.map((o) => (typeof o === 'string' ? { value: o, label: o } : o)) });
}

export interface SegmentedProps {
  value: string;
  onChange: (v: string) => void;
  /** 2 到 4 项。[{ value, label }]，或者 { value: label }。 */
  options: Option[] | Record<string, string>;
}
/**
 * 分段控件：同一样东西的几种看法之间切换（「借阅中 / 历史」「日 / 周 / 月」），放在页面
 * 上方。不同的功能不用它切换，用 Tabs 或者下一页。
 */
export function Segmented({ options, ...props }: SegmentedProps): JSX.Element {
  const list = Array.isArray(options) ? options : Object.entries(options).map(([value, label]) => ({ value, label }));
  return h('Segmented', { ...props, options: list });
}

export interface TabItem {
  value: string;
  label: string;
  icon: IconName;
}
export interface TabsProps {
  value: string;
  onChange: (v: string) => void;
  /** 2 到 5 个并列的功能。 */
  items: TabItem[];
  /** 当前那一格的 Page。 */
  children: Child;
}
/**
 * 底部标签栏：应用有几个并列的功能（「借阅 / 检索 / 收藏」）时，各占一格，切换时换掉
 * 上面那一页。只放在 App 根组件的最外层，里面是当前标签的 Page；从标签页 open 的下一页
 * 不带标签栏。
 */
export const Tabs = native<TabsProps>('Tabs');

export type ChipsProps = {
  /** [{ value, label }]，或者 { value: label }。 */
  options: Option[] | Record<string, string>;
} & (
  | { multiple?: false; value: string; onChange: (v: string) => void }
  | { multiple: true; value: string[]; onChange: (v: string[]) => void }
);
/** 一排筛选标签：按条件筛下面那一个列表，可单选或多选（multiple）。 */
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
  /** 清空、删除这类：红字。放在 Section 里是一行。 */
  danger?: boolean;
}
export function Button({ children, ...props }: ButtonProps): JSX.Element {
  return h('Button', press(props), children);
}

/** 进度未知的等待：一个转圈，等得久（300 毫秒以上）才出来。 */
export const Loading = native<{}>('Loading');

/**
 * resource 取来的数据：加载中显示转圈，出错显示原因和「重试」，有数据就交给 children。
 * 重取时保留旧数据；重取出错时在旧数据上面提示。用户没有允许这项权限时显示「未允许…」和「允许」；
 * 有别的办法可用（手动添加）时，先看 permission() 换成自己的界面。
 *
 *   <Loaded value={rooms}>{(list) => list.map((r) => <Row key={r.id} title={r.name} />)}</Loaded>
 */
export function Loaded<T>({ value, children }: { value: Resource<T>; children: (data: T) => Child }): JSX.Element {
  const render = Array.isArray(children) ? (children as any)[0] : children;
  const access = __refusal(value.error);
  const error = access
    ? h('Message', { kind: 'info', text: value.error!, actionLabel: '允许', onAction: () => access.request().then((s) => { if (s === 'granted') value.reload(); }) })
    : value.error && h('Message', { kind: 'error', text: value.error, actionLabel: '重试', onAction: value.reload });
  if (value.data == null) return value.error ? error : h('Loading', {});
  return h(Fragment, {}, error || null, render(value.data));
}

export interface LinkProps {
  label: string;
  /** 第二行的小字：里面能设置什么。名字说清了就不写。 */
  detail?: string;
  /** 右边写的现在的取值（「2 门」「每天 08:00」）。 */
  value?: string;
  /** 打开哪一页。 */
  to: Component;
}
/** 点了打开下一页的一行，行尾有 ›，和 App 设置里的一样。放在 Section 里，多用在设置页；数据列表用 Row。 */
export const Link = (props: LinkProps): JSX.Element => h('Link', press(props));

export const Toggle = native<{
  label: string;
  /** 第二行的小字：打开以后会怎样。名字说清了就不写。 */
  detail?: string;
  value: boolean; onChange: (v: boolean) => void;
}>('Toggle');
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
export interface MenuItem {
  label: string;
  icon?: IconName;
  /** 删除、移除这类，放在最后。 */
  destructive?: boolean;
  onPress: Press;
}
/** 「⋯」按钮，点开一列短操作。 */
export const Menu = native<{ items: MenuItem[] }>('Menu');
/** 图标按钮：放在行里、卡片里的小圆钮。label 给读屏念。 */
export const IconButton = native<{ icon: IconName; label: string; onPress: Press }>('IconButton');
/** 列表下面的「加载更多」：分页取的结果（搜索结果）还有下一页时显示。 */
export const LoadMore = native<{ hasMore: boolean; busy?: boolean; label?: string; onPress: Press }>('LoadMore');
export const AskRemi = native<{ prompt: string; label?: string; context?: unknown }>('AskRemi');

// ---------------------------------------------------------------- 布局积木

export const Stack = native<{
  dir?: 'row' | 'column'; gap?: Gap; pad?: Gap; align?: 'start' | 'center' | 'end' | 'stretch' | 'baseline';
  justify?: 'start' | 'center' | 'end' | 'between'; flex?: number; children?: Child;
}>('Stack');
export const Grid = native<{ columns: number; gap?: Gap; children?: Child }>('Grid');
export const Box = native<{ bg?: Tone; radius?: Radius; pad?: Gap; gap?: Gap; onPress?: Press; children?: Child }>('Box');
export const Text = native<{
  /** 也可以给会动的数（显示成整数）或 frame 算出的文字，数字滚动这么写。 */
  text?: string | number | null | Derived<number> | Derived<string>; role?: TextRole; tone?: Tone; numeric?: boolean; strike?: boolean; maxLines?: number;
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
export const Scroll = native<{
  dir?: 'row' | 'column'; gap?: Gap;
  /** 滚了多远，写进这个 motion。 */
  scroll?: MotionValue; children?: Child;
}>('Scroll');

/** 拖动：手指动多少，给的 motion 就动多少，不经过应用。只给 x 就只管横向（页面照常上下滚），只给 y 只管纵向。 */
export interface Drag {
  x?: MotionValue; y?: MotionValue;
  /** 能到的范围，拉过头会越拉越沉，松手弹回来。 */
  minX?: number; maxX?: number; minY?: number; maxY?: number;
  /** 松手后停在这几处里顺着去势最近的一处。[0] 就是总弹回原位。不给就停在松手的地方。 */
  snapX?: number[]; snapY?: number[];
  onStart?: () => void;
  /** 松手时：位置、速度（每秒多少像素）、会停在哪（toX、toY）。要据此做事（划走删除、翻页）写在这里。 */
  onEnd?: (e: { x: number; y: number; vx: number; vy: number; toX: number; toY: number }) => void;
}
/** 双指缩放、旋转。 */
export interface Pinch {
  scale?: MotionValue;
  /** 角度，度。 */
  rotate?: MotionValue;
  min?: number; max?: number;
  onEnd?: (e: { scale: number; rotate: number }) => void;
}

/**
 * 手势。onTap、onLongPress、onSwipe 这些报一下发生了什么；要跟着手指动的，用 drag、pinch、press 把手指的
 * 位置接到 motion 上，再用 Motion 画出来。列表里左滑露出按钮、长按拖动排序直接用 Row 的 swipe、Section 的 onMove。
 */
export const Gesture = native<{
  onTap?: Press; onDoubleTap?: Press; onLongPress?: Press;
  /** 往哪个方向划了一下。 */
  onSwipe?: (dir: 'left' | 'right' | 'up' | 'down') => void;
  drag?: Drag; pinch?: Pinch;
  /** 按着时到 1，松开回 0：<Motion scale={press.map([0, 1], [1, 0.96])}>。 */
  press?: MotionValue;
  children?: Child;
}>('Gesture');

interface Moving {
  /** 横移、纵移，逻辑像素，向右向下为正。 */
  x?: Num; y?: Num;
  scale?: Num; scaleX?: Num; scaleY?: Num;
  /** 转多少度，顺时针。rotateX、rotateY 是绕横轴、纵轴翻（翻卡片）。 */
  rotate?: Num; rotateX?: Num; rotateY?: Num;
  /** 0 到 1。 */
  opacity?: Num;
  /** 写了就占这么宽、这么高，放不下的部分裁掉。 */
  width?: Num; height?: Num;
  radius?: Num;
  bg?: Tone | Derived<Tone>;
}
/**
 * 里面的东西怎么动。参数写普通的数，数变了就动过去；写会动的数（motion、map、frame）就每一帧跟着它：
 *
 *   <Motion x={open ? 0 : 240} opacity={open ? 1 : 0}>…</Motion>
 *
 * 只改画法不改排版（width、height 除外），旁边的东西不会让位。
 */
export const Motion = native<Moving & {
  /** 第一次出现时从哪里动过来：from={{ opacity: 0, y: 16 }}。只写要动的几项，要是普通的数。 */
  from?: { x?: number; y?: number; scale?: number; scaleX?: number; scaleY?: number; rotate?: number; rotateX?: number; rotateY?: number; opacity?: number; width?: number; height?: number; radius?: number };
  /** 普通的数变了时怎么动过去。 */
  move?: Move;
  /** 缩放、旋转绕着哪里，默认正中。 */
  origin?: 'center' | 'top' | 'bottom' | 'left' | 'right';
  children?: Child;
}>('Motion');

/** 叠着放，后写的在上面。align 是各层怎么对齐，默认铺满宽度、顶部对齐。 */
export const Layers = native<{ align?: 'stretch' | 'center' | 'top' | 'bottom' | 'left' | 'right'; height?: number; children?: Child }>('Layers');

// ---------------------------------------------------------------- 画布
//
// 组件表达不了的图（周课表、座位图、平面图）用 Canvas 自己画：交一组图形，后写的盖在前面的上面。
// 坐标是逻辑像素，左上角是 0,0；颜色只能用 Tone。每个图形都可以有自己的 onPress。坐标、颜色都可以是会动的数。

interface Shape {
  tone?: Tone | Derived<Tone>;
  /** 0 到 1，默认 1。用来调出浅底色，如 tone="accent" opacity={0.12}。 */
  opacity?: Num;
  onPress?: Press;
}
interface Outlined extends Shape {
  /** 描边颜色。只给 stroke 不给 tone 时不填色。 */
  stroke?: Tone | Derived<Tone>;
  strokeWidth?: Num;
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
export const Rect = native<Outlined & { x: Num; y: Num; w: Num; h: Num; radius?: Num | Radius }>('Rect');
/** 圆，cx/cy 是圆心。 */
export const Circle = native<Outlined & { cx: Num; cy: Num; r: Num }>('Circle');
/** 线段。dash 给 true 或虚线每段的长度。 */
export const Segment = native<Shape & { x1: Num; y1: Num; x2: Num; y2: Num; width?: Num; dash?: boolean | number }>('Segment');
/** SVG 路径，d 认 M L H V C S Q T A Z。 */
export const Path = native<Outlined & { d: string | Derived<string> }>('Path');
/**
 * 一段字。x 按 align 定是左边（start）、中间（center）还是右边（end）；y 是上沿，valign="middle" 时是中线。
 * 给了 maxWidth 会折行，maxLines 限行数，超出写省略号。
 */
export const Label = native<Shape & {
  x: Num; y: Num; text: string | number | Derived<number> | Derived<string>; role?: TextRole; align?: 'start' | 'center' | 'end';
  valign?: 'top' | 'middle'; maxWidth?: number; maxLines?: number; numeric?: boolean; bold?: boolean;
}>('Label');
/** 图片，铺满给的框。src 是网址或 media.pick() 的句柄（media:<id>）。 */
export const Picture = native<Shape & { x: Num; y: Num; w: Num; h: Num; src: string; radius?: Num | Radius }>('Picture');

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
for (const [name, fn] of Object.entries({ Page, Section, Row, Field, Chips, Choice, Link, Segmented, Button, Loaded, List })) (fn as any).$ui = name;
