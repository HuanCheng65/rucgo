// 组件目录 v1 的演示：每个组件用一次，数据照取快递的例子。手写成 JSX 编译后的样子。
function App() {
  var filter = useState('todo');
  var quiet = useState(true);
  var remind = useState('21:00');
  var mates = useState(4);
  var score = useState(88);
  var done = useState(['c4']);
  var taken = useState(false);
  var count = useState(0);

  return h('Page', { title: '组件目录', actions: [{ icon: 'edit', label: '修改', onPress: function () {} }] },
    h(Stat, null),
    h('Chips', { options: [{ value: 'todo', label: '待取' }, { value: 'done', label: '已取' }, { value: 'all', label: '全部' }],
      value: filter[0], onChange: filter[1] }),
    h('Section', { title: '待取', more: function () {} },
      h('Row', { title: '东门菜鸟驿站', meta: '营业至 21:00', value: '6-2-3017', onPress: function () {} }),
      h('Row', { title: '品园京东快递', meta: '今天到期', badge: '急', value: '3-1-0442' })),
    h('Section', { title: '设置' },
      h('Field', { label: '提醒时间', type: 'time', value: remind[0], onChange: remind[1] }),
      h('Field', { label: '室友人数', type: 'select', value: mates[0], onChange: mates[1],
        options: [2, 3, 4, 5, 6].map(function (n) { return { value: n, label: n + ' 人' }; }) }),
      h('Toggle', { label: '上课时不提醒', value: quiet[0], onChange: quiet[1] })),
    h('Section', { title: '绩点推算' },
      h('Slider', { label: '数据结构', min: 60, max: 100, value: score[0], onChange: score[1] }),
      h('Progress', { label: '专业选修', value: 6, max: 8 })),
    h('Section', { title: '复习' },
      h('Checklist', { items: [{ value: 'c4', label: '第 4 章' }, { value: 'c5', label: '第 5 章' }, { value: 'c6', label: '第 6 章' }],
        value: done[0], onChange: done[1] })),
    h('Section', { title: '本月电费' },
      h('Chart', { kind: 'bar', data: [['9 月', 42], ['10 月', 65], ['11 月', 51], ['12 月', 88]].map(function (d) { return { label: d[0], value: d[1] }; }) })),
    h('Section', { title: '餐费与预算' },
      h('Chart', { kind: 'bar', marks: [{ y: 600, label: '预算 600' }],
        series: [
          { name: '本学期', data: [['9 月', 520], ['10 月', 640], ['11 月', 580], ['12 月', 310]].map(function (d) { return { label: d[0], value: d[1] }; }) },
          { name: '上学期', tone: 'tertiary', data: [['9 月', 480], ['10 月', 560], ['11 月', 610], ['12 月', 590]].map(function (d) { return { label: d[0], value: d[1] }; }) },
        ] })),
    h('Section', { title: '比例' },
      h('Stack', { dir: 'row', gap: 'l', pad: 'm', align: 'center' },
        h('Ring', { value: 72 }, h('Text', { text: '72%', role: 'titleMedium', numeric: true })),
        h('Ring', { segments: [{ value: 18, tone: 'accent' }, { value: 9, tone: 'positive' }, { value: 4, tone: 'warning' }], size: 56 }),
        h('Ring', { value: 30, max: 30, tone: 'positive', size: 40 }))),
    h('Section', { title: '画布' },
      h('Canvas', { height: 120, label: '示意' },
        h('Rect', { x: 16, y: 16, w: 120, h: 72, radius: 'inner', tone: 'accent', opacity: 0.14 }),
        h('Label', { x: 26, y: 22, text: '机器学习', role: 'labelMedium', bold: true }),
        h('Label', { x: 26, y: 66, text: '公教一楼 1201', role: 'labelSmall', tone: 'secondary' }),
        h('Circle', { cx: 190, cy: 52, r: 26, stroke: 'positive', strokeWidth: 3 }),
        h('Path', { d: 'M 240 88 L 270 24 L 300 88 Z', tone: 'warning', opacity: 0.8 }),
        h('Path', { d: 'M 230 100 Q 280 60 340 100', stroke: 'secondary', strokeWidth: 2 }),
        h('Segment', { x1: 16, y1: 104, x2: 340, y2: 104, dash: true }))),
    h('Section', { title: '近四周' },
      h('Chart', { kind: 'line', height: 120, data: [3.52, 3.58, 3.61, 3.66].map(function (v, i) { return { label: '第 ' + (i + 1) + ' 周', value: v }; }) })),
    h('Stack', { dir: 'column', gap: 'm' },
      h('Stack', { dir: 'row', gap: 's' },
        h('Badge', { tone: 'warning' }, '待取'),
        h('Badge', { tone: 'positive' }, '已取'),
        h('Badge', { tone: 'neutral' }, '已退回'),
        h('Spacer', null),
        h('Menu', { items: [
          { label: '复制取件码', icon: 'copy', onPress: function () {} },
          { label: '查看原短信', icon: 'sms', onPress: function () {} },
          { label: '删除', icon: 'delete', destructive: true, onPress: function () {} }] })),
      h('Box', { bg: 'accent', radius: 'card', pad: 'l', onPress: function () { count[1](count[0] + 1); } },
        h('Stack', { gap: 's' },
          h('Text', { role: 'labelMedium', tone: 'onAccent', text: '待取快递' }),
          h('Stack', { dir: 'row', align: 'baseline' },
            h('Text', { role: 'displaySmall', tone: 'onAccent', numeric: true, text: '6-2-3017' }),
            h('Spacer', null),
            h('Text', { role: 'bodySmall', tone: 'onAccent', text: '东门菜鸟驿站' })))),
      h('Grid', { columns: 2, gap: 's' },
        h('Box', { bg: 'surface', radius: 'card', pad: 'l' },
          h('Stack', { dir: 'row', gap: 's' }, h('Icon', { name: 'package' }), h('Text', { role: 'titleMedium', text: '驿站' }))),
        h('Box', { bg: 'surface', radius: 'card', pad: 'l' },
          h('Stack', { dir: 'row', gap: 's' }, h('Icon', { name: 'locker' }), h('Text', { role: 'titleMedium', text: '快递柜' })))),
      h('Button', { primary: true, onPress: function () { taken[1](!taken[0]); } }, taken[0] ? '撤销' : '已取'),
      h('Button', { onPress: function () {} }, '粘贴短信'),
      h('AskRemi', { prompt: '这件怎么取', context: { code: '6-2-3017' } })),
    h('Message', { kind: 'empty', text: '暂无待取快递', actionLabel: '粘贴短信', onAction: function () {} }));
}

function Stat() {
  return h('Stat', { value: '3.66', delta: 0.04, caption: '预计总绩点' });
}
