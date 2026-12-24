/// 桌面小组件的数据：App（前台或后台）取到日程、余额、电量、预约时写成一份快照，
/// 原生侧的 Glance 小组件只读这份快照来画，自己不联网。
///
/// 快照写的是**绝对时刻**：小组件不能每分钟重绘，写「10 分钟后」很快就是错的。「下一
/// 节」该是哪节由小组件按此刻从快照里挑，到每节课的上下课时刻由系统闹钟叫它重画
/// （[HomeWidget.scheduleWidgetUpdates]）。
///
/// 每块数据各存一个键、各带取到的时刻：校园卡取到了、日程没取到，各自照实显示新旧。
/// 存储与原生侧共用：home_widget 的 SharedPreferences（`HomeWidgetPreferences`）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:home_widget/home_widget.dart';

import '../agenda/agenda.dart';
import '../agenda/repeat.dart' show addDays, dateOf;
import '../agenda/school.dart';
import '../design/tokens.dart';
import '../reminders/reminder_plan.dart' show ReminderTarget, scheduleClassCategory;
import '../state/academic.dart';
import '../state/agenda.dart';
import '../state/booking.dart';
import '../state/portal.dart';
import '../state/reminders.dart';
import '../state/sample_scope.dart';
import '../state/smartcard.dart';
import '../systems/booking/booking.dart';
import '../systems/portal/schedule.dart';
import '../systems/smartcard/smartcard.dart';
import '../state/plugged.dart';
import '../systems/undergraduate/exams.dart';

/// 原生侧四种小组件的接收器，见 android/app/src/main/kotlin/.../widget/。
enum HomeWidgetKind {
  classes('ClassesWidgetReceiver'),
  card('CardWidgetReceiver'),
  reservations('ReservationsWidgetReceiver'),
  quick('QuickWidgetReceiver');

  const HomeWidgetKind(this._receiver);

  final String _receiver;

  String get qualifiedAndroidName => 'me.starrydream.rucgo.widget.$_receiver';
}

/// 快照里的键。原生侧按同样的名字读，改了要两边一起改。
abstract final class SnapshotKeys {
  static const classes = 'snapshot.classes';
  static const events = 'snapshot.events';
  static const exams = 'snapshot.exams';
  static const card = 'snapshot.card';
  static const power = 'snapshot.power';
  static const reservations = 'snapshot.reservations';

  /// 登录失效、要二次验证时记下的时刻；又取到数据就删掉。
  static const signIn = 'snapshot.signIn';

  /// 小组件上的字用哪种语言：设置里选的语言代码，跟随系统时不存。
  static const locale = 'snapshot.locale';

  static const all = [classes, events, exams, card, power, reservations, signIn, locale];
}

int _ms(DateTime t) => t.millisecondsSinceEpoch;

int _argb(Color c) => c.toARGB32();

/// 日程里的课，今天到下周日。[courseNames] 是班级名到课程名与色板序号，查不到就照
/// 日程里写的班级名、用第一档颜色。
Map<String, Object?> classesSnapshot(
  List<ScheduleDay> days,
  Map<String, ({String course, int tint})> courseNames,
  DateTime now,
) {
  final sorted = [...days]..sort((a, b) => a.day.compareTo(b.day));
  return {
    'at': _ms(now),
    'days': [
      for (final d in sorted)
        {
          'day': _ms(d.day),
          'events': [
            for (final e in d.events)
              if (e.categoryId == scheduleClassCategory && !e.allDay)
                {
                  'from': _ms(e.from),
                  'to': _ms(e.to),
                  'title': courseNames[e.title]?.course ?? e.title,
                  'place': e.location,
                  'tint': _tint(courseNames[e.title]?.tint ?? 0),
                },
          ],
        },
    ],
  };
}

Map<String, int> _tint(int slot) {
  final light = CoursePalette.light[slot];
  final dark = CoursePalette.dark[slot];
  return {
    'light': _argb(light.surface),
    'onLight': _argb(light.text),
    'dark': _argb(dark.surface),
    'onDark': _argb(dark.text),
  };
}

/// 自己添加的日程，或者考试：从 [now] 起还没结束的。样子由原生侧按是哪个键决定。
Map<String, Object?> eventsSnapshot(List<AgendaEvent> events, DateTime now) => {
      'at': _ms(now),
      'items': [
        for (final e in events)
          if (e.end.isAfter(now))
            {
              'from': _ms(e.start),
              'to': _ms(e.end),
              'title': e.title,
              'place': e.place ?? '',
              'allDay': e.allDay,
              'endKnown': e.endKnown,
            },
      ],
    };

/// 余额（分）与提醒阈值（分，关了提醒是 null）。
Map<String, Object?> cardSnapshot(CardAccount account, int? below, DateTime now) =>
    {'at': _ms(now), 'balance': account.balance, 'below': below};

