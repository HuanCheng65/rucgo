import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/activities.dart';
import '../../systems/activities/activity.dart';

/// 顶栏筛选入口打开的面板：校区、只看报名中、只看有积分、含已结束。
///
/// 类别不在这里：它在列表上就是一排胶囊，点一下即生效，是最常用的一档。这里放的
/// 是不常改的几项。与通知的筛选面板一样，改动点「完成」才回传。
Future<ActivityFilter?> editActivityFilters(BuildContext context, {required ActivityFilter filter}) {
  return showRucSheet<ActivityFilter>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.colors.surface,
    builder: (_) => _FilterSheet(filter: filter),
  );
}

class _FilterSheet extends ConsumerStatefulWidget {
  const _FilterSheet({required this.filter});

  final ActivityFilter filter;

  @override
  ConsumerState<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends ConsumerState<_FilterSheet> {
  late ActivityFilter _draft = widget.filter;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final campuses = ref.watch(activityCampusesProvider);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(l10n.filterTitle, style: t.heading)),
                if (_draft.hasSheetFilters)
                  RucTextButton(
                    label: l10n.filterReset,
                    onPressed: () => setState(() => _draft = ActivityFilter(kind: _draft.kind)),
                  ),
              ],
            ),
            const SizedBox(height: Gap.s),
            _campusRow(campuses),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            _switch(l10n.activitiesOpenOnly, _draft.openOnly, (on) => _draft.copyWith(openOnly: on)),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            _switch(l10n.activitiesPointsOnly, _draft.pointsOnly, (on) => _draft.copyWith(pointsOnly: on)),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            _switch(l10n.activitiesIncludeEnded, _draft.includeEnded, (on) => _draft.copyWith(includeEnded: on)),
            const SizedBox(height: Gap.s),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(_draft),
              style: FilledButton.styleFrom(
                backgroundColor: c.brand,
                minimumSize: const Size.fromHeight(46),
                shape: rucShape(Radii.control),
              ),
              child: Text(l10n.actionDone, style: t.rowTitle.copyWith(color: c.surface, fontWeight: FontWeight.w500)),
            ),
          ],
        ),
      ),
    );
  }

  /// 校区一行，点开选。与通知筛选面板的「部门」一行同一种做法。校区表没取到时
  /// 行尾说没取到，点一下重取。
  Widget _campusRow(AsyncValue<List<Campus>> campuses) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final all = campuses.value;
    final chosen = _draft.campus;
    final value = switch (campuses) {
      _ when all != null => chosen == null
          ? l10n.filterAll
          : [for (final campus in all) if (campus.code == chosen) campus.name].firstOrNull ??
              (throw StateError('存的校区 $chosen 不在学校给的校区表里')),
      AsyncValue(hasError: true) => l10n.stateFailed,
      _ => '',
    };
    return InkWell(
      onTap: switch (campuses) {
        _ when all != null => () => _pickCampus(all),
        AsyncValue(hasError: true) => () => ref.invalidate(activityCampusesProvider),
        _ => null,
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Gap.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(l10n.activitiesCampus, style: t.rowTitle),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: Gap.m, right: Gap.xs),
                    child: Text(
                      value,
                      style: t.rowTitle.copyWith(color: chosen != null ? c.brand : c.textTertiary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                    ),
                  ),
                ),
                Icon(Icons.chevron_right, size: 18, color: c.textTertiary),
              ],
            ),
            const SizedBox(height: 2),
            Text(l10n.activitiesCampusNote, style: t.rowMeta),
          ],
        ),
      ),
    );
  }

  Future<void> _pickCampus(List<Campus> all) async {
    // 选「全部」回的是空串，与划走面板的 null 分开。
    final picked = await showRucSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.surface,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: Gap.s),
          children: [
            for (final (code, name) in [('', L10n.of(sheet).filterAll), for (final c in all) (c.code, c.name)])
              ListTile(
                title: Text(name, style: context.type.rowTitle),
                trailing: code == (_draft.campus ?? '')
                    ? Icon(Icons.check_rounded, color: context.colors.textPrimary)
                    : null,
                onTap: () => Navigator.of(sheet).pop(code),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _draft = _draft.copyWith(campus: () => picked.isEmpty ? null : picked));
  }

  // 不用 SwitchListTile：它自带一套内边距与最小高度，和上下几行对不齐。整行都能点，
  // 不只是右边那个开关。
  Widget _switch(String label, bool value, ActivityFilter Function(bool on) next) {
    void toggle(bool on) => setState(() => _draft = next(on));
    return MergeSemantics(
      child: InkWell(
        onTap: () => toggle(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.s),
          child: Row(
            children: [
              Expanded(child: Text(label, style: context.type.rowTitle)),
              Switch.adaptive(value: value, activeThumbColor: context.colors.brand, onChanged: toggle),
            ],
          ),
        ),
      ),
    );
  }
}
