/// 「App 取到数据时」比出事件、记下读数。与提醒一样旁观（见 reminders/reminder_observer.dart）：
/// 只在别处已经取到时才动，不为它多发请求。后台刷新为了事件多取的那几样见
/// background/refresh.dart 的 `_eventSources`。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agenda/book.dart';
import '../capabilities/campus/agenda.dart' show todoDrafts;
import '../capabilities/campus/common.dart' show hm, ymd;
import '../courses/obe_match.dart';
import '../plugins/homework.dart' show coursewareEvent, homeworkDue, homeworkEvent;
import '../state/booking.dart';
import '../state/grade_watch.dart';
import '../state/hall.dart';
import '../state/obe.dart';
import '../state/portal.dart';
import '../state/repair.dart';
import '../state/sample_scope.dart';
import '../state/smartcard.dart';
import '../state/sources.dart';
import '../systems/booking/booking.dart';
import '../systems/hall/hall.dart';
import '../systems/portal/notice.dart';
import '../systems/repair/repair.dart';
import '../systems/smartcard/smartcard.dart';
import 'event_log.dart';

/// 一条流水记成事件的样子。金额单位分，支出为负。
EventDraft tradeDraft(Trade t) => (
      key: '${t.at.toIso8601String()}|${t.merchant}|${t.amount}|${t.terminal}',
      at: t.at,
      data: {'merchant': t.merchant, 'kind': t.kind, 'amount': t.amount},
    );

/// 一条通知记成事件的样子。
EventDraft noticeDraft(Notice n) => (
      key: '${n.id}',
      at: n.publishedAt,
      data: {'noticeId': n.id, 'title': n.title, 'org': n.org},
    );

/// 状态类各自的样子。key 用学校系统给的编号；state 是比较用的，data.status 是给人看的。
StateDraft gradeDraft(GradeRecord g) =>
    (key: g.watchKey, state: g.watchContent, data: {'term': g.term, 'course': g.course, 'attempt': g.attempt, 'score': g.score});

StateDraft bookingDraft(Reservation r) => (
      key: '${r.site.system.id}|${r.id}',
      state: '${r.status}',
      data: {'bookingId': r.id, 'room': r.roomName, 'date': ymd(r.date), 'from': hm(r.from), 'to': hm(r.to), 'status': r.statusText},
    );

StateDraft applicationDraft(HallApplication a) => (
      key: a.watchKey,
      state: a.watchContent,
      data: {'applicationId': a.instId, 'name': a.name, 'status': a.statusText, 'node': a.node},
    );

StateDraft repairDraft(RepairTicket t) => (
      key: t.watchKey,
      state: t.watchContent,
      data: {'ticketId': t.processId, 'repairKind': t.kind.name, 'formNo': t.formNo, 'status': t.state.name},
    );

/// 一门课的作业：新布置的、改了截止的算一件，was 是原来的截止。
List<StateDraft> homeworkDrafts(ObeMatched m) => [
      for (final h in m.content.homeworks)
        (
          key: '${m.content.course.id}|${h.id}',
          state: homeworkDue(h) ?? '',
          data: homeworkEvent(m.course, m.content.course.id, h),
        ),
    ];

/// 一门课的课件。平台没写上传时间的按发现的时刻。
List<EventDraft> coursewareDrafts(ObeMatched m, DateTime now) => [
      for (final f in m.content.documents)
        (
          key: '${m.content.course.id}|${f.id}',
          at: f.at ?? now,
          data: coursewareEvent((course: m.course, obeCourse: m.content.course.id, file: f)),
        ),
    ];

final class EventObserver extends ProviderObserver {
  const EventObserver(this.log, {required this.arrived, this.track});

  final EventLog log;

  /// 有新事件了（每类一次）：叫醒声明了 on 的应用、等这类事件的自动任务。
  final Future<void> Function(ProviderContainer container, Set<String> kinds) arrived;

  /// 同 ReminderObserver.track：后台收下每件活，等做完再结束。
  final void Function(Future<void>)? track;