/// 电量（度）与提醒阈值。没绑宿舍时 `bound` 为 false，小组件上那一格写「未绑定宿舍」。
Map<String, Object?> powerSnapshot(DormPower power, double? below, DateTime now) => {
      'at': _ms(now),
      'bound': power.dorm != null,
      'kwh': power.power?.kwh,
      'below': below,
    };

/// 还有效、还没结束的预约，早的在前。
Map<String, Object?> reservationsSnapshot(List<Reservation> records, DateTime now) {
  final upcoming = [
    for (final r in records)
      if (r.active && r.date.add(r.to).isAfter(now)) r,
  ]..sort((a, b) => a.date.add(a.from).compareTo(b.date.add(b.from)));
  return {
    'at': _ms(now),
    'items': [
      for (final r in upcoming)
        {'from': _ms(r.date.add(r.from)), 'to': _ms(r.date.add(r.to)), 'name': r.roomName},
    ],
  };
}

/// 小组件该在哪些时刻重画：每节课的上下课、每天零点（「今天」换成新的一天）。
List<DateTime> classesRedrawTimes(Map<String, Object?> snapshot) => [
      for (final d in snapshot['days']! as List)
        ...[
          DateTime.fromMillisecondsSinceEpoch((d as Map)['day'] as int),
          for (final e in d['events'] as List) ...[
            DateTime.fromMillisecondsSinceEpoch((e as Map)['from'] as int),
            DateTime.fromMillisecondsSinceEpoch(e['to'] as int),
          ],
        ],
    ];

/// 自己添加的日程、考试、预约：每一项的起止。
List<DateTime> itemsRedrawTimes(Map<String, Object?> snapshot) => [
      for (final r in snapshot['items']! as List) ...[
        DateTime.fromMillisecondsSinceEpoch((r as Map)['from'] as int),
        DateTime.fromMillisecondsSinceEpoch(r['to'] as int),
      ],
    ];

/// 点开小组件时启动 App 的地址：`rucgo://open?to=<ReminderTarget 的编码>`，与提醒通知
/// 共用一套去向。地址由原生侧拼，见 Widgets.kt 的 `openApp`。
ReminderTarget widgetTarget(Uri uri) {
  final to = uri.queryParameters['to'];
  if (uri.scheme != 'rucgo' || uri.host != 'open' || to == null) {
    throw FormatException('认不出的小组件地址：$uri');
  }
  return ReminderTarget.decode(to);
}

/// 写快照、叫小组件重画。
abstract final class WidgetSnapshot {
  static Future<void> _put(String key, Map<String, Object?>? value) =>
      HomeWidget.saveWidgetData<String>(key, value == null ? null : jsonEncode(value));

  static Future<void> _redraw(Iterable<HomeWidgetKind> kinds) async {
    for (final kind in kinds) {
      await HomeWidget.updateWidget(qualifiedAndroidName: kind.qualifiedAndroidName);
    }
  }

  /// 小组件过了多久写「更新于」，与原生侧 `STALE_AFTER_MS` 相同。
  static const staleAfter = Duration(hours: 3);

  /// 上一次是否记下了「需要登录」：登录恢复时才需要顺带重绘其余几种小组件，平时只
  /// 重绘数据变动的那一种，避免冷启动 4 个源各触发全部 4 种小组件重绘（16 次）。
  static bool _signInMarked = true;

  /// 「日程」小组件拼这几个键来画，任一个变了都要按全部几份重新登记重画的时刻：登记一次
  /// 就换掉上一次的。
  static const _schedule = [
    SnapshotKeys.classes,
    SnapshotKeys.events,
    SnapshotKeys.exams,
    SnapshotKeys.reservations,
  ];

  /// 几份挨着写时依次来，免得后登记的那次漏掉前一份。
  static Future<void> _tail = Future.value();

