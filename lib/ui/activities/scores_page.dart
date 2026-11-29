import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/activities.dart';
import '../../state/dependencies.dart';
import '../../systems/activities/activities_repository.dart';
import '../../systems/activities/activity.dart';
import '../async_view.dart';

/// 积分：总分是这一页的主角，下面是各类的积分与逐条记录。
class ScoresPage extends ConsumerStatefulWidget {
  const ScoresPage({super.key});

  @override
  ConsumerState<ScoresPage> createState() => _ScoresPageState();
}

class _ScoresPageState extends ConsumerState<ScoresPage> {
  final _records = <ScoreRecord>[];
  int? _total;
  Object? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _loadMore();
  }

  Future<void> _loadMore() async {
    // 出错后点重试，先把错误收起、转为加载中：否则直到结果回来，界面原样不动。
    setState(() {
      _loading = true;
      _error = null;
    });
    final page = _records.length ~/ ActivitiesRepository.pageSize + 1;
    final result = await AsyncValue.guard(() => ref.read(activitiesRepositoryProvider).scoreRecords(page: page));
    if (!mounted) return;
    setState(() {
      _loading = false;
      switch (result) {
        case AsyncData(:final value):
          _error = null;
          _total = value.total;
          _records.addAll(value.records);
        case AsyncError(:final error):
          _error = error;
        case AsyncLoading():
          throw StateError('AsyncValue.guard 不会返回加载中');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final locale = Localizations.localeOf(context).toString();
    final categories = ref.watch(activityScoresProvider);

    return Scaffold(
      body: RucPage(
        title: l10n.activitiesScore,
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          RucAsync(
            value: categories,
            onRetry: () => ref.invalidate(activityScoresProvider),
            data: (all) {
              final earned = [for (final s in all) if (s.activities > 0) s];
              final total = all.fold<int>(0, (sum, s) => sum + s.score);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset, Gap.xl),
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(text: '$total', style: t.figureXL),
                        TextSpan(text: ' ${l10n.activitiesScoreUnit}', style: t.unit),
                      ]),
                    ),
                  ),
                  for (final (i, s) in earned.indexed)
                    RucGroupedItem(
                      first: i == 0,
                      last: i == earned.length - 1,
                      child: _Line(
                        title: s.name,
                        meta: l10n.activityScoreCategoryMeta(s.activities),
                        value: l10n.activitiesScoreValue(s.score),
                      ),
                    ),
                ],
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, Gap.xl, pageInset, Gap.s),
            child: Text(l10n.activityScoreRecords, style: t.label),
          ),
          RucLoadMore(
            hasMore: _error == null && _total != null && _records.length < _total!,
            busy: _loading,
            label: l10n.activitiesLoadMore,
            onLoadMore: _loadMore,
            children: [
              for (final (i, r) in _records.indexed)
                RucGroupedItem(
                  first: i == 0,
                  last: i == _records.length - 1,
                  child: _Line(
                    title: r.activity,
                    meta: [r.kind, DateFormat.yMMMd(locale).format(r.time)].join(' · '),
                    value: l10n.activityScoreRecordValue(r.score),
                  ),
                ),
            ],
          ),
          // 第一页到之前的转圈、取某一页出错，与上面的各类积分一样淡入淡出。
          RucSwitcher(
            child: switch ((_error, _total)) {
              (final Object error, _) => RucAsync(
                  key: const ValueKey(#error),
                  value: AsyncError<void>(error, StackTrace.current),
                  onRetry: _loadMore,
                  data: (_) => const SizedBox.shrink(),
                ),
              (null, null) => KeyedSubtree(key: const ValueKey(#loading), child: RucMessage.loading()),
              (null, _) => const SizedBox.shrink(key: ValueKey(#none)),
            },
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
