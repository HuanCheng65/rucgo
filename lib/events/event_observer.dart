/// 「App 取到数据时」比出事件、记下读数。与提醒一样旁观（见 reminders/reminder_observer.dart）：
/// 只在别处已经取到时才动，不为它多发请求。后台刷新为了事件多取的那几样见
/// background/refresh.dart 的 `_eventSources`。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/portal.dart';
import '../state/smartcard.dart';
import '../state/sources.dart';
import '../systems/portal/notice.dart';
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
      _seen(context, newValue);

  void _seen(ProviderObserverContext context, Object? value) {
    if (value is! AsyncData) return;
    final provider = context.provider;
    final container = context.container;
    void later(Future<void> Function() job) {
      final done = Future.microtask(job);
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
    }
  }
}
