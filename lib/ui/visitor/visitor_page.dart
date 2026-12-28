import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/campus_actions.dart';
import '../../state/visitor.dart';
import '../../systems/visitor/visitor.dart';
import '../async_view.dart';
import '../booking/change_parts.dart';
import '../failure.dart';
import '../school_action.dart';
import '../format.dart';
import 'visitor_form_page.dart';

/// 访客预约：自己发起的预约，即将来访的在前；底部一个「预约访客」。
///
/// 人大通还有审批、大型活动，那是被访人与单位的事，这里只做自己约人进校。
class VisitorPage extends ConsumerWidget {
  const VisitorPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final now = DateTime.now();
    // 打开过这一页的人，「今天」页才去看今天有没有访客。
    ref.listen(visitorBookingsProvider, (_, next) {
      if (next is AsyncData) unawaited(rememberVisitorUsed(ref));
    });

    Widget label(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.l, pageInset, Gap.m - 2),
          child: Text(text, style: t.label),
        );

    // 一段：小标题与各行。取消了一条，它从「即将来访」收起、在「以往」展开。
    List<Widget> group(String name, List<VisitorBooking> list) {
      final keys = distinctKeys(list.map((b) => (name, b.orderId)));
      return [
        if (list.isNotEmpty) KeyedSubtree(key: ValueKey(name), child: label(name)),
        for (final (i, b) in list.indexed)
          RucGroupedItem(
            key: keys[i],
            first: i == 0,
            last: i == list.length - 1,
            child: PluginWrap.item(
              point: visitorItem,
              rowInset: Gap.l,
              data: b,
              onOpen: () => _BookingSheet.open(context, b),
              builder: (_, item) => _BookingRow(item: item, booking: b, onTap: () => _BookingSheet.open(context, b)),
            ),
          ),
      ];
    }

    return Scaffold(
      body: RucPage(
        title: l10n.visitorTitle,
        onRefresh: () async {
          ref.invalidate(visitorBookingsProvider);
          await ref.read(visitorBookingsProvider.future);
        },
        bottomBar: Padding(
          padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, Gap.l),
          child: RucButton(
            label: l10n.visitorNew,
            primary: true,
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute<void>(builder: (_) => const VisitorFormPage())),
          ),
        ),
        children: [
          RucAsync(
            value: ref.watch(visitorBookingsProvider),
            onRetry: () => ref.invalidate(visitorBookingsProvider),
            data: (all) {
              final upcoming = [
                for (final b in all)
                  if (b.status.upcoming && b.end.isAfter(now)) b,
              ]..sort((a, b) => a.start.compareTo(b.start));
              final past = [for (final b in all) if (!upcoming.contains(b)) b];
              return RucSwitcher(
                child: all.isEmpty
                    ? RucMessage(text: l10n.visitorEmpty)
                    : RucColumnChanges(
                        children: [
                          ...group(l10n.visitorUpcoming, upcoming),
                          ...group(l10n.visitorPast, past),
                        ],
                      ),
              );
            },
          ),
        ],
      ),
    );
  }
}

String visitorStatusText(L10n l10n, VisitorStatus s) => switch (s) {
      VisitorStatus.pending => l10n.visitorStatusPending,
      VisitorStatus.valid => l10n.visitorStatusValid,
      VisitorStatus.late => l10n.visitorStatusLate,
      VisitorStatus.expired => l10n.visitorStatusExpired,
      VisitorStatus.returned => l10n.visitorStatusReturned,
      VisitorStatus.autoSignedOut => l10n.visitorStatusAutoSignedOut,
      VisitorStatus.signedOut => l10n.visitorStatusSignedOut,
      VisitorStatus.overdue => l10n.visitorStatusOverdue,
      VisitorStatus.arrived => l10n.visitorStatusArrived,
      VisitorStatus.reviewExpired => l10n.visitorStatusReviewExpired,
      VisitorStatus.reviewReturned => l10n.visitorStatusReviewReturned,
      VisitorStatus.inviting => l10n.visitorStatusInviting,
      VisitorStatus.inviteExpired => l10n.visitorStatusInviteExpired,
    };

