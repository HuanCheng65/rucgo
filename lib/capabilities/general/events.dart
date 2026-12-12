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
        final points = await log.history(reading, since: DateTime.now().subtract(Duration(days: days)));
        return [
          for (final p in points) {'at': local(p.at), 'value': p.value},
        ];
      },
    );