  @override
  void didAddProvider(ProviderObserverContext context, Object? value) => _seen(context, value);

  @override
  void didUpdateProvider(ProviderObserverContext context, Object? previousValue, Object? newValue) =>
      previousValue is AsyncData<AgendaBook> && newValue is AsyncData<AgendaBook>
          ? _todos(context.container, previousValue.value, newValue.value)
          : _seen(context, newValue);

  /// 应用添加的待办，状态变了的。
  void _todos(ProviderContainer container, AgendaBook old, AgendaBook now) {
    final drafts = todoDrafts(old, now, DateTime.now());
    if (drafts.isEmpty) return;
    final done = Future.microtask(() async {
      if (container.read(sampleDataProvider)) return;
      if ((await log.add(EventKinds.todo, drafts, news: true)).isNotEmpty) await arrived(container, {EventKinds.todo});
    });
    track == null ? unawaited(done) : track!(done);
  }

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

    // 读数按取到的时刻记：盘上的快照带着当初的时刻，再看到一次也只记一个点。
    DateTime? fetched() => container.read(sourceLedgerProvider.notifier).fetchedAt(provider);

    Future<void> events(String kind, Iterable<EventDraft> drafts) async {
      if ((await log.add(kind, drafts)).isNotEmpty) await arrived(container, {kind});
    }

    Future<void> changes(String kind, Iterable<StateDraft> drafts) async {
      if ((await log.changes(kind, drafts)).isNotEmpty) await arrived(container, {kind});
    }

    if (provider == cardAccountProvider) {
      final account = value.value as CardAccount;
      later(() async {
        if (fetched() case final at?) await log.record(Readings.cardBalance, at, account.balance);
      });
    } else if (provider == dormPowerProvider) {
      final power = (value.value as DormPower).power;
      if (power == null) return;
      later(() async {
        if (fetched() case final at?) await log.record(Readings.dormPower, at, power.kwh);
      });
    } else if (provider.name == Sources.monthTrades.name && provider.argument is (DateTime, TradeKind) &&
        (provider.argument! as (DateTime, TradeKind)) == (thisMonth(), TradeKind.all)) {
      // 只看本月：翻看以前的月份时第一次取到的流水不是新发生的。
      final trades = value.value as List<Trade>;
      later(() => events(EventKinds.cardTrade, trades.map(tradeDraft)));
    } else if (provider == noticePreviewProvider) {
      final page = value.value as NoticePage;
      later(() => events(EventKinds.notice, page.items.map(noticeDraft)));
    } else if (provider == gradeRecordsProvider) {
      final grades = value.value as List<GradeRecord>;
      later(() => changes(EventKinds.grade, grades.map(gradeDraft)));
    } else if (provider == myReservationsProvider) {
      final reservations = value.value as List<Reservation>;
      later(() => changes(EventKinds.booking, reservations.map(bookingDraft)));
    } else if (provider == hallApplicationsProvider) {
      final applications = value.value as List<HallApplication>;
      later(() => changes(EventKinds.application, applications.map(applicationDraft)));
    } else if (provider == repairTicketsProvider) {
      final tickets = value.value as List<RepairTicket>;
      later(() => changes(EventKinds.repair, tickets.map(repairDraft)));
    } else if (provider == obeMatchedProvider) {
      if (value.isLoading) return;
      final matched = value.value as List<ObeMatched>;
      later(() async {
        // 课表还没读出来时，课先按平台上的名字算，读出来以后会再来一次。
        if (container.read(storedTermProvider).isLoading) return;
        for (final m in matched) {
          final course = m.content.course.id;
          if ((await log.changes(EventKinds.homework, homeworkDrafts(m), group: course)).isNotEmpty) {
            await arrived(container, {EventKinds.homework});
          }
          if ((await log.add(EventKinds.courseware, coursewareDrafts(m, log.now), group: course)).isNotEmpty) {
            await arrived(container, {EventKinds.courseware});
          }
        }
      });
    }
  }
}
