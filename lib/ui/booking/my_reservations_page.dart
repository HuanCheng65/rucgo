import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/points.dart';
import '../../plugins/ui.dart';
import '../../state/booking.dart';
import '../../state/campus_actions.dart';
import '../../systems/booking/booking.dart';
import '../async_view.dart';
import '../failure.dart';
import '../school_action.dart';
import '../format.dart';
import 'booking_page.dart';
import 'change_parts.dart';
import 'room_timeline.dart';

/// 我的预约。
///
/// 与「约一间房」是同一件能力的两半，所以它就挂在预约页的标题栏上，而不是另开
/// 一个入口。能约就得能看见约了什么、能取消——只提供下单的界面是不负责任的。
class MyReservationsPage extends ConsumerStatefulWidget {
  const MyReservationsPage({super.key, this.fromBooking = false});

  /// 从预约页的标题栏进来的：「预约空间」退回去就是，不再叠一层。
  final bool fromBooking;

  @override
  ConsumerState<MyReservationsPage> createState() => _MyReservationsPageState();
}

class _MyReservationsPageState extends ConsumerState<MyReservationsPage> {
  /// 正在取消的那一条。按标识记而不是记一个布尔量：同时点两条时，转圈的应该只有
  /// 被点的那一条。
  String? _cancelling;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);

    return Scaffold(
      body: RucPage(
        title: l10n.bookingMine,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(myReservationsProvider),
            onRetry: () => ref.invalidate(myReservationsProvider),
            data: (records) {
              final keys = distinctKeys(records.map((r) => r.id));
              return RucSwitcher(
                child: records.isEmpty
                    ? RucMessage(text: l10n.bookingMineEmpty, actionLabel: l10n.bookingMineBook, onAction: _book)
                    : RucColumnChanges(
                        children: [
                          for (final (i, record) in records.indexed)
                            RucGroupedItem(
                              key: keys[i],
                              first: i == 0,
                              last: i == records.length - 1,
                              child: PluginWrap.item(
                                point: bookingItem,
                                rowInset: Gap.l + 2,
                                data: record,
                                builder: (_, item) => _Row(
                                  item: item,
                                  record: record,
                                  busy: _cancelling == record.id,
                                  onCancel: () => _confirmCancel(record),
                                ),
                              ),
                            ),
                        ],
                      ),
              );
            },
          ),
        ],
      ),
    );
  }

  void _book() {
    final navigator = Navigator.of(context);
    if (widget.fromBooking) return navigator.pop();
    navigator.push(MaterialPageRoute<void>(builder: (_) => AppPages.booking(const BookingPage())));
  }

  /// 取消前问一次。
  ///
  /// 取消是不可撤销的——退掉的时段立刻回到公共池子里，别人可以马上约走，点错了
  /// 就抢不回来。
  Future<void> _confirmCancel(Reservation record) async {
    final l10n = L10n.of(context);

    final ok = await showRucConfirm(
      context,
      title: l10n.bookingCancelTitle,
      body: l10n.bookingCancelBody(
        formatDate(l10n, record.date),
        '${clockText(record.from)}–${clockText(record.to)}',
        record.roomName,
      ),
      confirm: l10n.bookingCancelDo,
      dismiss: l10n.bookingCancelKeep,
      destructive: true,
    );

    if (ok && mounted) await _cancel(record);
  }

  Future<void> _cancel(Reservation record) async {
    final l10n = L10n.of(context);
    setState(() => _cancelling = record.id);
    final result = await guardSignedIn(context, ref, () => ref.read(campusActionsProvider).cancelReservation(record));
    if (!mounted) return;
    if (!result.hasValue) setState(() => _cancelling = null);

    switch (result) {
      case AsyncData():
        // 重取而不是就地改状态：取消之后服务端给的状态文字是什么，这里没见过，
        // 自己编一个「已取消」就是在替它说话。
        ScaffoldMessenger.of(context)
            .showRucSnackBar(l10n.bookingCancelled);
        // 新的清单到了再停下转圈：中间又冒出「取消预约」来，像没取消成。
        await AsyncValue.guard(() => ref.read(myReservationsProvider.future));
        if (mounted && _cancelling == record.id) setState(() => _cancelling = null);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error):
        await showRucNotice(context,
            title: l10n.bookingCancelFailedTitle, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }
}

/// 一条记录：房间、日期时段、状态，以及还能取消时的取消入口。
class _Row extends StatelessWidget {
  const _Row({
    required this.item,
    required this.record,
    required this.busy,
    required this.onCancel,
  });

  final PluginItem<Reservation> item;
  final Reservation record;
  final bool busy;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l + 2, vertical: Gap.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                item.withAfterTitle(
                  Text(item.text('room', record.roomName), style: item.title(t.rowTitle)),
                ),
                const SizedBox(height: Gap.xs),
                Text(
                  l10n.bookingMineWhen(
                    record.date,
                    '${clockText(record.from)}–${clockText(record.to)}',
                  ),
                  style: t.rowMeta,
                ),
                const SizedBox(height: Gap.xs + 2),
                RucStatusTag(
                  // 状态与签到状态都用服务端给的原话，不自己映射一套说法。
                  label: [item.text('status', record.statusText), record.signText]
                      .where((s) => s.isNotEmpty)
                      .join(' · '),
                  tone: record.active ? c.positive : null,
                ),
                item.belowInfo(padding: const EdgeInsets.only(top: Gap.xs + 2)),
              ],
            ),
          ),
          RowCancel(label: l10n.bookingCancelDo, shown: record.active, busy: busy, onPressed: onCancel),
        ],
      ),
    );
  }
}
