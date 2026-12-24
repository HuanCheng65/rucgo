/// 事件与读数（见 events/event_log.dart）。应用按游标读事件：没给 after 时只回 latest，
/// 存成游标，以后读编号更大的。筛选在这里做，应用拿不到不满足条件的记录。
library;

import '../../events/event_log.dart';
import '../campus/common.dart' show local;
import '../capability.dart';

List<Capability> eventCapabilities(EventLog log) => [
      _events(log, 'card.trades.events', EventKinds.cardTrade, 'card:read',
          '新的校园卡流水：{events: [{id, at, foundAt, merchant, kind, amount}], latest}。amount 单位分，支出为负。'),
      _events(log, 'notices.events', EventKinds.notice, 'notices:read',
          '新的门户通知：{events: [{id, at, foundAt, noticeId, title, org}], latest}。noticeId 是通知自己的编号（notices.get 用）。'),
      _events(log, 'academic.grades.events', EventKinds.grade, 'academic:read',
          '新出的成绩、改了的成绩：{events: [{id, at, foundAt, term, course, attempt, score, was}], latest}。'
          'was 是改之前的成绩，新出的为 null。本科成绩只在打开 App 取到时比得出（后台取不到）。'),
      _events(log, 'space.bookings.events', EventKinds.booking, 'spaces:read',
          '图书馆、教室等预约的状态变化：{events: [{id, at, foundAt, bookingId, room, date, from, to, status, was}], latest}。'
          'status、was 是学校给的状态原文，新出现的预约 was 为 null。'),
      _events(log, 'hall.applications.events', EventKinds.application, 'hall:read',
          '办事大厅申请的进展：{events: [{id, at, foundAt, applicationId, name, status, node, was}], latest}。'
          'status、was 是学校给的状态原文，新出现的申请 was 为 null。'),
      _events(log, 'repair.tickets.events', EventKinds.repair, 'repair:read',
          '报修的进展：{events: [{id, at, foundAt, ticketId, repairKind, formNo, status, was}], latest}。'
          'status、was 是 processing/done/returned/canceled，新出现的 was 为 null。'),
      _events(log, 'courses.homework.events', EventKinds.homework, 'todos:read',
          '课程平台上新布置的作业、改了的截止：{events: [{id, at, foundAt, homeworkId, title, course, courseId, due, was}], latest}。'
          'was 是原来的截止（原来没有截止是空的），新布置的为 null。用户自己添加的材料不在这里。'),
      _events(log, 'courses.files.events', EventKinds.courseware, 'academic:read',
          '课程平台上的新课件：{events: [{id, at, foundAt, fileId, name, course, courseId}], latest}。at 是上传时间。'),
      _history(log, 'card.balance.history', Readings.cardBalance, '校园卡余额的读数：[{at, value}]，单位分。'),
      _history(log, 'card.power.history', Readings.dormPower, '宿舍剩余电量的读数：[{at, value}]，单位度。'),
    ];

const _common = '参数 after（游标，上次的 latest；不给只回 latest，从现在起读）、filter（每个字段一个条件：值、'
    '{contains: 词或词的列表}、{min, max}）、limit（默认 100，最多 200）。每次 App 取到数据时比出来，'
    '后台约每两小时一次。';

Capability _events(EventLog log, String name, String kind, String scope, String what) => Capability(
      name: name,
      version: 1,
      consequence: Consequence.read,
      scope: scope,
      description: '$what$_common',
      run: (caller, a) async {
        final filter = a.maybe<Map<String, Object?>>('filter');
        final limit = (a.maybe<num>('limit') ?? 100).toInt().clamp(1, 200);
        try {
          final r = await log.after(kind, a.maybe<num>('after')?.toInt(), filter: filter, limit: limit);
          return {
            'events': [
              for (final e in r.events) {'id': e.id, 'at': local(e.at), 'foundAt': local(e.foundAt), ...e.data},
            ],
            'latest': r.latest,
          };
        } on FormatException catch (e) {
          throw CapabilityError(CapabilityError.invalid, e.message);
        }
      },
    );

Capability _history(EventLog log, String name, String reading, String what) => Capability(
      name: name,
      version: 1,
      consequence: Consequence.read,
      scope: 'card:read',
      description: '$what参数 days（看最近几天，默认 30，最多 180）。每次 App 取到数据时记一个点（后台约每两小时一次），'
          '只有一个时刻一个数，相邻两点之间的变化要自己算。',
      run: (caller, a) async {
        final days = (a.maybe<num>('days') ?? 30).toInt().clamp(1, 180);
        final points = await log.history(reading, since: log.now.subtract(Duration(days: days)));
        return [
          for (final p in points) {'at': local(p.at), 'value': p.value},
        ];
      },
    );
