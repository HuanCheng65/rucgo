import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/sheet.dart';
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
    final campuses = ref.watch(activityCampusesProvider);
    return RucSheetFrame(
      title: l10n.filterTitle,
      trailing: _draft.hasSheetFilters
          ? (label: l10n.filterReset, onTap: () => setState(() => _draft = ActivityFilter(kind: _draft.kind)))
          : null,
      action: RucButton(
        label: l10n.actionDone,
        primary: true,
        onPressed: () => Navigator.of(context).pop(_draft),
      ),
      children: [
        RucSheetGroup(children: [_campusRow(campuses)]),
        RucSheetGroup(children: [
          _switch(l10n.activitiesOpenOnly, _draft.openOnly, (on) => _draft.copyWith(openOnly: on)),
          _switch(l10n.activitiesPointsOnly, _draft.pointsOnly, (on) => _draft.copyWith(pointsOnly: on)),
          _switch(l10n.activitiesIncludeEnded, _draft.includeEnded, (on) => _draft.copyWith(includeEnded: on)),
        ]),
      ],
    );
  }

  /// 校区一行，点开选。与通知筛选面板的「部门」一行同一种做法。校区表没取到时
  /// 行尾说没取到，点一下重取。
  Widget _campusRow(AsyncValue<List<Campus>> campuses) {
    final l10n = L10n.of(context);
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
    return RucSheetOption(
      label: l10n.activitiesCampus,
      meta: l10n.activitiesCampusNote,
      value: value,
      chevron: true,
      onTap: switch (campuses) {
        _ when all != null => () => _pickCampus(all),
        AsyncValue(hasError: true) => () => ref.invalidate(activityCampusesProvider),
        _ => null,
      },
    );
  }

  Future<void> _pickCampus(List<Campus> all) async {
    // 选「全部」回的是空串，与划走面板的 null 分开。
    final picked = await showRucSheet<String>(
      context: context,
      builder: (sheet) => RucSheetFrame(
        title: L10n.of(sheet).activitiesCampus,
        children: [
          RucSheetGroup(children: [
            for (final (code, name) in [('', L10n.of(sheet).filterAll), for (final c in all) (c.code, c.name)])
              RucSheetOption(
                label: name,
                selected: code == (_draft.campus ?? ''),
                onTap: () => Navigator.of(sheet).pop(code),
              ),
          ]),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _draft = _draft.copyWith(campus: () => picked.isEmpty ? null : picked));
  }

  /// 开关一行：整行都能点，不只是右边那个开关。
  Widget _switch(String label, bool value, ActivityFilter Function(bool on) next) {
    void toggle(bool on) => setState(() => _draft = next(on));
    return MergeSemantics(
      child: RucSheetOption(
        label: label,
        onTap: () => toggle(!value),
        trailing: Switch.adaptive(value: value, activeThumbColor: context.colors.brand, onChanged: toggle),
      ),
    );
  }
}
