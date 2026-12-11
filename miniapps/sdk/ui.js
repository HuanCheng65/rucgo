// 组件目录 v1。应用里 `import { Page, Row, … } from 'rucgo/ui'`。
// 大多数直接是 App 原生组件的名字；少数在这里包一层，让常见写法更短。
const { h } = globalThis;

// ---- 原样交给 App 的 ----
export const Page = 'Page';
export const Stat = 'Stat';
export const Button = 'Button';
export const Toggle = 'Toggle';
export const Slider = 'Slider';
export const Progress = 'Progress';
export const Checklist = 'Checklist';
export const Chart = 'Chart';
export const Badge = 'Badge';
export const Message = 'Message';
export const Menu = 'Menu';
export const AskRemi = 'AskRemi';
export const Stack = 'Stack';
export const Grid = 'Grid';
export const Box = 'Box';
export const Text = 'Text';
export const Icon = 'Icon';
export const Image = 'Image';
export const Spacer = 'Spacer';
export const Scroll = 'Scroll';
export const VirtualList = globalThis.VirtualList;

// ---- 包了一层的 ----

/** 分组卡片。empty：没有行时显示的话（不画空卡片）。 */
export function Section({ empty, children, ...props }) {
  if (!children || children.length === 0) return empty ? h('Message', { kind: 'empty', text: empty }) : null;
  return h('Section', props, children);
}

/**
 * 一行。meta 可以给数组，空的项自动去掉。
 * 写在 Row 里面的东西（通常是按钮）在 expanded 时显示在这一行下面；按钮默认平分宽度。
 */
export function Row({ meta, expanded, children, ...props }) {
  const row = h('Row', { ...props, meta: Array.isArray(meta) ? meta.filter(Boolean).join('  ') || undefined : meta });
  if (!expanded || !children || children.length === 0) return row;
  const actions = children.map((c) => (c.type === 'Button' && c.props.flex === undefined
    ? { ...c, props: { ...c.props, flex: 1 } } : c));
  return h('Stack', { gap: 's' }, row, h('Stack', { dir: 'row', gap: 's', pad: 'm' }, actions));
}

/** 一排可选的。options 可以是数组 [{ value, label }]，也可以是 { value: label }。 */
export function Chips({ options, ...props }) {
  const list = Array.isArray(options) ? options : Object.entries(options).map(([value, label]) => ({ value, label }));
  return h('Chips', { ...props, options: list });
}

/** 一项设置或输入。onSubmit：只要用户填的值、不显示已填内容（比如「粘贴一段短信」）。 */
export function Field({ onSubmit, ...props }) {
  return h('Field', onSubmit ? { value: '', ...props, onChange: onSubmit } : props);
}
