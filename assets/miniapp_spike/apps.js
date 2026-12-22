// 三个测量用的小应用，写法照组件目录 v1：语义组件 + 少量布局积木。

function __rand(seed) {
  var s = seed;
  return function () { s = (s * 1103515245 + 12345) & 0x7fffffff; return s / 0x7fffffff; };
}

// 一、计数：最小的树，量往返的固定开销。
defineApp('counter', {
  init: function () { return { count: 0, step: 1, open: false }; },
  render: function (s) {
    return h('Page', { title: '计数' },
      h('Card', { title: '今天喝水' },
        h('Stack', { dir: 'v', gap: 'l', pad: 'l' },
          h('Text', { role: 'displaySmall', numeric: true, text: String(s.count) }),
          h('Stack', { dir: 'h', gap: 's' },
            [1, 5, 10].map(function (n) {
              return h('Chip', { key: 'step' + n, label: '每次 ' + n, selected: s.step === n,
                onTap: function () { setState({ step: n }); } });
            })),
          h('Stack', { dir: 'h', gap: 's' },
            h('Button', { label: '加', primary: true, onTap: function () { setState({ count: s.count + s.step }); } }),
            h('Button', { label: '减', onTap: function () { setState({ count: Math.max(0, s.count - s.step) }); } }),
            h('Button', { label: s.open ? '收起' : '记录', onTap: function () { setState({ open: !s.open }); } })),
          h('Expand', { open: s.open },
            h('Text', { role: 'bodyMedium', text: '共加了 ' + Math.round(s.count / s.step) + ' 次，按 8 杯算还差 ' + Math.max(0, 8 - s.count) + ' 杯。' }))))
    );
  }
});

// 二、待取快递：300 条，点一条切换「已取」，上面三个筛选。每次整棵树重算（约 1500 个节点）。
var __stations = ['东区菜鸟驿站', '西区菜鸟驿站', '品园京东快递', '知行丰巢柜 3 号', '中区顺丰站', '北区邮政'];
var __carriers = ['中通', '圆通', '韵达', '申通', '京东', '顺丰', '邮政'];
defineApp('parcels', {
  init: function () {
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
    return { items: items, filter: 'todo' };
  },
  render: function (s) {
    var shown = s.items.filter(function (p) {
      return s.filter === 'all' || (s.filter === 'todo' ? !p.taken : p.taken);
    });
    var todo = s.items.filter(function (p) { return !p.taken; }).length;
    return h('Page', { title: '取快递' },
      h('Stack', { dir: 'v', gap: 'm', pad: 'l' },
        h('Text', { role: 'headlineSmall', numeric: true, text: todo + ' 件待取' }),
        h('Stack', { dir: 'h', gap: 's' },
          [['todo', '待取'], ['done', '已取'], ['all', '全部']].map(function (f) {
            return h('Chip', { key: f[0], label: f[1], selected: s.filter === f[0],
              onTap: function () { setState({ filter: f[0] }); } });
          }))),
      h('List', null,
        shown.map(function (p) {
          return h('Row', {
            key: p.id,
            title: p.station,
            meta: p.carrier + '  ' + p.code + '  ' + (p.days === 0 ? '今天到期' : p.days + ' 天后到期'),
            badge: p.taken ? '已取' : (p.days === 0 ? '急' : null),
            onTap: function () {
              setState(function (st) {
                return { items: st.items.map(function (q) { return q.id === p.id ? Object.assign({}, q, { taken: !q.taken }) : q; }) };
              });
            }
          });
        }))
    );
  }
});

// 三、搜课：2000 门课，每输一个字过滤一次。
var __words = ['数据', '结构', '算法', '经济', '原理', '中国', '近代', '史纲', '高等', '数学', '线性', '代数', '概率',
  '统计', '程序', '设计', '法学', '导论', '社会', '心理', '新闻', '传播', '哲学', '马克思', '主义', '基本', '国际',
  '关系', '财政', '金融', '会计', '管理', '机器', '学习', '人工', '智能', '文学', '写作', '英语', '听说'];
var __teachers = ['王', '李', '张', '刘', '陈', '杨', '赵', '黄', '周', '吴'];
defineApp('search', {
  init: function () {
    var r = __rand(7), courses = [];
    for (var i = 0; i < 2000; i++) {
      var n = 2 + Math.floor(r() * 3), name = '';
      for (var j = 0; j < n; j++) name += __words[Math.floor(r() * __words.length)];
      courses.push({ id: 'c' + i, name: name, teacher: __teachers[Math.floor(r() * 10)] + '老师',
        credit: 1 + Math.floor(r() * 4), seats: Math.floor(r() * 120) });
    }
    return { courses: courses, q: '' };
  },
  render: function (s) {
    var q = s.q.trim();
    var shown = q ? s.courses.filter(function (c) { return c.name.indexOf(q) >= 0 || c.teacher.indexOf(q) >= 0; }) : s.courses;
    return h('Page', { title: '搜课' },
      h('Stack', { dir: 'v', gap: 'm', pad: 'l' },
        h('Search', { key: 'q', hint: '课名或老师', value: s.q, onChange: function (v) { setState({ q: v }); } }),
        h('Text', { role: 'labelMedium', numeric: true, text: shown.length + ' 门' })),
      h('List', null,
        shown.slice(0, 500).map(function (c) {
          return h('Row', { key: c.id, title: c.name,
            meta: c.teacher + '  ' + c.credit + ' 学分  余 ' + c.seats,
            badge: c.seats === 0 ? '满' : null });
        }))
    );
  }
});