/// 状态的颜色：正常绿、待审批橙，其余中性灰。颜色之外还有文字，不只靠颜色。
Color? _statusTone(RucColors c, VisitorStatus s) => switch (s) {
      VisitorStatus.valid || VisitorStatus.arrived => c.positive,
      VisitorStatus.pending || VisitorStatus.late => c.warning,
      _ => null,
    };

class _BookingRow extends StatelessWidget {
  const _BookingRow({required this.item, required this.booking, required this.onTap});

  final PluginItem<VisitorBooking> item;
  final VisitorBooking booking;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final b = booking;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            SizedBox(
              width: 48,
              child: Column(
                children: [
                  Text('${b.start.day}', style: t.figureM),
                  Text(DateFormat.E(l10n.localeName).format(b.start), style: t.cellMeta, maxLines: 1),
                ],
              ),
            ),
            const SizedBox(width: Gap.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  item.withAfterTitle(
                    Text(
                      item.text('name', b.name),
                      style: item.title(t.rowTitle),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [if (b.campus.isNotEmpty) b.campus, item.text('purpose', b.purpose)].join(' · '),
                    style: t.rowMeta.copyWith(color: c.textSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  item.belowInfo(),
                ],
              ),
            ),
            const SizedBox(width: Gap.s),
            RucStatusTag(label: visitorStatusText(l10n, b.status), tone: _statusTone(c, b.status)),
          ],
        ),
      ),
    );
  }
}

/// 一条预约的详情；还会来的可以取消。
class _BookingSheet extends ConsumerStatefulWidget {
  const _BookingSheet({required this.booking});

  final VisitorBooking booking;

  static Future<void> open(BuildContext context, VisitorBooking booking) => showRucSheet<void>(
        context: context,
        builder: (_) => _BookingSheet(booking: booking),
      );

  @override
  ConsumerState<_BookingSheet> createState() => _BookingSheetState();
}

class _BookingSheetState extends ConsumerState<_BookingSheet> {
  bool _cancelling = false;

  Future<void> _cancel() async {
    final l10n = L10n.of(context);
    final b = widget.booking;
    final ok = await showRucConfirm(
      context,
      title: l10n.visitorCancel,
      body: l10n.visitorCancelBody(b.name, formatDate(l10n, b.start)),
      confirm: l10n.visitorCancel,
      dismiss: l10n.visitorKeep,
      destructive: true,
    );
    if (ok && mounted) await _send();
  }

  Future<void> _send() async {
    final l10n = L10n.of(context);
    final b = widget.booking;
    setState(() => _cancelling = true);
    final result = await guardSignedIn(context, ref, () => ref.read(campusActionsProvider).cancelVisitor(b));
    if (!mounted) return;
    setState(() => _cancelling = false);
    switch (result) {
      case AsyncData():
        final messenger = ScaffoldMessenger.of(context);
        Navigator.of(context).pop();
        messenger.showRucSnackBar(l10n.visitorCancelled);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error):
        await showRucNotice(context,
            title: l10n.visitorCancelFailed, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final b = widget.booking;
    String clock(DateTime at) => DateFormat.Hm().format(at);
    final rows = [
      (l10n.visitorStatus, visitorStatusText(l10n, b.status)),
      (l10n.visitorDate, formatDate(l10n, b.start)),
      (l10n.visitorTime, '${clock(b.start)}–${clock(b.end)}'),
      if (b.campus.isNotEmpty) (l10n.visitorCampus, b.campus),
      if (b.gates.isNotEmpty) (l10n.visitorGates, b.gates),
      (l10n.visitorPurpose, b.purpose),
      if (b.phone.isNotEmpty) (l10n.visitorPhone, b.phone),
    ];
    return RucSheetFrame(
      title: b.name,
      action: b.status.upcoming && b.end.isAfter(DateTime.now())
          ? RucButton(
              label: l10n.visitorCancel,
              muted: true,
              busy: _cancelling,
              onPressed: _cancel,
            )
          : RucButton(
              label: l10n.visitorAgain,
              muted: true,
              onPressed: () {
                final navigator = Navigator.of(context);
                navigator.pop();
                navigator.push(MaterialPageRoute<void>(builder: (_) => VisitorFormPage(again: b)));
              },
            ),
      children: [
        RucSheetGroup(children: [
          for (final (k, v) in rows) RucSheetOption(label: k, value: v),
        ]),
        PluginSlot(point: visitorDetail, data: b),
      ],
    );
  }
}
