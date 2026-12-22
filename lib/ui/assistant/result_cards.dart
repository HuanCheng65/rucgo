import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';

import '../../agent/results.dart';
import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../mail/mail_draft_card.dart';
import '../card/card_format.dart';
import '../../miniapp/builder/app_build_card.dart';
import 'action_cards.dart';

/// 助手回复下方的原生卡片：课程、成绩、校园卡与电量，以及预约、取消、填表这几步的卡片；其余用文字答。
class ResultCard extends StatelessWidget {
  const ResultCard({super.key, required this.card});

  final AssistantCard card;

  @override
  Widget build(BuildContext context) => switch (card) {
        final CoursesCard card => _CoursesCard(card),
        final GradesCard card => _GradesCard(card),
        final BalanceCard card => _BalanceTiles(card),
        final SpaceBookedCard card => SpaceBookedView(card),
        final CancelBookingCard card => CancelBookingView(card),
        final PendingBookingCard card => PendingBookingView(card),
        final DeclarationCard card => DeclarationView(card),
        final PendingActionCard card => PendingActionView(card),
        final TaskConfirmCard card => TaskConfirmView(card),
        final ActionResultCard card => ActionResultView(card),
        final RepairFillCard card => RepairFillView(card),
        final TaskCard card => TaskCardView(card),
        final HallFillCard card => HallFillView(card),
        final MailDraftCard card => MailDraftView(card),
        LocationOffCard() => const LocationOffView(),
        final AppBuildCard card => AppBuildView(project: card.project, name: card.name),
      };
}

/// 卡片外壳：标题行用 [RucCard] 的写法，内容各自排。
class _Shell extends StatelessWidget {
  const _Shell({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => RucCard(title: title, child: child);
}

/// 一天的课：左边起止时刻，右边整块课程色。
class _CoursesCard extends StatelessWidget {
  const _CoursesCard(this.card);

  final CoursesCard card;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final hm = DateFormat.Hm();
    final title = [l10n.assistantCardDay(card.day, card.day), ...card.notes].join(' · ');
    final time = t.rowMeta.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return _Shell(
      title: title,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
        child: Column(
          children: [
            for (final course in card.courses)
              Padding(
                padding: const EdgeInsets.only(bottom: Gap.s),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 48,
                      child: Padding(
                        padding: const EdgeInsets.only(top: Gap.s),
                        child: Text('${hm.format(course.from)}\n${hm.format(course.to)}', style: time),
                      ),
                    ),
                    const SizedBox(width: Gap.s),
                    Expanded(
                      child: _CourseBlock(course: course, tint: course.tint == null ? null : c.courses[course.tint! % c.courses.length]),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CourseBlock extends StatelessWidget {
  const _CourseBlock({required this.course, required this.tint});

  final CourseEntry course;

  /// 本机还没有这门课的配色时用中性的淡底。
  final CourseTint? tint;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final fg = tint?.text ?? c.textPrimary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gap.m - 2, vertical: Gap.s),
      decoration: ShapeDecoration(color: tint?.surface ?? c.surfaceMuted, shape: rucShape(Radii.inner)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(course.name, style: t.rowTitle.copyWith(color: fg)),
          if (course.location.isNotEmpty) Text(course.location, style: t.rowMeta.copyWith(color: tint?.text ?? c.textSecondary)),
        ],
      ),
    );
  }
}

/// 一学期的成绩：课名与学分在左，分数用数字字体在右。
class _GradesCard extends StatelessWidget {
  const _GradesCard(this.card);

  final GradesCard card;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    String credits(num n) => n == n.roundToDouble() ? '${n.round()}' : '$n';
    return _Shell(
      title: card.term,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.xs, Gap.xl, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final row in card.rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Gap.xs + 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(row.course, style: t.rowTitle, maxLines: 2, overflow: TextOverflow.ellipsis),
                          Text(l10n.assistantCardCredits(credits(row.credits)), style: t.rowMeta),
                        ],
                      ),
                    ),
                    const SizedBox(width: Gap.m),
                    Text(row.score, style: t.figureM),
                  ],
                ),
              ),
            if (card.gpa case final String gpa)
              Padding(
                padding: const EdgeInsets.only(top: Gap.xs),
                child: Text(l10n.assistantCardGpa(gpa), style: t.rowMeta),
              ),
            if (card.pending.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: Gap.xs),
                child: Text(
                  (card.mayBeWithheld ? l10n.assistantCardPendingWithheld : l10n.assistantCardPending)(
                      card.pending.join(l10n.listSeparator)),
                  style: t.rowMeta,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 余额与电量：照「今天」页那两块磁贴的样子，余额一块人大红，电量一块电费色。
class _BalanceTiles extends StatelessWidget {
  const _BalanceTiles(this.card);

  final BalanceCard card;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    Widget tile({required Color bg, required Color fg, required String label, required Widget figure}) => Expanded(
          child: Container(
            constraints: const BoxConstraints(minHeight: 108),
            padding: const EdgeInsets.all(Gap.l),
            decoration: ShapeDecoration(color: bg, shape: rucShape(Radii.card)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(label, style: t.label.copyWith(color: fg), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: Gap.m),
                figure,
              ],
            ),
          ),
        );
    final balance = card.balance;
    final kwhValue = card.kwh;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (balance != null)
          tile(
            bg: c.cardSurface,
            fg: c.onCardSurface,
            label: l10n.assistantCardBalance,
            figure: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(yuanSign(balance), style: t.figureL.copyWith(color: c.onCardSurface)),
            ),
          ),
        if (balance != null && kwhValue != null) const SizedBox(width: Gap.m),
        if (kwhValue != null)
          tile(
            bg: c.electricity,
            fg: c.onElectricity,
            label: card.dorm ?? l10n.assistantCardPower,
            figure: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: FigureWithUnit(figure: kwh(kwhValue), unit: 'kWh', style: t.figureL, color: c.onElectricity),
            ),
          ),
      ],
    );
  }
}

/// 没有位置权限：一行说明，右边「前往设置」打开本应用的系统设置页。
class LocationOffView extends StatelessWidget {
  const LocationOffView({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return Container(
      decoration: ShapeDecoration(color: c.surface, shape: rucShape(Radii.card)),
      padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.s, Gap.s),
      child: Row(
        children: [
          Expanded(child: Text(l10n.locationOff, style: context.type.body)),
          RucTextButton(label: l10n.locationOpenSettings, onPressed: () => Geolocator.openAppSettings()),
        ],
      ),
    );
  }
}
