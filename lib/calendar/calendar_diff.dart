/// 这一次同步要对日历做什么：按键比对算出的新增、修改、删除。
///
/// 比的是三样：这次算出来该有的（[PlannedEvent]），上次写进去的记录（键 → 日历里
/// 的日程编号与内容摘要），以及日历里此刻实际有的日程编号。只看本地记录不够：清了
/// App 数据、重装以后记录没了，日历却还在；用户也可能在日历应用里删过几条。
library;

import 'calendar_plan.dart';

/// 写进日历的一条日程的记录。
class SyncedEvent {
  const SyncedEvent({required this.eventId, required this.fingerprint});

  final String eventId;
  final String fingerprint;

  Map<String, String> toJson() => {'id': eventId, 'fp': fingerprint};

  factory SyncedEvent.fromJson(Object? json) {
    if (json is Map && json['id'] is String && json['fp'] is String) {
      return SyncedEvent(eventId: json['id'] as String, fingerprint: json['fp'] as String);
    }
    throw FormatException('日历同步记录里有一条是「$json」');
  }
}

class CalendarChanges {
  const CalendarChanges({
    required this.creates,
    required this.updates,
    required this.deletes,
    required this.forgets,
  });

  /// 日历里还没有的。
  final List<PlannedEvent> creates;

  /// 日历里有、内容变了的。
  final List<({String eventId, PlannedEvent event})> updates;

  /// 要从日历里删掉的日程编号：不再该有的，以及记录里认不出的。
  final List<String> deletes;

  /// 记录里要去掉的键：不再该有的那些，无论日历里还在不在。
  final List<String> forgets;

  bool get isEmpty => creates.isEmpty && updates.isEmpty && deletes.isEmpty && forgets.isEmpty;
}

/// 算出 [scope] 这一类要做的改动。
///
/// [planned] 是这一类此刻该有的全部日程。[keep] 是这次读不懂、不敢动的键：日历里
/// 已有的照旧留着，不当成「不再该有」删掉。[records] 是所有类的记录，[onDevice] 是
/// App 那个日历里此刻全部日程的编号。
///
/// 日历里有、哪一类记录都没提到的日程一并删掉：那是上次写到一半没记下来的，或者
/// 记录丢了以后留下的，留着就是重复。
CalendarChanges diffCalendar({
  required CalendarScope scope,
  required List<PlannedEvent> planned,
  Set<String> keep = const {},
  required Map<String, SyncedEvent> records,
  required Set<String> onDevice,
}) {
  final wanted = <String, PlannedEvent>{};
  for (final event in planned) {
    if (!event.key.startsWith(scope.prefix)) {
      throw ArgumentError('${event.key} 不是${scope.name}的键');
    }
    if (wanted.containsKey(event.key)) {
      throw StateError('同一次同步里 ${event.key} 出现了两次');
    }
    wanted[event.key] = event;
  }

  final creates = <PlannedEvent>[];
  final updates = <({String eventId, PlannedEvent event})>[];
  final deletes = <String>{};
  final forgets = <String>[];

  for (final event in wanted.values) {
    final record = records[event.key];
    if (record == null || !onDevice.contains(record.eventId)) {
      creates.add(event);
    } else if (record.fingerprint != event.fingerprint) {
      updates.add((eventId: record.eventId, event: event));
    }
  }

  // 本类记录里不再该有的。
  final stillReferenced = <String>{};
  records.forEach((key, record) {
    final gone = key.startsWith(scope.prefix) && !wanted.containsKey(key) && !keep.contains(key);
    if (gone) {
      forgets.add(key);
      if (onDevice.contains(record.eventId)) deletes.add(record.eventId);
    } else {
      stillReferenced.add(record.eventId);
    }
  });

  // 日历里没有任何记录认领的。
  for (final id in onDevice) {
    if (!stillReferenced.contains(id)) deletes.add(id);
  }

  return CalendarChanges(creates: creates, updates: updates, deletes: deletes.toList(), forgets: forgets);
}
