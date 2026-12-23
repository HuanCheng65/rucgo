import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../state/hall.dart';
import '../../systems/hall/hall.dart';
import '../async_view.dart';
import '../format.dart';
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
            data: (applications) {
              if (applications.isEmpty) return RucMessage(text: l10n.hallApplicationsEmpty);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, a) in applications.indexed)
                    RucGroupedItem(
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
                  // 取满一页说明可能还有更早的；更早的申请极少再看，交给网页。
                  if (applications.length >= hallApplicationsPageSize)
                    Padding(
                      padding: const EdgeInsets.only(top: Gap.m),
                      child: RucTextButton(
                        label: l10n.hallApplicationsEarlier,
                        onPressed: () => openInApp(context,
                            Uri.parse('https://service.ruc.edu.cn/v2/matter/launch'), l10n.hallApplications, refresh: [hallApplicationsProvider]),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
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
class HallApplicationPage extends ConsumerWidget {
  const HallApplicationPage({super.key, required this.application});

  final HallApplication application;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final a = application;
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
          for (final (i, (label, value)) in fields.indexed)
            RucGroupedItem(
              first: i == 0,
              last: i == fields.length - 1,
              child: RucFieldRow(label: label, value: value),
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
