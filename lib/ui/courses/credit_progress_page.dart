import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/graduate.dart';
import '../../state/identity.dart';
import '../../systems/graduate/study_plan.dart';
import '../../systems/portal/identity.dart';
import '../async_view.dart';
import '../browser/browser.dart';

/// 学分：整数不带小数，半学分写出来。
String _credits(double v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);

/// 学分进度：培养方案要求多少、已经修了多少、这学期修完能到多少。
///
/// 主角是顶上的总数；下面一类一行，每行一条进度，点开看这一类方案里有哪些课、
/// 哪些已修、哪些在修。研究生按研究生系统的培养方案算；本科生引到教务系统。
class CreditProgressPage extends ConsumerWidget {
  const CreditProgressPage({super.key});

  static final _jw = Uri.parse('https://jw.ruc.edu.cn/');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final account = ref.watch(accountProvider);
    final Widget body = !account.showsValue
        ? RucAsync(value: account, onRetry: () => ref.invalidate(accountProvider), data: (_) => const SizedBox())
        : switch (account.requireValue.current.level) {
            StudyLevel.graduate => RucAsync(
                value: ref.watch(creditProgressProvider),
                onRetry: () => ref.invalidate(creditProgressProvider),
                data: (progress) => _Progress(progress: progress),
              ),
            StudyLevel.undergraduate => RucMessage(
                text: l10n.creditUndergrad,
                actionLabel: l10n.creditOpenJw,
                onAction: () => openInApp(context, _jw, l10n.featureCreditProgress, refresh: [creditProgressProvider]),
              ),
            StudyLevel.other || null =>
              RucMessage(text: l10n.creditLevelUnknown(account.requireValue.current.levelText ?? '')),
          };
    return Scaffold(
      body: RucPage(
        title: l10n.featureCreditProgress,
        onRefresh: () async => ref.invalidate(creditProgressProvider),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [body],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress({required this.progress});

  final CreditProgress progress;

  @override
  Widget build(BuildContext context) {
    final rows = progress.rows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Total(progress: progress),
        const SizedBox(height: Gap.l),
        for (final (i, row) in rows.indexed)
          RucGroupedItem(first: i == 0, last: i == rows.length - 1, child: _Row(row: row)),
      ],
    );
  }
}

/// 顶上的总数：反色整块，这一页只有它这么重。
class _Total extends StatelessWidget {
  const _Total({required this.progress});

  final CreditProgress progress;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final ink = context.colors.inverse;
    final p = progress;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: pageInset),
      child: DecoratedBox(
        decoration: ShapeDecoration(color: ink.surface, shape: rucShape(Radii.card)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.l, Gap.xl, Gap.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.creditEarnedLabel, style: t.label.copyWith(color: ink.textSecondary)),
              const SizedBox(height: Gap.s),
              Text.rich(TextSpan(children: [
                TextSpan(text: _credits(p.earned), style: t.figureXL.copyWith(color: ink.textPrimary)),
                TextSpan(
                  text: ' / ${l10n.creditUnit(_credits(p.total))}',
                  style: t.heading.copyWith(color: ink.textSecondary),
                ),
              ])),
              const SizedBox(height: Gap.l),
              _Bar(
                total: p.total,
                earned: p.earned,
                studying: p.studying,
                done: ink.textPrimary,
                pending: ink.textPrimary.withValues(alpha: 0.4),
                track: ink.textPrimary.withValues(alpha: 0.12),
                height: 8,
              ),
              if (p.studying > 0) ...[
                const SizedBox(height: Gap.s),
                Text(l10n.creditStudying(_credits(p.studying)), style: t.rowMeta.copyWith(color: ink.textSecondary)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 一类一行：名字、「已修 / 要求」、一条进度；点开列出这一类的课。
class _Row extends StatefulWidget {
  const _Row({required this.row});

  final ProgressRow row;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final r = widget.row;
    final met = r.minimum > 0 && r.earned >= r.minimum;
    final name = r.names.isEmpty ? l10n.creditOutsidePlan : r.names.join('、');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(name, style: t.rowTitle)),
                    if (met) ...[
                      Icon(Icons.check_rounded, size: 18, color: c.positive),
                      const SizedBox(width: Gap.xs),
                    ],
                    Text(
                      r.minimum > 0 ? '${_credits(r.earned)} / ${_credits(r.minimum)}' : _credits(r.earned),
                      style: t.figureS.copyWith(color: met ? c.positive : c.textPrimary),
                    ),
                    const SizedBox(width: Gap.xs),
                    AnimatedRotation(
                      turns: _open ? 0.5 : 0,
                      duration: Motion.of(context, _open ? Motion.enter : Motion.exit),
                      curve: Motion.enterCurve,
                      child: Icon(Icons.expand_more_rounded, size: 20, color: c.textTertiary),
                    ),
                  ],
                ),
                if (r.minimum > 0) ...[
                  const SizedBox(height: Gap.s),
                  _Bar(
                    total: r.minimum,
                    earned: r.earned,
                    studying: r.studying,
                    done: met ? c.positive : c.textPrimary,
                    // 在修比已修浅得多、又比底槽深：三段一眼分得开。
                    pending: c.textPrimary.withValues(alpha: 0.22),
                    track: c.surfaceMuted,
                    height: 4,
                  ),
                ],
              ],
            ),
          ),
        ),
        RucExpand(
          open: _open,
          builder: (context) => Padding(
            padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
            child: Column(
              children: [
                // 修过、在修的排在前面：一类里常有十几门可选，要找的是自己那几门。
                for (final state in [CourseState.earned, CourseState.studying, CourseState.open])
                  for (final course in r.courses.where((x) => x.state == state))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            course.name,
                            style: t.body.copyWith(
                              color: course.state == CourseState.open ? c.textSecondary : c.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: Gap.s),
                        if (course.state != CourseState.open) ...[
                          RucBadge(
                            label: course.state == CourseState.earned ? l10n.creditEarned : l10n.creditInProgress,
                          ),
                          const SizedBox(width: Gap.s),
                        ],
                        Text(l10n.creditUnit(_credits(course.credits)), style: t.rowMeta),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 进度条：已修实色，在修浅色接在后面，超出要求的部分不画。
class _Bar extends StatelessWidget {
  const _Bar({
    required this.total,
    required this.earned,
    required this.studying,
    required this.done,
    required this.pending,
    required this.track,
    required this.height,
  });

  final double total;
  final double earned;
  final double studying;
  final Color done;
  final Color pending;
  final Color track;
  final double height;

  @override
  Widget build(BuildContext context) {
    final a = (earned / total).clamp(0.0, 1.0);
    final b = ((earned + studying) / total).clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: SizedBox(
        height: height,
        // 刷新以后学分变了，两段从原来的长度走到新的长度。
        child: TweenAnimationBuilder<Offset>(
          tween: Tween(end: Offset(a, b)),
          duration: Motion.of(context, Motion.enter),
          curve: Motion.enterCurve,
          builder: (context, at, _) => Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: track),
              FractionallySizedBox(
                  alignment: Alignment.centerLeft, widthFactor: at.dy, child: ColoredBox(color: pending)),
              FractionallySizedBox(alignment: Alignment.centerLeft, widthFactor: at.dx, child: ColoredBox(color: done)),
            ],
          ),
        ),
      ),
    );
  }
}
