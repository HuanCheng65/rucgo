import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/activities.dart';
import '../../systems/activities/activity.dart';
import '../async_view.dart';

/// 积分：总分是这一页的主角，下面是各类的积分与逐条记录。
///
/// 分类按 [ActivityKind]：形势与政策分讲座与研讨（毕业要求分别计），其余按学生
/// 凑分的那一级。学校的积分统计只分到小类，所以这里由记录逐条归类再加总。
class ScoresPage extends ConsumerWidget {
  const ScoresPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final t = context.type;
    final locale = Localizations.localeOf(context).toString();

    return Scaffold(
      body: RucPage(
        title: l10n.activitiesScore,
        onRefresh: () async {
          ref.invalidate(scoreBreakdownProvider);
          await ref.read(scoreBreakdownProvider.future);
        },
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: ref.watch(scoreBreakdownProvider),
            onRetry: () => ref.invalidate(scoreBreakdownProvider),
            data: (breakdown) => RucAsync(
              value: ref.watch(activityTypeNamesProvider),
              onRetry: () => ref.invalidate(activityTypeNamesProvider),
              data: (names) {
              String name(ActivityKind kind) => names[kind] ?? (throw StateError('类别 $kind 不在学校给的类别表里'));
              final kinds = breakdown.byKind;
              final records = breakdown.records;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.xl),
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(text: '${breakdown.total}', style: t.figureXL),
                        TextSpan(text: ' ${l10n.activitiesScoreUnit}', style: t.unit),
                      ]),
                    ),
                  ),
                  for (final (i, k) in kinds.indexed)
                    RucGroupedItem(
                      first: i == 0,
                      last: i == kinds.length - 1,
                      child: _Line(
                        title: name(k.kind),
                        meta: l10n.activityScoreCategoryMeta(k.count),
                        value: l10n.activitiesScoreValue(k.points),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
                    child: Text(l10n.activityScoreRecords, style: t.label),
                  ),
                  if (records.isEmpty) RucMessage(text: l10n.activityScoreNone),
                  for (final (i, r) in records.indexed)
                    RucGroupedItem(
                      first: i == 0,
                      last: i == records.length - 1,
                      child: _Line(
                        title: r.record.activity,
                        meta: [name(r.kind), r.record.kind, DateFormat.yMMMd(locale).format(r.record.time)].join(' · '),
                        value: l10n.activityScoreRecordValue(r.record.score),
                      ),
                    ),
                ],
              );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// 一行：名字与附注在左，分数在右。
class _Line extends StatelessWidget {
  const _Line({required this.title, required this.meta, required this.value});

  final String title;
  final String meta;
  final String value;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: t.rowTitle),
                const SizedBox(height: 2),
                Text(meta, style: t.rowMeta),
              ],
            ),
          ),
          const SizedBox(width: Gap.m),
          Text(value, style: t.figureS),
        ],
      ),
    );
  }
}
