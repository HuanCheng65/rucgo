import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../reminders/reminder_plan.dart' show ReminderKind;
import '../../state/library.dart';
import '../../state/reminders.dart';
import '../../systems/library/library.dart';
import '../async_view.dart';
import '../format.dart';
import '../settings/reminders_page.dart';
import 'library_book_page.dart';
import 'library_history_page.dart';
import 'library_search_page.dart';
import 'renew.dart';

/// 图书馆：检索的入口，与在借的书。
///
/// 每本最要紧的是还剩几天，放在行首；三天以内用警示色。检索不用登录，所以在借的一块要
/// 登录时，上面的检索照样能用。
///
/// 顶栏右边的铃铛通往通知设置，进去后「图书到期前」那一行会闪一下，与考试安排页相同。
class LibraryPage extends ConsumerStatefulWidget {
  const LibraryPage({super.key});

  @override
  ConsumerState<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends ConsumerState<LibraryPage> {
  @override
  void initState() {
    super.initState();
    // 「今天」页在看着它，等这一帧建完再改。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) rememberLibraryUsed(ref);
    });
  }

  void _push(Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final remindersOn = ref.watch(reminderChoicesProvider).on[ReminderKind.library]!;
    final now = DateTime.now();

    return Scaffold(
      body: RucPage(
        title: l10n.libraryTitle,
        actions: [
          RucBarAction(
            icon: remindersOn ? Icons.notifications_active_rounded : Icons.notifications_none_rounded,
            tooltip: remindersOn ? l10n.libraryRemindersOn : l10n.libraryRemindersOff,
            onPressed: () => _push(const RemindersPage(focus: ReminderKind.library)),
          ),
          RucBarAction(
            icon: Icons.history_rounded,
            tooltip: l10n.libraryHistory,
            onPressed: () => _push(const LibraryHistoryPage()),
          ),
        ],
        onRefresh: () => ref.refresh(libraryLoansProvider.future),
        padding: const EdgeInsets.only(bottom: Gap.xxl),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageInset),
            child: RucPressScale(
              scale: 0.98,
              child: Material(
                color: c.surface,
                shape: rucShape(Radii.control),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _push(const LibrarySearchPage()),
                  child: SizedBox(
                    height: actionHeight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Gap.l),
                      child: Row(
                        children: [
                          Icon(Icons.search_rounded, size: 20, color: c.textSecondary),
                          const SizedBox(width: Gap.s),
                          Expanded(
                            child: Text(
                              l10n.librarySearchHint,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.rowTitle.copyWith(color: c.textTertiary),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: Gap.xl),
          RucAsync(
            value: ref.watch(libraryLoansProvider),
            onRetry: () => ref.invalidate(libraryLoansProvider),
            data: (all) => RucSwitcher(
              child: all.loans.isEmpty
                  ? RucMessage(text: l10n.libraryNoLoans)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(pageInset + Gap.xs, 0, pageInset + Gap.xs, Gap.s),
                          child: Row(
                            children: [
                              Expanded(child: Text(l10n.libraryOnLoan(all.loans.length), style: t.label)),
                              if (all.remaining case final left?)
                                Text(l10n.libraryRemaining(left),
                                    style: t.label.copyWith(fontWeight: FontWeight.w400)),
                            ],
                          ),
                        ),
                        // 还了的从原位收起。
                        RucColumnChanges(
                          children: [
                            for (final (i, loan) in all.loans.indexed)
                              RucGroupedItem(
                                key: ValueKey(loan.loanId),
                                first: i == 0,
                                last: i == all.loans.length - 1,
                                child: _LoanRow(loan: loan, now: now),
                              ),
                          ],
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LoanRow extends StatelessWidget {
  const _LoanRow({required this.loan, required this.now});

  final LibraryLoan loan;
  final DateTime now;

  /// 剩这么多天以内用警示色。
  static const _soon = 3;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final due = loan.due;
    final days = due == null ? null : loan.daysLeft(now);
    final overdue = days != null && days < 0;
    final tone = days != null && days <= _soon ? c.warning : c.textPrimary;

    return Row(
      children: [
        Expanded(
          child: InkWell(
            onTap: loan.recordId.isEmpty
                ? null
                : () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => LibraryBookPage.ofLoan(loan))),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 76),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.m, Gap.m),
                child: Row(
                  children: [
                    if (days != null)
                      SizedBox(
                        width: 64,
                        // 续借以后天数滚上去。字号调大了排不下时缩一点，不截掉单位。
                        child: RucSwitcher(
                          alignment: Alignment.centerLeft,
                          child: days == 0
                              ? Text(l10n.agendaToday, style: t.heading.copyWith(color: tone))
                              : FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: RucNumberText(
                                    '${days.abs()}',
                                    value: days,
                                    style: t.figureL.copyWith(fontSize: 28, letterSpacing: 0, color: tone),
                                    suffix: ' ${l10n.libraryDaysUnit}',
                                    suffixStyle: t.rowMeta.copyWith(color: tone),
                                  ),
                                ),
                        ),
                      ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(loan.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.rowTitle),
                          if (due != null) ...[
                            const SizedBox(height: 2),
                            RucSwitcher(
                              fast: true,
                              alignment: Alignment.topLeft,
                              child: Text(
                                overdue
                                    ? l10n.libraryOverdueSince(formatNearDate(l10n, due, now: now))
                                    : l10n.libraryDue(formatNearDate(l10n, due, now: now)),
                                key: ValueKey((due, overdue)),
                                style: t.rowMeta.copyWith(color: overdue ? c.warning : null),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        RucSwitcher(
          alignment: Alignment.centerRight,
          child: loan.canRenew(now)
              ? Padding(
                  key: const ValueKey(#renew),
                  padding: const EdgeInsets.only(right: Gap.m),
                  child: RenewButton(loan: loan),
                )
              : loan.renewed
                  ? Padding(
                      key: const ValueKey(#renewed),
                      padding: const EdgeInsets.only(right: Gap.l),
                      child: Text(l10n.libraryRenewed, style: t.rowMeta.copyWith(color: c.textTertiary)),
                    )
                  : const SizedBox.shrink(),
        ),
      ],
    );
  }
}
