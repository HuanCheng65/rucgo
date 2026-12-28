import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/near_end.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../state/hall.dart';
import '../../systems/hall/hall.dart';
import '../async_view.dart';
import '../failure.dart';
import '../school_action.dart';
import '../format.dart';
import '../browser/browser.dart';
import 'hall_applications_page.dart';

/// 办事大厅的通知消息：审批结果、预约通过、评价邀请这类。
///
/// 点一条：去它说的地方——说的是自己的某条申请就进原生的申请详情，否则打开消息里给的
/// 网页；同时在后台标为已读，不让人等它。
class HallMessagesPage extends ConsumerStatefulWidget {
  const HallMessagesPage({super.key});

  @override
  ConsumerState<HallMessagesPage> createState() => _HallMessagesPageState();
}

class _HallMessagesPageState extends ConsumerState<HallMessagesPage> {
  bool _loadingMore = false;

  /// 上一次往后取失败了：不再自动取，留着按钮由人点。
  bool _moreFailed = false;

  /// 点开了、还在取申请清单的那一条：它转圈，这时再点别的不作数。
  int? _opening;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: l10n.hallMessages,
        onRefresh: () {
          ref.invalidate(hallCountsProvider);
          return ref.refresh(hallMessagesProvider.future);
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(hallMessagesProvider),
            onRetry: () => ref.invalidate(hallMessagesProvider),
            data: (page) {
              final messages = page.messages;
              final hasMore = messages.length < page.total;
              return RucSwitcher(
                child: messages.isEmpty
                    ? RucMessage(text: l10n.hallMessagesEmpty)
                    : RucNearEnd(
                        onReach: !hasMore || _loadingMore || _moreFailed ? null : _more,
                        child: RucLoadMore(
                          hasMore: hasMore,
                          busy: _loadingMore,
                          label: _moreFailed ? l10n.actionRetry : l10n.hallLoadMore,
                          onLoadMore: _more,
                          children: [
                            for (final (i, m) in messages.indexed)
                              RucGroupedItem(
                                first: i == 0,
                                last: i == messages.length - 1,
                                child: _MessageRow(message: m, busy: _opening == m.id, onTap: () => _open(m)),
                              ),
                          ],
                        ),
                      ),
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _more() async {
    setState(() => _loadingMore = true);
    final result = await guardSignedIn(context, ref, () => ref.read(hallMessagesProvider.notifier).more());
    if (!mounted) return;
    setState(() {
      _loadingMore = false;
      _moreFailed = result.hasError;
    });
    if (result case AsyncError(:final error)) _report(error, L10n.of(context).loadMoreFailed);
  }

  /// 标为已读，与打开互不等待。
  Future<void> _markRead(HallMessage message) async {
    final result = await AsyncValue.guard(() => ref.read(hallMessagesProvider.notifier).markRead(message));
    if (!mounted) return;
    // 登录过期不在这里唤起登录：打开的那一页自己会要。圆点留着，下次点开再标。
    if (result case AsyncError(:final error) when error is! SessionExpired) {
      _report(error, L10n.of(context).hallMarkReadFailed);
    }
  }

  Future<void> _open(HallMessage message) async {
    if (_opening != null) return;
    if (!message.read) unawaited(_markRead(message));

    final instId = message.instId;
    if (instId != null) {
      setState(() => _opening = message.id);
      final result = await guardSignedIn(
        context,
        ref,
        () => ref.read(hallApplicationsProvider.future),
        again: () => ref.refresh(hallApplicationsProvider.future),
      );
      if (!mounted) return;
      setState(() => _opening = null);
      // 取不到申请清单就说出来，不退而打开网页：网页那边多半也一样打不开。
      if (result case AsyncError(:final error)) {
        return _report(error, L10n.of(context).hallMessageOpenFailed);
      }
      final application = result.requireValue.where((a) => a.instId == instId).firstOrNull;
      if (application != null && !application.thirdParty) {
        await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => HallApplicationPage(application: application)));
        return;
      }
    }
    final link = message.link;
    if (link != null) await openInApp(context, link, L10n.of(context).hallMessages);
  }

  /// [failed] 把失败原因写成「哪个操作失败」的一句。用户自己没登录的不用说。
  void _report(Object error, String Function(String reason) failed) {
    if (error is ActionDeclined) return;
    ScaffoldMessenger.of(context).showRucSnackBar(failed(errorReason(L10n.of(context), error)));
  }
}

/// 一条消息：类型、全文、时间，未读带圆点。
///
/// 不用 [RucListRow]：那个把标题截在两行，而消息点开后去的是申请详情或网页，
/// 那里不再有这段话，截掉的部分就再也看不到了。消息本身都不长，全文照排。
class _MessageRow extends StatelessWidget {
  const _MessageRow({required this.message, required this.busy, required this.onTap});

  final HallMessage message;

  /// 正在打开。
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                RucBadge(label: message.kind),
                const SizedBox(width: Gap.s),
                Expanded(child: Text(formatMoment(l10n, message.at), style: t.rowMeta)),
                RucSwitcher(
                  fast: true,
                  scale: true,
                  alignment: Alignment.centerRight,
                  child: busy
                      ? const RucSpinner(key: ValueKey(#busy), size: 14)
                      : message.read
                          ? const SizedBox.shrink(key: ValueKey(#read))
                          : Container(
                              key: const ValueKey(#unread),
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(shape: BoxShape.circle, color: c.brand),
                            ),
                ),
              ],
            ),
            const SizedBox(height: Gap.xs),
            Text(message.text,
                style: t.rowTitle.copyWith(fontWeight: message.read ? null : FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}
