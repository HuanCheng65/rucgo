import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../agent/agents.dart' show ChildPart;
import '../../../../design/motion_kit.dart';
import '../../../../design/sheet.dart';
import '../../../../design/tokens.dart';
import '../../../../l10n/l10n.dart';
import '../../../../state/child_now.dart';
import '../../../../ui/assistant/chat/chat_dock.dart' show ChatDockItem;
import '../../../../ui/assistant/child_looks.dart';
import '../../../../ui/assistant/remi.dart';

/// 其中正在办的几件。
List<ChildPart> workingAmong(WidgetRef ref, Iterable<ChildPart> parts) => [
      for (final part in parts)
        if (childLookOf(ref, part.kind)?.now case final now?)
          if (ref.watch(now(part.id).select((n) => n?.stage == ChildStage.working))) part,
    ];

/// 进行中的卡片滑出视线时，输入条上方留的一枚：一件写它的名字，点了进去；几件写有几件，点开挑。
class WorkingDock extends ConsumerWidget {
  const WorkingDock({super.key, required this.parts});

  final List<ChildPart> parts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final one = parts.length == 1 ? parts.single : null;
    return ChatDockItem(
      leading: const Remi(size: 22, mood: RemiMood.working),
      label: one?.name ?? L10n.of(context).jobsWorking(parts.length),
      onTap: (at) => one == null ? _pick(at, ref) : childLookOf(ref, one.kind)?.open(at, ref, one),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final picked = await showRucSheet<ChildPart>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: L10n.of(sheet).jobWorking,
        children: [RucSheetGroup(children: [for (final part in parts) _JobRow(part)])],
      ),
    );
    if (picked == null || !context.mounted) return;
    childLookOf(ref, picked.kind)?.open(context, ref, picked);
  }
}

/// 面板里的一件：办到哪一步，停下以后写怎么停的。
class _JobRow extends ConsumerWidget {
  const _JobRow(this.part);

  final ChildPart part;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final t = context.type;
    final now = switch (childLookOf(ref, part.kind)?.now) { final now? => ref.watch(now(part.id)), null => null };
    final working = now?.stage == ChildStage.working;
    final status = now == null ? '' : childStatus(L10n.of(context), now);
    return InkWell(
      onTap: () => Navigator.of(context).pop(part),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.m, vertical: Gap.m - 2),
        child: Row(
          spacing: Gap.m,
          children: [
            Remi(size: 32, mood: working ? RemiMood.working : RemiMood.done),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(part.name, style: t.rowTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
                  RucSwitcher(
                    fast: true,
                    alignment: Alignment.centerLeft,
                    child: working
                        ? RucShimmerText(
                            status,
                            key: ValueKey(status),
                            style: t.rowMeta,
                            base: c.textTertiary,
                            highlight: c.textPrimary,
                          )
                        : Text(status, key: ValueKey(status), style: t.rowMeta),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 18, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}
