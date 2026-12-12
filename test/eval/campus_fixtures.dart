/// 评测用的学校数据：只读能力换成写死的示例返回，形状照各能力的 description。
///
/// 评测环境没有登录学校系统，真调只会报错；模型看不到数据就只能自己编假数据看界面，
/// 和用户手机上的情况差得远。这里给一份像样的数据，让试跑和真机接近。
library;

import 'package:rucgo/capabilities/capability.dart';

String _d(DateTime t) =>
    '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
String _t(DateTime t) => '${_d(t)}T${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

Map<String, Object? Function(Map<String, Object?> args)> campusFixtures(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  DateTime day(int n, [int h = 0, int m = 0]) => today.add(Duration(days: n, hours: h, minutes: m));

  final trades = [
    for (var i = 0; i < 24; i++)
      {
        'at': _t(day(-(i ~/ 3), [7, 12, 18][i % 3], 10 + i)),
        'merchant': ['中区食堂', '东区食堂', '品园超市', '西区食堂', '开水房'][i % 5],
        'kind': '消费',
        'amount': -[850, 1520, 2390, 1200, 50, 1680][i % 6],
      },
    {'at': _t(day(-2, 20)), 'merchant': '银行转账充值', 'kind': '充值', 'amount': 20000},
  ]..sort((a, b) => (b['at']! as String).compareTo(a['at']! as String));

  return {
    'me.profile.get': (_) => {
          'name': '张同学',
          'number': '2023201234',
          'kind': '本科生',
          'level': 'undergraduate',
          'organization': '信息学院',
        },
    'calendar.events.list': (_) => [
          {
            'date': _d(day(0)),
            'title': '数据结构',
            'location': '公教二 2203',
            'note': null,
            'category': 'course',
            'start': _t(day(0, 8)),
            'end': _t(day(0, 9, 35)),
            'allDay': false,
          },
          {
            'date': _d(day(1)),
            'title': '线性代数',
            'location': '明德主楼 0302',
            'note': null,
            'category': 'course',
            'start': _t(day(1, 10)),
            'end': _t(day(1, 11, 35)),
            'allDay': false,
          },
        ],
    'academic.exams.list': (_) => [
          {
            'batch': '期末考试',
            'course': '数据结构',
            'time': '${_d(day(9))} 08:30-10:30',
            'start': _t(day(9, 8, 30)),
            'room': '公教一 1301',
            'seat': '23',
            'conflict': false,
          },
          {
            'batch': '期末考试',
            'course': '线性代数',
            'time': '${_d(day(12))} 14:00-16:00',
            'start': _t(day(12, 14)),
            'room': '明德主楼 0201',
            'seat': '7',
            'conflict': false,
          },
          {
            'batch': '期末考试',
            'course': '大学英语',
            'time': '第 18 周周三 下午',
            'start': null,
            'room': null,
            'seat': null,
            'conflict': false,
          },
        ],
    'academic.grades.list': (_) => {
          'gpa': 3.62,
          'courses': [
            for (final (term, course, cat, cr, score, gp) in [
              ('2024-2025-1', '高等数学 I', '必修', 5.0, '92', 4.0),
              ('2024-2025-1', '程序设计基础', '必修', 3.0, '88', 3.7),
              ('2024-2025-1', '体育', '必修', 1.0, '通过', null),
              ('2024-2025-2', '高等数学 II', '必修', 5.0, '81', 3.3),
              ('2024-2025-2', '中国近现代史纲要', '必修', 3.0, '86', 3.7),
              ('2024-2025-2', '电影艺术鉴赏', '通识', 2.0, '优秀', 4.0),
              ('2025-2026-1', '离散数学', '必修', 3.0, '78', 3.0),
            ])
              {
                'term': term,
                'course': course,
                'category': cat,
                'credits': cr,
                'score': score,
                'gradePoint': gp,
                'teacher': '王老师',
              },
          ],
        },
    'card.account.get': (_) => {
          'balance': 12650,
          'status': '正常',
          'validUntil': '2027-07-01',
          'lastTradeAt': trades.first['at'],
        },
    'card.trades.list': (_) => trades,
    'card.bills.monthly': (_) => {
          'total': 68420,
          'items': [
            {'category': '餐饮', 'amount': 52300},
            {'category': '购物', 'amount': 14120},
            {'category': '其他', 'amount': 2000},
          ],
        },
    'card.dorm.get': (_) => {'building': '品园 3 楼', 'room': '228', 'kwh': 46.2, 'pricePerKwh': 0.5},
    'sports.crowd.get': (_) => [
          {'site': '健身房', 'venue': '世纪馆', 'inside': 38, 'today': 412},
          {'site': '游泳馆', 'venue': '世纪馆', 'inside': 21, 'today': 160},
          {'site': '羽毛球馆', 'venue': '东区体育馆', 'inside': 55, 'today': null},
        ],
    'canteen.crowd.get': (_) => {
          'updatedAt': _t(now),
          'places': [
            {'name': '中区食堂', 'current': 320, 'peak': 600, 'crowding': 'moderate'},
            {'name': '东区食堂', 'current': 140, 'peak': 450, 'crowding': 'relaxed'},
            {'name': '西区食堂', 'current': 410, 'peak': 450, 'crowding': 'packed'},
            {'name': '北区食堂', 'current': 260, 'peak': 380, 'crowding': 'crowded'},
          ],
        },
    'notices.search': (_) => [
          {
            'id': 9031,
            'title': '关于 2026 年国家奖学金评审结果的公示',
            'org': '学生处',
            'publishedAt': _t(day(-1, 16)),
            'pinned': false,
            'read': false,
          },
          {
            'id': 9024,
            'title': '图书馆寒假开放时间安排',
            'org': '图书馆',
            'publishedAt': _t(day(-2, 10)),
            'pinned': true,
            'read': true,
          },
          {
            'id': 9010,
            'title': '关于做好期末考试工作的通知',
            'org': '教务处',
            'publishedAt': _t(day(-4, 9)),
            'pinned': false,
            'read': false,
          },
        ],
    'notices.get': (a) => {
          'id': a['id'] ?? 9031,
          'title': '关于 2026 年国家奖学金评审结果的公示',
          'org': '学生处',
          'publishedAt': _t(day(-1, 16)),
          'text': '经学院推荐、学校评审，现将 2026 年国家奖学金拟获奖学生名单予以公示。\n公示期为五个工作日。',
          'attachments': [
            {'name': '拟获奖名单.pdf', 'url': 'https://xsc.ruc.edu.cn/a/9031.pdf'},
          ],
        },
    'spaces.rooms': (_) => [
          for (final (id, name, cat) in [
            (101, '研讨室 A', '小型研讨室'),
            (102, '研讨室 B', '小型研讨室'),
            (201, '团体活动室 1', '团体活动室'),
          ])
            {
              'id': id,
              'name': name,
              'category': cat,
              'campus': '中关村校区',
              'building': '学生活动中心',
              'address': '学生活动中心 3 层',
              'capacity': cat == '小型研讨室' ? 8 : 30,
            },
        ],
    'spaces.slots': (a) => [
          for (var d = 0; d < 7; d++)
            for (var s = 0; s < 6; s++)
              {
                'date': _d(day(d)),
                'time': s + 1,
                'start': '${(8 + s * 2).toString().padLeft(2, '0')}:00',
                'end': '${(10 + s * 2).toString().padLeft(2, '0')}:00',
                'free': d < 5 && (d + s) % 3 != 0,
                'left': d < 5 && (d + s) % 3 != 0 ? 1 : 0,
                if (d >= 5) 'opensOn': _d(day(d - 4)),
              },
        ],
    'spaces.mine': (_) => [
          {
            'id': 5512,
            'room': 101,
            'name': '研讨室 A',
            'address': '学生活动中心 3 层',
            'periods': [
              {'date': _d(day(2)), 'start': '14:00', 'end': '16:00'},
            ],
            'text': '${_d(day(2))} 14:00-16:00',
            'status': '已通过',
            'cancellable': true,
          },
        ],
  };
}

/// 把有示例数据的只读能力换成返回示例数据的一份，其余原样。
List<Capability> withFixtures(List<Capability> all, DateTime now) {
  final fixtures = campusFixtures(now);
  return [
    for (final c in all)
      if (c.consequence == Consequence.read ? fixtures[c.name] : null case final f?)
        Capability(
          name: c.name,
          version: c.version,
          consequence: c.consequence,
          scope: c.scope,
          description: c.description,
          run: (caller, args) async => f(args),
          summarize: c.summarize,
          verb: c.verb,
        )
      else
        c,
  ];
}
