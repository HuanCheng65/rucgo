import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/campus_actions.dart';
import '../../state/hall.dart';
import '../../systems/hall/hall.dart';
import '../async_view.dart';
import '../failure.dart';
import '../school_action.dart';
import '../format.dart';
import '../booking/change_parts.dart';
import '../browser/browser.dart';
import 'hall_form_page.dart';

/// 我的申请：全部状态，新的在前。上次看过以来状态或环节变了的带圆点。
class HallApplicationsPage extends ConsumerStatefulWidget {
  const HallApplicationsPage({super.key});

  @override
  ConsumerState<HallApplicationsPage> createState() => _HallApplicationsPageState();
}

class _HallApplicationsPageState extends ConsumerState<HallApplicationsPage> {
  /// 这次进来以后有了结果的那几条。游标随即前移，圆点要靠这份名单留到离开这一页。
  final _updated = <String>{};

  @override
  void initState() {
    super.initState();
    // 每取到一份清单（进来时、下拉刷新后），记下其中有结果的，再把游标前移：看到
    // 了就算看过，「我的申请」磁贴不再提醒。
    //
    // 听的是清单本身，不是变化。前移游标会让变化重算；若听变化，每次重算都再前移
    // 一次，就是一个停不下来的循环。
    ref.listenManual(hallApplicationsProvider, (_, applications) async {
      if (!applications.hasValue || applications.isLoading) return;
      final updates = await ref.read(hallUpdatesProvider.future);
      if (!mounted) return;
      setState(() => _updated.addAll(updates.map((a) => a.watchKey)));
      await markHallSeen(ref);
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      body: RucPage(
        title: l10n.hallApplications,
        onRefresh: () => ref.refresh(hallApplicationsProvider.future),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(hallApplicationsProvider),
            onRetry: () => ref.invalidate(hallApplicationsProvider),
            data: (applications) => RucSwitcher(
              child: applications.isEmpty
                  ? RucMessage(text: l10n.hallApplicationsEmpty)
                  : _list(context, l10n, applications),
            ),
          ),
        ],
      ),
    );
  }

  Widget _list(BuildContext context, L10n l10n, List<HallApplication> applications) {
    final keys = distinctKeys(applications.map((a) => a.watchKey));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucColumnChanges(
          children: [
            for (final (i, a) in applications.indexed)
              RucGroupedItem(
                key: keys[i],
                first: i == 0,
                last: i == applications.length - 1,
                child: PluginWrap.item(
                  point: applicationItem,
                  rowInset: Gap.l,
                  data: a,
                  onOpen: () => _open(context, a),
                  builder: (context, item) => RucListRow(
                    title: item.text('name', a.name),
                    titleStyle: item.title(context.type.rowTitle),
                    titleEnd: item.titleEnd(),
                    below: item.belowInfo(),
                    meta: [?a.node, formatMoment(l10n, a.created)].join(' · '),
                    marked: _updated.contains(a.watchKey),
                    trailing: RucStatusTag(
                      label: item.text('status', a.statusText),
                      tone: a.ongoing
                          ? context.colors.warning
                          : a.finished != null
                              ? context.colors.positive
                              : null,
                    ),
                    onTap: () => _open(context, a),
                  ),
                ),
              ),
          ],
        ),
        // 取满一页说明可能还有更早的；更早的申请极少再看，交给网页。
        if (applications.length >= hallApplicationsPageSize)
          Padding(
            padding: const EdgeInsets.only(top: Gap.m),
            child: RucTextButton(
              label: l10n.hallApplicationsEarlier,
              onPressed: () => openInApp(context, Uri.parse('https://service.ruc.edu.cn/v2/matter/launch'),
                  l10n.hallApplications,
                  refresh: [hallApplicationsProvider]),
            ),
          ),
      ],
    );
  }

  void _open(BuildContext context, HallApplication application) {
    // 第三方事项没有处理记录，详情页里能给的只有网页那一页，直接打开它。
    if (application.thirdParty) {
      openInApp(context, application.viewPage, application.name, refresh: [hallApplicationsProvider]);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => HallApplicationPage(application: application)));
  }
}

/// 一条申请：状态、环节、时间，处理记录，以及查看申请内容。
class HallApplicationPage extends ConsumerStatefulWidget {
  const HallApplicationPage({super.key, required this.application});

  final HallApplication application;

  @override
  ConsumerState<HallApplicationPage> createState() => _HallApplicationPageState();
}

class _HallApplicationPageState extends ConsumerState<HallApplicationPage> {
  bool _revoking = false;

