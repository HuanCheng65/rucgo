import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../state/library.dart';
import '../../systems/library/library.dart';
import '../failure.dart';
import '../school_action.dart';
import '../format.dart';

/// 一本书的「续借」。先弹确认，写明新旧两个应还日期：续借从今天重新算，借来不久就续，延不了
/// 几天，而每本只有一次。
///
/// 放在列表行里是浅灰底的小按钮，[primary] 是详情页在借那张卡上的黑键。
class RenewButton extends ConsumerStatefulWidget {
  const RenewButton({super.key, required this.loan, this.primary = false});

  final LibraryLoan loan;
  final bool primary;

  @override
  ConsumerState<RenewButton> createState() => _RenewButtonState();
}

class _RenewButtonState extends ConsumerState<RenewButton> {
  bool _busy = false;

  Future<void> _renew() async {
    final l10n = L10n.of(context);
    final loan = widget.loan;
    final now = DateTime.now();
    final until = loan.renewedUntil(now);
    final go = await showRucConfirm(
      context,
      title: l10n.libraryRenew,
      body: l10n.libraryRenewBody(loan.title),
      content: until == null
          ? null
          : _Dates(from: formatNearDate(l10n, loan.due!, now: now), to: formatNearDate(l10n, until, now: now)),
      confirm: l10n.libraryRenew,
      dismiss: l10n.actionCancel,
    );
    if (go && mounted) await _send();
  }

  Future<void> _send() async {
    final l10n = L10n.of(context);
    final loan = widget.loan;
    final now = DateTime.now();
    setState(() => _busy = true);
    // 续完这个按钮就不在了（换成「已续借」），提示条与重取不靠它。
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    final sent = await guardSignedIn(context, ref, () => container.read(libraryRepositoryProvider).renew(loan));
    // 没续成也重取：可能在别处续过、还过。
    container.invalidate(libraryLoansProvider);
    final loans = await AsyncValue.guard(() => container.read(libraryLoansProvider.future));
    final after = loans.value?.loans.where((l) => l.loanId == loan.loanId).firstOrNull;
    // 续成了，这个按钮正在淡出：转圈留着，不在淡出的途中变回「续借」。
    final leaving = loans.hasValue && !(after?.canRenew(now) ?? false);
    if (mounted && !leaving) setState(() => _busy = false);
    switch (sent) {
      case AsyncError(error: ActionDeclined()):
        break;
      case AsyncError(:final error):
        if (!mounted) return;
        await showRucNotice(
          context,
          title: l10n.libraryRenewFailed,
          body: isOffline(error) ? l10n.stateOffline : errorReason(l10n, error),
          close: l10n.actionGotIt,
        );
      default:
        final due = after?.due;
        messenger.showRucSnackBar(
            due == null ? l10n.libraryRenewed : l10n.libraryRenewedTo(formatNearDate(l10n, due, now: now)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final primary = widget.primary;
    final ink = primary ? c.surface : c.textPrimary;
    return Semantics(
      button: true,
      label: l10n.libraryRenewBook(widget.loan.title),
      excludeSemantics: true,
      onTap: _busy ? null : _renew,
      child: RucPressScale(
        scale: 0.96,
        enabled: !_busy,
        // 小的看上去 36 高，上下各让出一点，点得着的有 44。
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _busy ? null : _renew,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: primary ? 0 : Gap.xs),
            child: Container(
              height: primary ? 44 : 36,
              constraints: BoxConstraints(minWidth: primary ? 72 : 60),
              padding: EdgeInsets.symmetric(horizontal: primary ? Gap.xl : Gap.m),
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: primary ? c.textPrimary : c.surfaceMuted,
                shape: rucShape(primary ? Radii.concentric(Radii.card, Gap.s) : Radii.inner),
              ),
              child: RucSwitcher(
                fast: true,
                alignment: Alignment.center,
                child: _busy
                    ? RucSpinner(key: const ValueKey('busy'), size: 16, color: ink)
                    : Text(l10n.libraryRenew,
                        key: const ValueKey('idle'),
                        style: (primary ? context.type.button : context.type.action).copyWith(color: ink)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Dates extends StatelessWidget {
  const _Dates({required this.from, required this.to});

  final String from;
  final String to;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: Gap.m,
      children: [
        Text(from, style: t.heading.copyWith(color: c.textTertiary)),
        Icon(Icons.arrow_forward_rounded, size: 18, color: c.textTertiary),
        Text(to, style: t.heading),
      ],
    );
  }
}
