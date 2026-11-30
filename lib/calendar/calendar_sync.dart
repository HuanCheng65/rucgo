/// 把算好的日程写进系统日历里 App 自己的那个日历。
///
/// 只写一个专用日历（「RUCGo 课表」）：用户别的日历一条都不碰，关掉同步时整个删掉。
/// 每次同步按类（课表、考试）做差量，见 [diffCalendar]；记录（键 → 日程编号与内容
/// 摘要）存在设置里。
///
/// 与提醒的排程器一样放在 ProviderScope 之外：换身份时界面整个重建，删掉上一个人
/// 的日历这件事由换身份那一步直接调用。
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/l10n.dart';
import 'calendar_diff.dart';
import 'calendar_plan.dart';
import 'calendar_port.dart';

abstract final class CalendarKeys {
  /// 总开关，默认关。
  static const on = 'calendar.on';

  /// 两类各自的开关，默认开（总开关打开以后）。
  static String scope(CalendarScope scope) => 'calendar.${scope.name}';

  /// App 那个日历在系统里的编号。
  static const calendarId = 'calendar.id';

  /// 写进去的每条日程：键 → 编号与内容摘要，一份 JSON。
  static const records = 'calendar.records';

  /// 上次全部写完的时刻。
  static const lastSync = 'calendar.lastSync';

  static final all = {
    on,
    for (final s in CalendarScope.values) scope(s),
    calendarId,
    records,
    lastSync,
  };
}

/// 同步时发现没有日历权限了（用户在系统设置里收回）。不弹窗追问，交给设置页说。
class CalendarAccessDenied implements Exception {
  const CalendarAccessDenied();

  @override
  String toString() => 'CalendarAccessDenied';
}

class CalendarSync {
  CalendarSync({required this.port, required this.prefs});

  final CalendarPort port;
  final SharedPreferencesWithCache prefs;

  /// 写日历一次只做一件：两类同步挨得很近、或者同步时正好关掉开关，前一件的
  /// 「读出现有、改、记下」做完才轮到后一件，不会交错出重复的日程。
  Future<void> _queue = Future.value();

  Future<T> _serial<T>(Future<T> Function() job) {
    final next = _queue.then((_) => job());
    // 队列里只留「做完了」：一次失败不该让之后的全都跟着失败。失败本身由返回的
    // next 交给调用方。
    _queue = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  bool get on => prefs.getBool(CalendarKeys.on) ?? false;

  bool scopeOn(CalendarScope scope) => prefs.getBool(CalendarKeys.scope(scope)) ?? true;

  DateTime? get lastSync => switch (prefs.getString(CalendarKeys.lastSync)) {
        null => null,
        final text => DateTime.tryParse(text) ?? (throw FormatException('存的上次同步时刻是「$text」')),
      };

  Future<void> setOn(bool on) => prefs.setBool(CalendarKeys.on, on);

  Future<void> setScopeOn(CalendarScope scope, bool on) => prefs.setBool(CalendarKeys.scope(scope), on);

  Future<void> markSynced(DateTime at) => prefs.setString(CalendarKeys.lastSync, at.toIso8601String());

  Map<String, SyncedEvent> _records() {
    final text = prefs.getString(CalendarKeys.records);
    if (text == null) return {};
    final json = jsonDecode(text);
    if (json is! Map) throw FormatException('日历同步记录不是对象：$text');
    return {for (final MapEntry(:key, :value) in json.entries) key as String: SyncedEvent.fromJson(value)};
  }

  Future<void> _saveRecords(Map<String, SyncedEvent> records) => prefs.setString(
      CalendarKeys.records, jsonEncode({for (final e in records.entries) e.key: e.value.toJson()}));

  /// 各语言下这个日历的名字。语言换过以后，旧名字的那个也要认得出来。
  static Set<String> get _names => {for (final l in L10n.supportedLocales) lookupL10n(l).calendarName};

  /// 让 [scope] 这一类在日历里正好是 [planned]。[keep] 里的键这次不动。
  ///
  /// 没有日历权限抛 [CalendarAccessDenied]；日历不在了（用户删掉、换了手机数据）
  /// 就新建一个再写。
  Future<void> apply(
    CalendarScope scope,
    List<PlannedEvent> planned, {
    Set<String> keep = const {},
    required L10n l10n,
  }) =>
      _serial(() async {
        // 排在关掉开关之后的那次同步不能把日历又建回来。
        if (!on) return;
        if (await port.access() != CalendarAccess.granted) throw const CalendarAccessDenied();
        final calendarId = await _ensureCalendar(l10n);
        final records = _records();
        final changes = diffCalendar(
          scope: scope,
          planned: planned,
          keep: keep,
          records: records,
          onDevice: await port.eventIds(calendarId),
        );
        if (changes.isEmpty) return;

        // 先删再加：中途失败时宁可少几条（下次补上），不要多出重复的。
        for (final id in changes.deletes) {
          await port.deleteEvent(id);
        }
        for (final key in changes.forgets) {
          records.remove(key);
        }
        for (final (:eventId, :event) in changes.updates) {
          await port.updateEvent(eventId, event);
          records[event.key] = SyncedEvent(eventId: eventId, fingerprint: event.fingerprint);
        }
        // 每加一条就记一次太慢（几百条课），攒着一起记。中途失败的话，已经加进去
        // 而没记下的那些下次被当成认不出的日程删掉重加，不会重复。
        try {
          for (final event in changes.creates) {
            final id = await port.createEvent(calendarId, event);
            records[event.key] = SyncedEvent(eventId: id, fingerprint: event.fingerprint);
          }
        } finally {
          await _saveRecords(records);
        }
      });

  Future<String> _ensureCalendar(L10n l10n) async {
    final stored = prefs.getString(CalendarKeys.calendarId);
    final found = await port.findCalendar(id: stored, names: _names);
    if (found != null) {
      if (found != stored) await prefs.setString(CalendarKeys.calendarId, found);
      return found;
    }
    final created = await port.createCalendar(l10n.calendarName);
    await prefs.setString(CalendarKeys.calendarId, created);
    // 新日历是空的，旧记录指向的日程都不在了。
    await prefs.remove(CalendarKeys.records);
    return created;
  }

  /// 整个日历删掉，记录清空。关掉同步、换身份、退出时用。开关本身不动。
  ///
  /// 没有权限时删不了，也就不删：日历留在系统里，用户在系统设置里收回了权限，
  /// 那是他们自己的选择；记录照样清掉，下次有权限时按名字找到它、重新对一遍。
  Future<void> removeCalendar() => _serial(() async {
        if (await port.access() == CalendarAccess.granted) {
          final found = await port.findCalendar(id: prefs.getString(CalendarKeys.calendarId), names: _names);
          if (found != null) await port.deleteCalendar(found);
        }
        await prefs.remove(CalendarKeys.calendarId);
        await prefs.remove(CalendarKeys.records);
        await prefs.remove(CalendarKeys.lastSync);
      });

  /// 同步用的语言：设置里选的，没选就跟系统。与界面的取法一致。
  static L10n l10nFor(Locale? chosen) {
    final wanted = chosen ?? WidgetsBinding.instance.platformDispatcher.locale;
    final supported = L10n.supportedLocales.where((l) => l.languageCode == wanted.languageCode).firstOrNull;
    return lookupL10n(supported ?? L10n.supportedLocales.first);
  }
}
