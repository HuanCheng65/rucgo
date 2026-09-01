import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/booking/booking.dart';
import '../../systems/booking/booking_site.dart';
import '../../systems/loadable.dart';
import '../app_context.dart';
import '../web_page.dart';
import 'room_timeline.dart';

/// 我的预约。
///
/// 与「约一间房」是同一件能力的两半，所以它就挂在预约页的标题栏上，而不是另开
/// 一个入口。能约就得能看见约了什么、能取消——只提供下单的界面是不负责任的。
class MyReservationsPage extends StatefulWidget {
  const MyReservationsPage({super.key, required this.app});

  final AppContext app;

  @override
  State<MyReservationsPage> createState() => _MyReservationsPageState();
}

class _MyReservationsPageState extends State<MyReservationsPage> {
  Loadable<List<Reservation>> _records = const Loading();

  /// 正在取消的那一条。按标识记而不是记一个布尔量：同时点两条时，转圈的应该只有
  /// 被点的那一条。
  String? _cancelling;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 两份部署的记录合成一张清单。
  ///
  /// 用户不该在这里也面对「图书馆的预约在这边、教学楼的在那边」——他约了什么就是
  /// 他约了什么。合并之后按开始时刻排序，近的在前。
  ///
  /// 这里不像场馆清单那样按站点兜住失败：少了一半的预约记录而界面看着正常，比整
  /// 页报错危险得多——那会让人以为自己没约过，从而重复预约或错过签到。
  Future<void> _load() async {
    setState(() => _records = const Loading());
    final result = await loadInto(() async {
      final perSite = await Future.wait(
        [for (final site in bookingSites) widget.app.booking.reservations(site)],
      );
      return [for (final list in perSite) ...list]
        ..sort((a, b) {
          final day = b.date.compareTo(a.date);
          return day != 0 ? day : b.from.compareTo(a.from);
        });
    });
    if (mounted) setState(() => _records = result);
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.bookingMine)),
      body: SafeArea(
        child: switch (_records) {
          Loading() => RucMessage.loading(),
          NeedsLogin(system: final system) => RucMessage(
              text: l10n.stateNeedsLogin(system.provider.label(l10n)),
              actionLabel: l10n.actionLogin,
              onAction: () => _signIn(system),
            ),
          Failed(error: final error) => RucMessage(
              text: l10n.stateFailed,
              detail: '$error',
              actionLabel: l10n.actionRetry,
              onAction: _load,
            ),
          Ready(value: final records) when records.isEmpty =>
            RucMessage(text: l10n.bookingMineEmpty),
          Ready(value: final records) => ListView(
              padding: const EdgeInsets.only(top: Gap.s, bottom: Gap.xxl),
              children: [
                for (final record in records)
                  _Row(
                    record: record,
                    busy: _cancelling == record.id,
                    onCancel: () => _confirmCancel(record),
                  ),
              ],
            ),
        },
      ),
    );
  }

  /// 取消前问一次。
  ///
  /// 取消是不可撤销的——退掉的时段立刻回到公共池子里，别人可以马上约走，点错了
  /// 就抢不回来。
  Future<void> _confirmCancel(Reservation record) async {
    final l10n = L10n.of(context);

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: context.colors.surface,
        title: Text(l10n.bookingCancelTitle, style: context.type.cardTitle),
        content: Text(
          l10n.bookingCancelBody(
            record.date,
            '${clockText(record.from)}–${clockText(record.to)}',
            record.roomName,
          ),
          style: context.type.body,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.bookingCancelKeep),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.bookingCancelDo),
          ),
        ],
      ),
    );

    if (ok != true || !mounted) return;

    setState(() => _cancelling = record.id);
    final result = await loadInto(() => widget.app.booking.cancel(record));
    if (!mounted) return;
    setState(() => _cancelling = null);

    switch (result) {
      case Ready():
        // 重取而不是就地改状态：取消之后服务端给的状态文字是什么，这里没见过，
        // 自己编一个「已取消」就是在替它说话。
        await _load();
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(l10n.bookingCancelled)));
        }
      case NeedsLogin(system: final system):
        await _signIn(system);
      case Failed(error: final error):
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      case Loading():
        break;
    }
  }
}

/// 一条记录：房间、日期时段、状态，以及还能取消时的取消入口。
class _Row extends StatelessWidget {
  const _Row({
    required this.record,
    required this.busy,
    required this.onCancel,
  });

  final Reservation record;
  final bool busy;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;

    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(record.roomName, style: t.rowTitle),
                const SizedBox(height: Gap.xs),
                Text(
                  l10n.bookingMineWhen(
                    record.date,
                    '${clockText(record.from)}–${clockText(record.to)}',
                  ),
                  style: t.rowMeta,
                ),
                const SizedBox(height: 2),
                Text(
                  // 状态与签到状态都用服务端给的原话，不自己映射一套说法。
                  [record.statusText, record.signText]
                      .where((s) => s.isNotEmpty)
                      .join(' · '),
                  style: t.rowMeta.copyWith(
                    color: record.active ? c.brand : c.textTertiary,
                  ),
                ),
              ],
            ),
          ),
          if (record.active)
            busy
                ? const Padding(
                    padding: EdgeInsets.symmetric(horizontal: Gap.m),
                    child: SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : RucTextButton(
                    label: l10n.bookingCancelDo,
                    onPressed: onCancel,
                  ),
        ],
      ),
    );
  }
}