  static Future<void> _writeSchedule(String key, Map<String, Object?> value) {
    final done = _tail.then((_) async {
      final times = <DateTime>[];
      for (final k in _schedule) {
        final Map<String, Object?>? snapshot;
        if (k == key) {
          snapshot = value;
        } else {
          final stored = await HomeWidget.getWidgetData<String>(k);
          snapshot = stored == null ? null : jsonDecode(stored) as Map<String, Object?>;
        }
        if (snapshot == null) continue;
        times.addAll(k == SnapshotKeys.classes ? classesRedrawTimes(snapshot) : itemsRedrawTimes(snapshot));
      }
      await _write(key, value, HomeWidgetKind.classes, redrawAt: {...times}.toList()..sort());
    });
    _tail = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  static Future<void> _write(
    String key,
    Map<String, Object?> value,
    HomeWidgetKind kind, {
    List<DateTime> redrawAt = const [],
  }) async {
    await _put(key, value);
    // 取到了数据，登录就是好的。
    final clearedSignIn = _signInMarked;
    if (clearedSignIn) {
      await _put(SnapshotKeys.signIn, null);
      _signInMarked = false;
    }
    // 到了该写「更新于」的时候也要重画一次：后台停了（关了、被系统拦了）就没有人
    // 再来叫它，数据旧了小组件也看不出来。已经过去的时刻不再登记系统闹钟。
    final now = DateTime.now();
    final futureTimes = [
      for (final t in redrawAt)
        if (t.isAfter(now)) t,
      now.add(staleAfter + const Duration(minutes: 1)),
    ];
    await HomeWidget.scheduleWidgetUpdates(
        futureTimes,
        qualifiedAndroidName: kind.qualifiedAndroidName);
    await _redraw(clearedSignIn ? HomeWidgetKind.values : [kind]);
  }

  static Future<void> markSignInNeeded() async {
    _signInMarked = true;
    await _put(SnapshotKeys.signIn, {'at': _ms(DateTime.now())});
    await _redraw(HomeWidgetKind.values);
  }

  static Future<void> setLocale(String? code) async {
    await HomeWidget.saveWidgetData<String>(SnapshotKeys.locale, code);
    await _redraw(HomeWidgetKind.values);
  }

  /// 换身份、退出：上一个人的余额与课程不能留在桌面上。
  static Future<void> clear() async {
    for (final key in SnapshotKeys.all) {
      if (key == SnapshotKeys.locale) continue;
      await HomeWidget.saveWidgetData<String>(key, null);
    }
    for (final kind in HomeWidgetKind.values) {
      await HomeWidget.cancelScheduledWidgetUpdates(qualifiedAndroidName: kind.qualifiedAndroidName);
    }
    await _redraw(HomeWidgetKind.values);
  }
}

/// 取到日程、余额、电量、预约时写快照。与 ReminderObserver 一样只旁观，不自己取。
final class WidgetSnapshotObserver extends ProviderObserver {
  const WidgetSnapshotObserver({this.track});

  /// 见 ReminderObserver.track。
  final void Function(Future<void>)? track;

  @override
  void didAddProvider(ProviderObserverContext context, Object? value) => _seen(context, value);

  @override
  void didUpdateProvider(ProviderObserverContext context, Object? previousValue, Object? newValue) =>
      _seen(context, newValue);

  void _seen(ProviderObserverContext context, Object? value) {
    if (value is! AsyncData) return;
    final provider = context.provider;
    final container = context.container;
    void later(Future<void> Function() job) {
      final done = Future.microtask(() async {
        if (container.read(sampleDataProvider)) return;
        await job();
      });
      if (track case final track?) {
        track(done);
      } else {
        unawaited(done);
      }
    }

    final now = DateTime.now();
    if (provider == scheduleOutlookProvider) {
      final outlook = value.value as ScheduleOutlook;
      later(() async {
        final courses = await container.readSettled(scheduleCoursesProvider.future);
        final snapshot = classesSnapshot(outlook.days, courses, now);
        await WidgetSnapshot._writeSchedule(SnapshotKeys.classes, snapshot);
      });
    } else if (provider == storedAgendaProvider) {
      final agenda = value.value as StoredAgenda;
      final today = dateOf(now);
      later(() => WidgetSnapshot._writeSchedule(
          SnapshotKeys.events, eventsSnapshot(agenda.events(today, addDays(today, 14)), now)));
    } else if (provider == examsProvider) {
      final exams = examEvents(value.value as List<(ExamBatch, List<Exam>)>).events;
      later(() => WidgetSnapshot._writeSchedule(SnapshotKeys.exams, eventsSnapshot(exams, now)));
    } else if (provider == cardAccountProvider) {
      final account = value.value as CardAccount;
      later(() => WidgetSnapshot._write(
            SnapshotKeys.card,
            cardSnapshot(account, container.read(reminderThresholdsProvider).balance, now),
            HomeWidgetKind.card,
          ));
    } else if (provider == dormPowerProvider) {
      final power = value.value as DormPower;
      later(() => WidgetSnapshot._write(
            SnapshotKeys.power,
            powerSnapshot(power, container.read(reminderThresholdsProvider).power, now),
            HomeWidgetKind.card,
          ));
    } else if (provider == myReservationsProvider) {
      final snapshot = reservationsSnapshot(value.value as List<Reservation>, now);
      later(() async {
        await WidgetSnapshot._write(SnapshotKeys.reservations, snapshot, HomeWidgetKind.reservations,
            redrawAt: itemsRedrawTimes(snapshot));
        await WidgetSnapshot._writeSchedule(SnapshotKeys.reservations, snapshot);
      });
    }
  }
}
