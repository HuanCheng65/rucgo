import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/menu.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/ui.dart';
import '../../plugins/points.dart';
import '../../state/repair.dart';
import '../../systems/repair/repair.dart';
import '../async_view.dart';
import '../booking/change_parts.dart';
import '../browser/browser.dart';
import '../format.dart';
import 'repair_common.dart';
import 'repair_detail_page.dart';
import 'repair_form_page.dart';

/// 宿舍与楼宇维修（后勤）的电话。没有线上表单，打电话报。
const repairDormPhone = '80681606';

/// 门锁维修与钥匙配制：线下办理，门户里的办事说明。
final repairLocksGuide =
    Uri.parse('https://my.ruc.edu.cn/sopplus/_web/fusionportal/serviceCenter/details.html?id=1200');

/// 报修页。主次：没办完的报修（顶上的卡片）→ 线上报修三格 → 宿舍维修的电话 →
/// 我的报修。
class RepairPage extends ConsumerWidget {
  const RepairPage({super.key});

  /// 直接打开流程号是 [processId] 的那一单，手上没有它就打开报修页。
  static Future<void> openTicket(BuildContext context, String processId) {
    final tickets = ProviderScope.containerOf(context, listen: false).read(repairTicketsProvider).value;
    final ticket = tickets?.where((t) => t.processId == processId).firstOrNull;
    return Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ticket == null ? AppPages.repair(const RepairPage()) : RepairDetailPage(ticket: ticket)));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final tickets = ref.watch(repairTicketsProvider);
    final drafts = ref.watch(repairDraftsProvider);
    final open = [for (final t in tickets.value ?? const <RepairTicket>[]) if (repairOpen(t.state)) t];
    // 在这里看到了现在的样子，后台就不必再为它们发办结通知。
    ref.listen(repairTicketsProvider, (_, next) {
      if (next case AsyncData(:final value)) markRepairsSeen(ref, value);
    });

    return Scaffold(
      body: RucPage(
        title: l10n.repairTitle,
        onRefresh: () => ref.refresh(repairTicketsProvider.future),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucMaybe(
            child: open.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.only(bottom: Gap.xs),
                    // 从几单变成一单（或反过来）换了版式，淡入淡出，下面的跟着让位。
                    child: RucSwitcher(
                      resize: true,
                      child: _OpenTickets(key: ValueKey(open.length == 1), tickets: open),
                    ),
                  ),
          ),
          _Label(l10n.repairOnline),
          const _Kinds(),
          _Label(l10n.repairDorm),
          const _DormCard(),
          const _LocksRow(),
          _Label(l10n.repairMine),
          RucAsync(
            value: tickets,
            onRetry: () => ref.invalidate(repairTicketsProvider),
            data: (list) => _Mine(tickets: list, drafts: drafts),
          ),
          RepairHotline(l10n.repairItHotline),
        ],
      ),
    );
  }
}

Future<void> _push(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
        child: Text(text, style: context.type.label),
      );
}

/// 没办完的报修，一单一张。不止一单时横滑，右边露出下一张的边，下面有页点。
class _OpenTickets extends StatefulWidget {
  const _OpenTickets({super.key, required this.tickets});

  final List<RepairTicket> tickets;

  @override
  State<_OpenTickets> createState() => _OpenTicketsState();
}

class _OpenTicketsState extends State<_OpenTickets> {
  /// 卡片宽 = 可见宽 − 露出的那一截。
  static const _peek = Gap.xl + Gap.xs;

  PageController? _controller;
  double _fraction = 1;
  int _page = 0;

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tickets = widget.tickets;
    if (tickets.length == 1) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageInset),
        child: _OpenCard(ticket: tickets.single),
      );
    }
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth;
      // 页宽是一张卡加间距；首页贴着左边距，靠 padEnds 为假实现。
      final fraction = (width - pageInset - _peek + Gap.s) / width;
      if (_controller == null || fraction != _fraction) {
        final old = _controller;
        // 还挂在这一帧的 PageView 上，拆下来以后再收。
        WidgetsBinding.instance.addPostFrameCallback((_) => old?.dispose());
        _fraction = fraction;
        _controller = PageController(viewportFraction: fraction, initialPage: _page);
      }
      return Column(
        children: [
          SizedBox(
            height: _OpenCard.height(context),
            child: PageView.builder(
              controller: _controller,
              padEnds: false,
              itemCount: tickets.length,
              onPageChanged: (i) => setState(() => _page = i),
              itemBuilder: (context, i) => Padding(
                padding: EdgeInsets.only(left: i == 0 ? pageInset : 0, right: Gap.s),
                child: _OpenCard(ticket: tickets[i]),
              ),
            ),
          ),
          const SizedBox(height: Gap.m - 2),
          _Dots(count: tickets.length, current: _page),
        ],
      );
    });
  }
}

/// 页点：当前那一个拉长。
class _Dots extends StatelessWidget {
  const _Dots({required this.count, required this.current});

  final int count;
  final int current;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: Motion.of(context, Motion.enter),
            curve: Motion.enterCurve,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            width: i == current ? 16 : 6,
            height: 6,
            decoration: ShapeDecoration(
              color: i == current ? c.textSecondary : c.border,
              shape: const StadiumBorder(),
            ),
          ),
      ],
    );
  }
}

