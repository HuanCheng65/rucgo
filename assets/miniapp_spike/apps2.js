// 第二轮的三个应用：与第一轮同样的界面，改用组件和 useState 写（JSX 编译后的样子）。

function __rand(seed) {
  var s = seed;
  return function () { s = (s * 1103515245 + 12345) & 0x7fffffff; return s / 0x7fffffff; };
}

function Counter() {
  var count = useState(0), step = useState(1), open = useState(false);
  var c = count[0], st = step[0];
  return h('Page', { title: '计数' },
    h('Card', { title: '今天喝水' },
      h('Stack', { dir: 'v', gap: 'l', pad: 'l' },
        h('Text', { role: 'displaySmall', numeric: true, text: String(c) }),
        h('Stack', { dir: 'h', gap: 's' },
          [1, 5, 10].map(function (n) {
            return h('Chip', { key: 'step' + n, label: '每次 ' + n, selected: st === n, onTap: function () { step[1](n); } });
          })),
        h('Stack', { dir: 'h', gap: 's' },
          h('Button', { label: '加', primary: true, onTap: function () { count[1](function (x) { return x + st; }); } }),
          h('Button', { label: '减', onTap: function () { count[1](function (x) { return Math.max(0, x - st); }); } }),
          h('Button', { label: open[0] ? '收起' : '记录', onTap: function () { open[1](!open[0]); } })),
        h('Expand', { open: open[0] },
          h('Text', { role: 'bodyMedium', text: '共加了 ' + Math.round(c / st) + ' 次，按 8 杯算还差 ' + Math.max(0, 8 - c) + ' 杯。' })))));
}
defineApp('counter', Counter);

var __stations = ['东区菜鸟驿站', '西区菜鸟驿站', '品园京东快递', '知行丰巢柜 3 号', '中区顺丰站', '北区邮政'];
var __carriers = ['中通', '圆通', '韵达', '申通', '京东', '顺丰', '邮政'];
function __parcels() {
  var r = __rand(42), items = [];
  for (var i = 0; i < 300; i++) {
    items.push({
      id: 'p' + i,
      station: __stations[Math.floor(r() * __stations.length)],
      carrier: __carriers[Math.floor(r() * __carriers.length)],
      code: (1 + Math.floor(r() * 9)) + '-' + (1 + Math.floor(r() * 6)) + '-' + (1000 + Math.floor(r() * 9000)),
      days: Math.floor(r() * 5),
      taken: r() < 0.3
    });
  }
  return items;
}

// 一行快递。参数没变就不重算。
function ParcelRow(props) {
  var p = props.p;
  return h('Row', {
    title: p.station,
    meta: p.carrier + '  ' + p.code + '  ' + (p.days === 0 ? '今天到期' : p.days + ' 天后到期'),
    badge: p.taken ? '已取' : (p.days === 0 ? '急' : null),
    onTap: function () { props.onToggle(p.id); }
  });
}

function Parcels() {
  var items = useState(__parcels), filter = useState('todo');
  var f = filter[0];
  // 同一个函数对象传给每一行，行的参数才比得出「没变」。真 SDK 里由 useCallback 或编译器处理。
  var toggle = useState(function () {
    return function (id) {
      items[1](function (list) {
        return list.map(function (q) { return q.id === id ? Object.assign({}, q, { taken: !q.taken }) : q; });
      });
    };
  })[0];
  var shown = items[0].filter(function (p) { return f === 'all' || (f === 'todo' ? !p.taken : p.taken); });
  var todo = 0;
  for (var i = 0; i < items[0].length; i++) if (!items[0][i].taken) todo++;
  return h('Page', { title: '取快递' },
    h('Stack', { dir: 'v', gap: 'm', pad: 'l' },
      h('Text', { role: 'headlineSmall', numeric: true, text: todo + ' 件待取' }),
      h('Stack', { dir: 'h', gap: 's' },
        [['todo', '待取'], ['done', '已取'], ['all', '全部']].map(function (x) {
          return h('Chip', { key: x[0], label: x[1], selected: f === x[0], onTap: function () { filter[1](x[0]); } });
        }))),
    h(VirtualList, { items: shown, renderItem: function (p) { return h(ParcelRow, { key: p.id, p: p, onToggle: toggle }); } }));
}
defineApp('parcels', Parcels);

var __words = ['数据', '结构', '算法', '经济', '原理', '中国', '近代', '史纲', '高等', '数学', '线性', '代数', '概率',
  '统计', '程序', '设计', '法学', '导论', '社会', '心理', '新闻', '传播', '哲学', '马克思', '主义', '基本', '国际',
  '关系', '财政', '金融', '会计', '管理', '机器', '学习', '人工', '智能', '文学', '写作', '英语', '听说'];
var __teachers = ['王', '李', '张', '刘', '陈', '杨', '赵', '黄', '周', '吴'];
function __courses() {
  var r = __rand(7), courses = [];
  for (var i = 0; i < 2000; i++) {
    var n = 2 + Math.floor(r() * 3), name = '';
    for (var j = 0; j < n; j++) name += __words[Math.floor(r() * __words.length)];
    courses.push({ id: 'c' + i, name: name, teacher: __teachers[Math.floor(r() * 10)] + '老师',
      credit: 1 + Math.floor(r() * 4), seats: Math.floor(r() * 120) });
  }
  return courses;
}

function CourseRow(props) {
  var c = props.c;
  return h('Row', { title: c.name, meta: c.teacher + '  ' + c.credit + ' 学分  余 ' + c.seats, badge: c.seats === 0 ? '满' : null });
}

function Search() {
  var courses = useState(__courses)[0], q = useState('');
  var t = q[0].trim();
  var shown = t ? courses.filter(function (c) { return c.name.indexOf(t) >= 0 || c.teacher.indexOf(t) >= 0; }) : courses;
  return h('Page', { title: '搜课' },
    h('Stack', { dir: 'v', gap: 'm', pad: 'l' },
      h('Search', { key: 'q', hint: '课名或老师', value: q[0], onChange: function (v) { q[1](v); } }),
      h('Text', { role: 'labelMedium', numeric: true, text: shown.length + ' 门' })),
    h(VirtualList, { items: shown, renderItem: function (c) { return h(CourseRow, { key: c.id, c: c }); } }));
}
defineApp('search', Search);