  /// 撤回了。学校的清单里可能不再有这一条，手上这份还写着能撤回，不再给按钮。
  bool _revoked = false;

  Future<void> _confirmRevoke(HallApplication a) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.assistantRevokeTitle,
      body: l10n.assistantRevokeBody,
      confirm: l10n.assistantRevoke,
      dismiss: l10n.actionCancel,
      destructive: true,
    );
    if (ok && mounted) await _revoke(a);
  }

  Future<void> _revoke(HallApplication a) async {
    final l10n = L10n.of(context);
    setState(() => _revoking = true);
    final result = await guardSignedIn(context, ref, () => ref.read(campusActionsProvider).revokeHall(a.instId));
    if (!mounted) return;
    setState(() {
      _revoking = false;
      _revoked = result.hasValue;
    });
    switch (result) {
      case AsyncData():
        ScaffoldMessenger.of(context).showRucSnackBar(l10n.assistantRevoked);
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error):
        await showRucNotice(context,
            title: l10n.assistantRevokeFailed, body: errorReason(l10n, error), close: l10n.actionClose);
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }

  /// 清单里的这一条。撤回、审批推进之后清单会重取，状态变了才换成新的那份：内容没变
  /// 就不换，免得处理记录跟着白取一遍。
  HallApplication get _current {
    final fresh = ref.watch(hallApplicationsProvider).value?.where((a) => a.instId == widget.application.instId).firstOrNull;
    return fresh == null || fresh.watchContent == widget.application.watchContent ? widget.application : fresh;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final a = _current;
    final fields = [
      (l10n.hallStatus, a.statusText),
      if (a.node case final String node when a.ongoing) (l10n.hallNode, node),
      (l10n.hallSubmitted, formatMoment(l10n, a.created)),
      if (a.finished case final DateTime at) (l10n.hallFinished, formatMoment(l10n, at)),
    ];

    return Scaffold(
      body: RucPage(
        title: a.name,
        longTitle: true,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucColumnChanges(
            children: [
              for (final (i, (label, value)) in fields.indexed)
                RucGroupedItem(
                  key: ValueKey(label),
                  first: i == 0,
                  last: i == fields.length - 1,
                  child: RucFieldRow(label: label, value: value),
                ),
            ],
          ),
          PluginSlot(point: applicationDetail, data: a),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset, Gap.l, pageInset, 0),
            child: RucButton(
              label: l10n.hallViewForm,
              onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => HallFormPage(application: a))),
            ),
          ),
          RucMaybe(
            child: a.ongoing && a.revocable && !_revoked
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset, Gap.s, pageInset, 0),
                    child: RucButton(
                      label: l10n.assistantRevokeTitle,
                      danger: true,
                      busy: _revoking,
                      onPressed: () => _confirmRevoke(a),
                    ),
                  )
                : null,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
            child: Text(l10n.hallLog, style: t.label),
          ),
          RucAsync(
            value: ref.watch(hallLogProvider(a)),
            onRetry: () => ref.invalidate(hallLogProvider(a)),
            data: (log) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, entry) in log.indexed)
                  RucGroupedItem(
                    first: i == 0,
                    last: i == log.length - 1,
                    child: _LogRow(entry: entry, first: i == 0, last: i == log.length - 1),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 处理记录的一步：左边一条时间线，右边是环节与操作、经办人、意见、时间。
class _LogRow extends StatelessWidget {
  const _LogRow({required this.entry, required this.first, required this.last});

  final HallLogEntry entry;

  /// 首尾两步决定竖线的两端：第一步的圆点以上、最后一步的圆点以下不画。
  final bool first;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final who = [?entry.person, ?entry.department].join(' · ');
    Widget segment(bool drawn) => SizedBox(
          width: 1,
          child: drawn ? ColoredBox(color: c.textTertiary.withValues(alpha: 0.4)) : null,
        );
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: Gap.xl + Gap.s,
            child: Column(
              children: [
                // 圆点以上这一段也要画线，否则每两步之间都断开一截。
                SizedBox(height: Gap.m + 4, child: segment(!first)),
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: last ? c.textPrimary : c.textTertiary),
                ),
                Expanded(child: segment(!last)),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, Gap.s + 2, Gap.l, Gap.s + 2),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.node == entry.action ? entry.node : '${entry.node} · ${entry.action}',
                      style: t.rowTitle),
                  if (who.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(who, style: t.rowMeta),
                  ],
                  if (entry.comment case final String comment) ...[
                    const SizedBox(height: 3),
                    Text(comment, style: t.body),
                  ],
                  const SizedBox(height: 3),
                  Text(formatMoment(l10n, entry.at), style: t.rowMeta),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
