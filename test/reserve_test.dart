import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';
import 'package:rucgo/systems/reserve/reserve.dart';

/// 真实响应，2026-09-01 从浏览器里已登录的网上办事大厅抓下来的。
Map<String, dynamic> _fixture(String name) =>
    asJsonObject(File('test/fixtures/$name.json').readAsStringSync());

List<ReserveSlot> _slots() {
  final data = reserveObject(_fixture('reserve_margin'));
  return [
    for (final group in data.values)
      for (final cell in group as List)
        ReserveSlot.fromJson(cell as Map<String, dynamic>),
  ];
}

void main() {
  group('信封', () {
    test('e 是整数 0 才算成功', () {
      expect(parseReserveEnvelope({'e': 0, 'm': '操作成功', 'd': <String, dynamic>{}}),
          isA<Map<String, dynamic>>());
    });

    test('e 是字符串时同样要认出来', () {
      // 成功时 e 是整数 0，出错时是字符串 "10042"。按数字比，出错那一支会被当成
      // 成功放过去，接着在 d 上炸出一个读不出原因的类型错误——失败时 d 是空数组。
      expect(
        () => parseReserveEnvelope(
            {'e': '10042', 'm': '该操作需要登录，请登录后重试', 'd': []}),
        throwsA(isA<ReserveRejected>()
            .having((x) => x.code, 'code', '10042')
            .having((x) => x.message, 'message', '该操作需要登录，请登录后重试')),
      );
    });

    test('拒绝的文字原样示人', () {
      const rejected =
          ReserveRejected(message: '当前用户无权访问该预约', code: '1');
      expect('$rejected', '当前用户无权访问该预约');
    });

    test('d 的形状不符时抛出，而不是当作空', () {
      expect(() => reserveObject({'e': 0, 'm': '', 'd': []}),
          throwsA(isA<FormatException>()));
    });
  });

  group('时段格', () {
    test('按真实响应解析', () {
      final slots = _slots();

      expect(slots, hasLength(5));
      expect(slots.first.timeId, 1776);
      expect(slots.first.label, '9:00-10:00');
    });

    test('时刻的小时不补零也要认', () {
      // 服务端给的是 `9:00-10:00`，不是 `09:00`。
      final (from, to) = parseSlotLabel('9:00-10:00');

      expect(from, const Duration(hours: 9));
      expect(to, const Duration(hours: 10));
    });

    test('带秒的写法也要认', () {
      final (from, to) = parseSlotLabel('09:00:00-10:30:00');

      expect(from, const Duration(hours: 9));
      expect(to, const Duration(hours: 10, minutes: 30));
    });

    test('读不出时刻就抛出，不给一个默认值', () {
      // 时段读错一位，人就会在错误的时间去。
      expect(() => parseSlotLabel('上午'), throwsA(isA<FormatException>()));
      expect(() => parseSlotLabel('九点-十点'), throwsA(isA<FormatException>()));
    });

    test('只有状态 1 算可约', () {
      // 实测还见过 0（已过去）与 5（尚未开放）。其余取值没见过，一律按不可约处理
      // ——凭空补一张映射表，猜错就是把不能约的说成能约。
      final byStatus = {for (final s in _slots()) s.status: s};

      expect(byStatus[1]!.bookable, isTrue);
      expect(byStatus[0]!.bookable, isFalse);
      expect(byStatus[5]!.bookable, isFalse);
    });

    test('尚未开放的格子带着开放日期', () {
      final pending = _slots().firstWhere((s) => s.status == 5);

      expect(pending.opensOn, DateTime(2026, 9, 2));
    });

    test('同一个 time_id 会出现在多天', () {
      // 它是时段模板的标识，不是某一格的标识；下单要连着日期一起给。
      final template = _slots().where((s) => s.timeId == 1776);

      expect(template.map((s) => s.date).toSet(), hasLength(3));
    });
  });

  group('记录', () {
    test('能不能取消由服务端说了算', () {
      // 服务端的拼写是 is_cancle，不是这里写错了。
      final open = ReserveOrder.fromJson({
        'id': 1,
        'resource_id': 140,
        'resource_name': '马克思主义学院会议室920',
        'resource_address': '本校区马克思主义学院会议室920',
        'period_text': '9:00-10:00',
        'status_name': '预约成功',
        'is_cancle': 1,
      });
      final closed = ReserveOrder.fromJson({
        'id': 2,
        'resource_id': 140,
        'resource_name': '马克思主义学院会议室920',
        'resource_address': '本校区马克思主义学院会议室920',
        'period_text': '9:00-10:00',
        'status_name': '已取消',
        'is_cancle': 0,
      });

      expect(open.cancellable, isTrue);
      expect(closed.cancellable, isFalse);
      expect(open.statusText, '预约成功');
      expect(open.address, '本校区马克思主义学院会议室920');
    });

    test('字段名照抄服务端的拼写，不顺手改对', () {
      // 备注的键是 remake（remark 写错了），能否取消的键是 is_cancle。改成正确
      // 拼写就一个也取不到。
      final row = ReserveOrder.fromJson({
        'id': 3,
        'resource_id': 140,
        'resource_name': '面试间',
        'resource_address': '',
        'period_text': '',
        'status_name': '预约成功',
        'is_cancel': 1,
      });

      expect(row.cancellable, isTrue, reason: 'is_cancel 与 is_cancle 都见过');
    });
  });

  // 2026-11-29 取的「中关村校区学生社区成长空间预约」，去掉了联系人与须知原文。
  group('成长空间', () {
    Map<String, dynamic> d(String name) => reserveObject(_fixture(name));

    test('资源详情：地址、须知、可约范围、约好后要填的申请表', () {
      final r = ReserveResourceDetail.fromJson(d('reserve_resource_285'));
      expect((r.campus, r.building, r.address), ('中关村校区', '东南社区', '立德公寓207'));
      expect(r.notice, isNotEmpty);
      expect(r.daysAhead, (0, 13));
      expect(r.slotLimit, 2);
      expect(r.relatedMatterId, 543);
      expect(r.relatedMatterName, contains('大型研讨室'));
      expect(r.webOnlyReasons, isEmpty);
    });

    test('时段格：可约的能点，约满的不能', () {
      final cells = (d('reserve_slots_285')['592'] as List).cast<Map<String, dynamic>>();
      final slots = [for (final c in cells) ReserveSlot.fromJson(c)];
      expect([for (final s in slots) s.bookable], [true, true, false, false]);
      expect(slots.first.from, const Duration(hours: 8));
    });
  });
  // 成长空间（hall 3）的资源清单。按 2026-12-02 只读查到的分类表构造，不是原样抓下的
  // 响应：清单里 json_allow_range 是 JSON 字符串，范围里数字与字符串混着。
  group('成长空间清单', () {
    test('类别取 arr_hardware_name 第一项，可约天数取 json_allow_range', () {
      final list = reserveObject(_fixture('reserve_list_hall3'))['list'] as List;
      final rs = [for (final r in list) ReserveResource.fromJson(r as Map<String, dynamic>, 3)];
      expect([for (final r in rs) r.category], ['小型研讨室', '大型活动室', '党建活动室', '大型活动室', '小型研讨室']);
      expect([for (final r in rs) r.daysAhead], [(0, 2), (0, 13), (0, 13), (0, 13), (0, 2)]);
      expect((rs.first.building, rs.first.address), ('东南社区', '立德公寓310'));
    });

    test('别的大厅没给类别与范围时为空，给了却读不出也为空、不抛', () {
      final base = {'id': 1, 'name': '面试间', 'capacity': 1, 'json_address': <String, dynamic>{}};
      final r = ReserveResource.fromJson(base, 7);
      expect((r.category, r.daysAhead), (null, null));
      expect(ReserveResource.fromJson({...base, 'json_allow_range': '[]', 'arr_hardware_name': []}, 7).daysAhead, isNull);
      expect(ReserveResource.fromJson({...base, 'json_allow_range': []}, 7).daysAhead, isNull);
      expect(ReserveResource.fromJson({...base, 'json_allow_range': '{"normal":{}}'}, 7).daysAhead, isNull);
      expect(ReserveResource.fromJson({...base, 'json_allow_range': '{not json'}, 7).daysAhead, isNull);
      expect(ReserveResource.fromJson({...base, 'json_allow_range': {'normal': {'range': [0, 'x']}}}, 7).daysAhead, isNull);
      expect(ReserveResource.fromJson({...base, 'arr_hardware_name': '小型研讨室'}, 7).category, isNull);
    });

    ReserveResourceDetail detail({int? related, String? name}) => ReserveResourceDetail(
          id: 1, name: '', campus: '', building: '', address: '', capacity: 8, notice: '', subType: 0,
          needsReason: false, needsTeamSize: false, needsCaptcha: false, rangeType: 'd', daysAhead: (0, 2),
          slotLimit: 2, relatedMatterId: related, relatedMatterName: name);

    test('审批还是备案：先看表名，表名为空按类别', () {
      expect(approvalOf(detail(), '小型研讨室'), ReserveApproval.none);
      expect(approvalOf(detail(related: 546, name: '申请表-小型研讨室（备案制）'), '大型活动室'), ReserveApproval.filing);
      expect(approvalOf(detail(related: 543, name: '申请表-大型研讨室（审批制）'), '小型研讨室'), ReserveApproval.approval);
      // 237、266 只有 related_id，表名为空。
      expect(approvalOf(detail(related: 546), '小型研讨室'), ReserveApproval.filing);
      expect(approvalOf(detail(related: 543), '党建活动室'), ReserveApproval.approval);
      expect(approvalOf(detail(related: 543), '大型活动室'), ReserveApproval.approval);
    });
  });

  group('预约记录的时段', () {
    Map<String, dynamic> order(Object? period) => {
          'id': 9, 'resource_id': 237, 'resource_name': '研讨室-立德公寓310', 'resource_address': '',
          'status_name': '待使用', 'is_cancle': 1, 'period_text': period,
        };

    test('对象形：按日期合并相邻时段，不露原始数据', () {
      // 2026-12-02 截图里预约卡上露出的那条。
      final o = ReserveOrder.fromJson(order({
        '2026-12-05': {'sub_name': '', 'date': '2026-12-05', 'text': ['22:00-23:00', '21:00-22:00']},
      }));
      expect(o.periodText, '12月5日 21:00-23:00');
      expect(o.periods.single.date, DateTime(2026, 12, 5));
      expect((o.periods.single.from, o.periods.single.to), (const Duration(hours: 21), const Duration(hours: 23)));
    });

    test('对象形多天、不相邻的分开写', () {
      final o = ReserveOrder.fromJson(order({
        '2026-12-06': {'sub_name': '', 'date': '2026-12-06', 'text': ['9:00-10:00']},
        '2026-12-05': {'sub_name': '', 'date': '2026-12-05', 'text': ['8:00-9:00', '10:00-11:00']},
      }));
      expect(o.periodText, '12月5日 08:00-09:00、12月5日 10:00-11:00、12月6日 09:00-10:00');
      expect(o.periods, hasLength(3));
    });

    test('真机回包：键、date、时段前后带空格与回车换行', () {
      // 2026-12-02 真机报错的那条（预约 283019）。
      final o = ReserveOrder.fromJson(order({
        ' 2026-12-05\r\n': {'sub_name': '', 'date': '2026-12-05', 'text': ['21:00-22:00\r\n', '22:00-23:00\r\n']},
      }));
      expect(o.periodText, '12月5日 21:00-23:00');
      expect(o.periods.single.date, DateTime(2026, 12, 5));
    });

    test('日期先取值里的 date，读不出再用键；全角空格也去掉', () {
      final byValue = ReserveOrder.fromJson(order({
        'x': {'sub_name': '', 'date': '\u30002026-12-05 \r\n', 'text': [' 21:00-22:00']},
      }));
      expect(byValue.periodText, '12月5日 21:00-22:00');
      final byKey = ReserveOrder.fromJson(order({
        '\r\n2026-12-06 ': {'sub_name': '', 'text': ['9:00-10:00']},
      }));
      expect(byKey.periodText, '12月6日 09:00-10:00');
    });

    test('字符串形照抄；空的写成空数组也认', () {
      expect(ReserveOrder.fromJson(order(' 12月2日 9:00-10:00 ')).periodText, '12月2日 9:00-10:00');
      expect(ReserveOrder.fromJson(order(' 12月2日 9:00-10:00 ')).periods, isEmpty);
      expect(ReserveOrder.fromJson(order([])).periodText, '');
    });

    test('读不懂时不抛，把能读到的文字拼起来显示', () {
      final o = ReserveOrder.fromJson(order({
        ' 2026-12-05\r\n': {'sub_name': '', 'date': '2026-12-05', 'text': '晚上\r\n'},
      }));
      expect(o.periods, isEmpty);
      expect(o.periodText, '2026-12-05 晚上');
      final slot = ReserveOrder.fromJson(order({
        '2026-12-05': {'date': '2026-12-05', 'text': ['21点到22点\r\n']},
      }));
      expect(slot.periods, isEmpty);
      expect(slot.periodText, '2026-12-05 21点到22点');
      expect(ReserveOrder.fromJson(order(5)).periodText, '5');
    });
  });
}