/// 一单没办完的报修：表名、称呼，下面一行处理中与等了多久。
class _OpenCard extends ConsumerWidget {
  const _OpenCard({required this.ticket});

  final RepairTicket ticket;

  /// 卡片的高度：横滑时 PageView 要一个定高。三行字加内边距，跟着字号走。
  static double height(BuildContext context) {
    final t = context.type;
    final scale = MediaQuery.textScalerOf(context);
    double line(TextStyle s) => scale.scale(s.fontSize!) * s.height!;
    // 末行是圆点（16）与「处理中」并排，取两者高的；字形度量有小数，向上取整再留一点。
    final last = line(t.button) > 16 ? line(t.button) : 16.0;
    return (Gap.l * 2 + line(t.rowMeta) + Gap.xs + line(t.heading) + Gap.m + last).ceilToDouble() + 1;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => PluginWrap.item(
    point: repairItem,
    data: ticket,
    onOpen: () => _push(context, RepairDetailPage(ticket: ticket)),
    builder: (context, item) => _card(context, ref, item),
  );

  Widget _card(BuildContext context, WidgetRef ref, PluginItem<RepairTicket> item) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final headline = ref.watch(repairDetailProvider(ticket)).value?.headline;
    final returned = ticket.state == RepairState.returned;
    return RucPressScale(
      scale: 0.97,
      child: Material(
        color: c.surface,
        shape: rucShape(Radii.card),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _push(context, RepairDetailPage(ticket: ticket)),
          child: Padding(
            padding: const EdgeInsets.all(Gap.l),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(repairFormTitle(l10n, ticket.kind), style: t.rowMeta),
                const SizedBox(height: Gap.xs),
                item.withAfterTitle(
                  RucSwitcher(
                    fast: true,
                    alignment: Alignment.topLeft,
                    child: Text(
                      headline ?? repairFormTitle(l10n, ticket.kind),
                      key: ValueKey(headline),
                      style: item.title(t.heading),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(height: Gap.m),
                Row(
                  children: [
                    RucSwitcher(
                      fast: true,
                      child: returned
                          ? Icon(key: const ValueKey(true), Icons.undo_rounded, size: 16, color: c.textSecondary)
                          : const RepairPulse(key: ValueKey(false)),
                    ),
                    const SizedBox(width: Gap.xs + 2),
                    RucSwitcher(
                      fast: true,
                      alignment: Alignment.centerLeft,
                      child: Text(repairStateLabel(l10n, ticket.state), key: ValueKey(ticket.state), style: t.button),
                    ),
                    // 卡片高度是定死的，应用加的和这一行并排，超出的裁掉。
                    Expanded(
                      child: !item.added.containsKey(ItemPlace.belowInfo)
                          ? const SizedBox.shrink()
                          : ClipRect(
                              child: SizedBox(
                                height: 20,
                                child: OverflowBox(
                                  alignment: AlignmentDirectional.centerStart,
                                  maxHeight: double.infinity,
                                  child: item.belowInfo(padding: const EdgeInsets.symmetric(horizontal: Gap.s)),
                                ),
                              ),
                            ),
                    ),
                    Text(repairWaited(l10n, ticket.created, DateTime.now()),
                        style: t.rowMeta.copyWith(color: c.textTertiary)),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 线上报修三格：图标在上、名字在下。
class _Kinds extends StatelessWidget {
  const _Kinds();

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: Row(
        children: [
          for (final (i, kind) in RepairKind.values.indexed) ...[
            if (i > 0) const SizedBox(width: Gap.s + 2),
            Expanded(
              child: RucPressScale(
                scale: 0.97,
                child: Material(
                  color: c.surface,
                  shape: rucShape(Radii.card),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _push(context, RepairFormPage(kind: kind)),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m + 2, Gap.m, Gap.m),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
                            child: Icon(repairKindIcon(kind), size: 20, color: c.textPrimary),
                          ),
                          const SizedBox(height: Gap.xl + 2),
                          Text(repairKindName(l10n, kind), style: context.type.button, maxLines: 2),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 宿舍与楼宇维修：号码是主角，右边圆钮直接拨号。不用电量色（电量色专属于电费）。
class _DormCard extends StatelessWidget {
  const _DormCard();

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    void call() => dialRepair(context, repairDormPhone);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: pageInset),
      padding: const EdgeInsets.all(Gap.l),
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.repairDormNumber, style: t.figureL.copyWith(color: c.textPrimary)),
                const SizedBox(height: Gap.xs),
                Text(l10n.repairDormScope, style: t.rowMeta.copyWith(color: c.textSecondary)),
              ],
            ),
          ),
          const SizedBox(width: Gap.m),
          Semantics(
            button: true,
            label: l10n.repairCall(l10n.repairDormNumber),
            child: RucPressScale(
              child: Material(
                color: c.textPrimary,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: call,
                  child: SizedBox.square(
                    dimension: actionHeight,
                    child: Icon(Icons.call_rounded, size: 24, color: c.surface),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 电话卡片下面一行：门锁与钥匙是线下办理，点开是门户里的办事说明。
class _LocksRow extends StatelessWidget {
  const _LocksRow();

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return InkWell(
      onTap: () => openInApp(context, repairLocksGuide, l10n.repairLocksTitle),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.m, pageInset + Gap.xs, Gap.xs),
        child: Row(
          children: [
            Expanded(child: Text(l10n.repairLocks, style: context.type.rowMeta)),
            Icon(Icons.north_east_rounded, size: 16, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}

/// 我的报修：本机的草稿在前，然后是学校那边的报修单，新的在前。
class _Mine extends StatelessWidget {
  const _Mine({required this.tickets, required this.drafts});

  final List<RepairTicket> tickets;
  final Map<RepairKind, RepairValues> drafts;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final rows = <Widget>[
      for (final MapEntry(key: kind, value: values) in drafts.entries) _DraftRow(kind: kind, values: values),
      for (final t in tickets) _TicketRow(ticket: t),
    ];
    final keys = distinctKeys([...drafts.keys, for (final t in tickets) t.processId]);
    return RucSwitcher(
      child: rows.isEmpty
          ? RucMessage(text: l10n.repairMineEmpty)
          : RucMenuFocus(
              child: RucColumnChanges(
                children: [
                  for (final (i, row) in rows.indexed)
                    RucGroupedItem(key: keys[i], first: i == 0, last: i == rows.length - 1, child: row),
                ],
              ),
            ),
    );
  }
}

/// 一行：左边表的图标，标题与附注，行尾状态标签。
class _Row extends StatelessWidget {
  const _Row({required this.kind, required this.title, required this.meta, required this.tag, required this.onTap, this.onLongPress, this.item});

  /// 报修单的空位；草稿没有。
  final PluginItem<RepairTicket>? item;

  final RepairKind kind;
  final String title;
  final String meta;
  final Widget tag;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.s + 2),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: c.surfaceMuted, shape: BoxShape.circle),
              child: Icon(repairKindIcon(kind), size: 20, color: c.textPrimary),
            ),
            const SizedBox(width: Gap.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 先写表名，取到报修的内容再换成那一句。
                  if (RucSwitcher(
                    fast: true,
                    alignment: Alignment.topLeft,
                    child: Text(
                      title,
                      key: ValueKey(title),
                      style: item?.title(t.rowTitle) ?? t.rowTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ) case final name)
                    item?.withAfterTitle(name) ?? name,
                  const SizedBox(height: 2),
                  Text(meta, style: t.rowMeta, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ?item?.belowInfo(),
                ],
              ),
            ),
            const SizedBox(width: Gap.s),
            tag,
          ],
        ),
      ),
    );
  }
}

class _DraftRow extends ConsumerWidget {
  const _DraftRow({required this.kind, required this.values});

  final RepairKind kind;
  final RepairValues values;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    // 附注写用户填得最多的那句：描述，没有就是所选的类型。表定义取到之前先写「未填完」。
    final form = ref.watch(repairFormProvider(kind)).value;
    String? pick(RepairFieldType type) {
      if (form == null) return null;
      for (final f in form.body) {
        if (f.type == type && values.textOf(f).trim().isNotEmpty) return values.textOf(f).trim();
      }
      return null;
    }

    void delete() {
      final drafts = ref.read(repairDraftsProvider.notifier);
      drafts.remove(kind);
      ScaffoldMessenger.of(context).showRucSnackBar(
        l10n.repairDraftDeleted,
        replace: true,
        // 撤销之前又新写了一份的，不拿旧的盖掉。
        action: SnackBarAction(label: l10n.actionUndo, onPressed: () => drafts.restore(kind, values)),
      );
    }

    return RucLongPressMenu(
      semanticLabel: repairFormTitle(l10n, kind),
      groups: () => [
        [RucMenuItem(icon: Icons.delete_outline, label: l10n.repairDraftDelete, destructive: true, onTap: delete)],
      ],
      builder: (context, open) => _Row(
        kind: kind,
        title: repairFormTitle(l10n, kind),
        meta: pick(RepairFieldType.longText) ?? pick(RepairFieldType.choice) ?? l10n.repairDraftUnfilled,
        tag: RepairStateTag(label: l10n.repairDraft),
        onTap: () => _push(context, RepairFormPage(kind: kind)),
        onLongPress: open,
      ),
    );
  }
}

class _TicketRow extends ConsumerWidget {
  const _TicketRow({required this.ticket});

  final RepairTicket ticket;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final headline = ref.watch(repairDetailProvider(ticket)).value?.headline;
    final name = repairFormTitle(l10n, ticket.kind);
    void open() => _push(context, RepairDetailPage(ticket: ticket));
    return PluginWrap.item(
      point: repairItem,
      rowInset: Gap.l,
      data: ticket,
      onOpen: open,
      builder: (context, item) => _Row(
        item: item,
        kind: ticket.kind,
        title: headline ?? name,
        meta: '$name · ${formatMoment(l10n, ticket.created)}',
        tag: RepairStateTag.of(context, ticket.state),
        onTap: open,
      ),
    );
  }
}
