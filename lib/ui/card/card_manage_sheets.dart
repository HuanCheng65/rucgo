import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/campus_actions.dart';
import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import '../failure.dart';
import 'card_format.dart';
import 'card_sheet.dart';

/// 挂失与解挂，一个入口。
///
/// 网页分成两页，点进去只有按钮不一样；这里看卡现在的状态，只给该做的那一个。
class CardLossSheet extends ConsumerStatefulWidget {
  const CardLossSheet({super.key});

  static Future<void> open(BuildContext context) =>
      openCardSheet(context, const CardLossSheet());

  @override
  ConsumerState<CardLossSheet> createState() => _CardLossSheetState();
}

class _CardLossSheetState extends ConsumerState<CardLossSheet> with _Submit {
  /// 办成以后显示的那句。按按下的是哪个定，不按重取回来的状态定：重取的途中
  /// 状态还是旧的。
  String _done = '';

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final holder = ref.watch(cardHolderProvider);
    final lost = holder.value?.lost ?? false;

    return CardSheetFrame(
      busy: busy,
      title: lost ? l10n.cardUnloss : l10n.cardLoss,
      subtitle: null,
      outcome: outcome(context, done: _done),
      action: switch (holder.value) {
        null => null,
        final holder => RucButton(
          label: holder.lost ? l10n.cardUnloss : l10n.cardLoss,
          primary: true,
          busy: busy,
          onPressed: () {
            if (holder.lost) {
              _done = l10n.cardUnlossDone;
              submit(
                context,
                () => ref.read(campusActionsProvider).cancelCardLoss(holder),
              );
            } else {
              _report(context, holder);
            }
          },
        ),
      },
      children: [
        RucAsync(
          value: holder,
          onRetry: () => ref.invalidate(cardHolderProvider),
          data: (holder) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: sheetTextInset,
                child: Row(
                  children: [
                    Icon(
                      holder.lost
                          ? Icons.block_rounded
                          : Icons.check_circle_rounded,
                      color: holder.lost ? c.warning : c.positive,
                      size: 28,
                    ),
                    const SizedBox(width: Gap.s),
                    Text(holder.status, style: t.pageTitle),
                  ],
                ),
              ),
              const SizedBox(height: Gap.xs),
              SheetMeta(holder.lost ? l10n.cardUnlossHint : l10n.cardLossHint),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _report(BuildContext context, CardHolder holder) async {
    final l10n = L10n.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.cardLossConfirmTitle,
      body: l10n.cardLossHint,
      confirm: l10n.cardLoss,
      dismiss: l10n.cardLossKeep,
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    _done = l10n.cardLossDone;
    await submit(
      context,
      () => ref.read(campusActionsProvider).reportCardLoss(holder),
    );
  }

  @override
  void afterSuccess(ProviderContainer container) {
    container
      ..invalidate(cardHolderProvider)
      ..invalidate(cardAccountProvider);
  }
}

/// 改校园卡密码：网页只要新密码，输两遍对上即可。
class CardPasswordSheet extends ConsumerStatefulWidget {
  const CardPasswordSheet({super.key});

  static Future<void> open(BuildContext context) =>
      openCardSheet(context, const CardPasswordSheet());

  @override
  ConsumerState<CardPasswordSheet> createState() => _CardPasswordSheetState();
}

class _CardPasswordSheetState extends ConsumerState<CardPasswordSheet>
    with _Submit {
  final _password = TextEditingController();
  final _again = TextEditingController();

  @override
  void dispose() {
    _password.dispose();
    _again.dispose();
    super.dispose();
  }

  void _redraw() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final password = _password.text;
    final again = _again.text;
    final complete = RegExp(r'^\d{6}$').hasMatch(password);
    final problem = again.length == 6 && again != password
        ? l10n.cardPasswordMismatch
        : null;

    return CardSheetFrame(
      busy: busy,
      title: l10n.cardPasswordTitle,
      subtitle: null,
      outcome: outcome(context, done: l10n.cardPasswordDone),
      action: SheetFooter(
        problem: problem,
        button: RucButton(
          label: l10n.cardPasswordTitle,
          primary: true,
          busy: busy,
          onPressed: complete && again == password
              ? () => submit(
                  context,
                  () => ref
                      .read(smartcardRepositoryProvider)
                      .changeCardPassword(password),
                )
              : null,
        ),
      ),
      children: [
        SheetField(
          controller: _password,
          hint: l10n.cardPasswordNew,
          enabled: !busy,
          obscure: true,
          maxLength: 6,
          onChanged: _redraw,
        ),
        const SizedBox(height: Gap.s),
        SheetField(
          controller: _again,
          hint: l10n.cardPasswordAgain,
          enabled: !busy,
          obscure: true,
          maxLength: 6,
          onChanged: _redraw,
        ),
      ],
    );
  }
}

/// 改消费限额：实体卡与校园码各一套，单次与每日两个数。校园码那套要校园卡密码，
/// 实体卡不要，都照网页。
class CardQuotaSheet extends ConsumerStatefulWidget {
  const CardQuotaSheet({super.key});

  static Future<void> open(BuildContext context) =>
      openCardSheet(context, const CardQuotaSheet());

  @override
  ConsumerState<CardQuotaSheet> createState() => _CardQuotaSheetState();
}

class _CardQuotaSheetState extends ConsumerState<CardQuotaSheet> with _Submit {
  final _perPayment = TextEditingController();
  final _daily = TextEditingController();
  final _password = TextEditingController();

  /// 改的是校园码（否则是实体卡）。
  bool? _code;

  @override
  void initState() {
    super.initState();
    // 取到限额时把现在的两个数填进框里：多半只改其中一个。
    ref.listenManual(cardQuotasProvider, (_, next) {
      if (_perPayment.text.isNotEmpty || _daily.text.isNotEmpty) return;
      if (next.value case final quotas?) _fill(_current(quotas));
    }, fireImmediately: true);
  }

  Quota? _current(CardQuotas quotas) =>
      _code ?? quotas.card == null ? quotas.code : quotas.card;

  void _fill(Quota? quota) {
    if (quota == null) return;
    _perPayment.text = yuanInput(quota.perPayment);
    _daily.text = yuanInput(quota.daily);
  }

  @override
  void dispose() {
    for (final c in [_perPayment, _daily, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  void _redraw() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final quotas = ref.watch(cardQuotasProvider);
    return CardSheetFrame(
      busy: busy,
      title: l10n.cardQuotaTitle,
      subtitle: null,
      outcome: outcome(context, done: l10n.cardQuotaDone),
      action: switch (quotas.value) {
        final quotas? when _check(l10n, quotas) != null =>
          _footer(context, quotas, _check(l10n, quotas)!),
        _ => null,
      },
      children: [
        RucAsync(
          value: quotas,
          onRetry: () => ref.invalidate(cardQuotasProvider),
          data: (quotas) => _form(context, quotas),
        ),
      ],
    );
  }

  /// 改的是哪一套、填的两个数、有什么问题或还差什么。两样都没开通（学校没给可改的）时为
  /// null。
  _QuotaCheck? _check(L10n l10n, CardQuotas quotas) {
    final code = _code ?? quotas.card == null;
    final current = _current(quotas);
    if (current == null) return null;

    int? read(TextEditingController controller) {
      final text = controller.text.trim();
      if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(text)) return null;
      return parseYuan(text);
    }

    final per = read(_perPayment);
    final daily = read(_daily);
    final String? problem;
    if ((_perPayment.text.isNotEmpty && (per == null || per == 0)) ||
        (_daily.text.isNotEmpty && (daily == null || daily == 0))) {
      problem = l10n.netFeeInvalid;
    } else if ((per ?? 0) > quotaCap || (daily ?? 0) > quotaCap) {
      problem = l10n.cardQuotaOverCap;
    } else {
      problem = null;
    }
    final quota = per != null && daily != null
        ? Quota(perPayment: per, daily: daily)
        : null;
    final String? missing;
    if (quota == null) {
      missing = l10n.cardQuotaNeed;
    } else if (per == current.perPayment && daily == current.daily) {
      missing = l10n.cardQuotaSame;
    } else if (code && !RegExp(r'^\d{6}$').hasMatch(_password.text)) {
      missing = l10n.feeNeedPassword;
    } else {
      missing = null;
    }
    return (
      code: code,
      current: current,
      quota: quota,
      problem: problem,
      missing: missing,
    );
  }

  Widget _form(BuildContext context, CardQuotas quotas) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final check = _check(l10n, quotas);
    if (check == null) return RucMessage(text: l10n.cardQuotaNone);
    final (:code, :current, quota: _, problem: _, missing: _) = check;

    Widget figure(String label, int cents) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: sheetTextInset,
            child: RucNumberText(
              yuanSign(cents),
              value: cents,
              style: t.figureL.copyWith(color: c.textPrimary),
            ),
          ),
          SheetMeta(label),
        ],
      ),
    );

    void pick(bool next) {
      HapticFeedback.selectionClick();
      if (next == check.code) return;
      setState(() => _code = next);
      _fill(_current(quotas));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (quotas.card != null && quotas.code != null)
          RucSheetGroup(
            children: [
              RucSheetOption(
                label: l10n.quotaPhysical,
                selected: !code,
                onTap: busy ? null : () => pick(false),
              ),
              RucSheetOption(
                label: l10n.quotaCode,
                selected: code,
                onTap: busy ? null : () => pick(true),
              ),
            ],
          ),
        Row(
          children: [
            figure(l10n.quotaPerPayment, current.perPayment),
            figure(l10n.quotaDaily, current.daily),
          ],
        ),
        const SizedBox(height: Gap.l),
        SheetLabel(l10n.cardQuotaNew),
        Row(
          children: [
            Expanded(
              child: SheetField(
                controller: _perPayment,
                hint: l10n.quotaPerPayment,
                enabled: !busy,
                decimal: true,
                maxLength: 8,
                onChanged: _redraw,
              ),
            ),
            const SizedBox(width: Gap.s),
            Expanded(
              child: SheetField(
                controller: _daily,
                hint: l10n.quotaDaily,
                enabled: !busy,
                decimal: true,
                maxLength: 8,
                onChanged: _redraw,
              ),
            ),
          ],
        ),
        RucExpand(
          open: code,
          builder: (_) => Padding(
            padding: const EdgeInsets.only(top: Gap.s),
            child: SheetField(
              controller: _password,
              hint: l10n.topUpPassword,
              enabled: !busy,
              obscure: true,
              maxLength: 6,
              onChanged: _redraw,
            ),
          ),
        ),
      ],
    );
  }

  Widget _footer(BuildContext context, CardQuotas quotas, _QuotaCheck check) {
    final l10n = L10n.of(context);
    final (:code, current: _, :quota, :problem, :missing) = check;
    return SheetFooter(
      problem: problem,
      missing: missing,
      button: RucButton(
        label: l10n.cardQuotaTitle,
        primary: true,
        busy: busy,
        onPressed: problem != null || missing != null
            ? null
            : () {
                final password = _password.text;
                final repo = ref.read(smartcardRepositoryProvider);
                submit(
                  context,
                  () => code
                      ? repo.setCodeQuota(quotas, quota!, password)
                      : repo.setCardQuota(quotas, quota!),
                );
              },
      ),
    );
  }

  @override
  void afterSuccess(ProviderContainer container) =>
      container.invalidate(cardQuotasProvider);
}

typedef _QuotaCheck = ({
  bool code,
  Quota current,

  /// 填的两个数；有一个空着或不是金额时为 null。
  Quota? quota,
  String? problem,

  /// 按钮为什么还按不下去：没填完，或者没改动。
  String? missing,
});

/// 三张面板共用的提交：发一次，按结局显示。都不动钱，失败了可以再来。
mixin _Submit<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  bool busy = false;

  /// 办成了为 true；学校拒绝时是原话；别的失败是错误对象。没办过为 null。
  Object? _result;

  /// 办成以后要作废的数据。
  void afterSuccess(ProviderContainer container) {}

  Future<void> submit(BuildContext context, Future<void> Function() run) async {
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => busy = true);
    Object result;
    try {
      await run();
      result = true;
      afterSuccess(container);
    } on SmartcardRefused catch (e) {
      result = e;
    } on ActionDeclined {
      if (mounted) setState(() => busy = false);
      return;
    } on SessionExpired catch (e) {
      if (!mounted) return;
      setState(() => busy = false);
      await signIn(this.context, ref, e.system);
      return;
    } catch (e) {
      result = e;
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      _result = result;
    });
  }

  Widget? outcome(BuildContext context, {required String done}) {
    final l10n = L10n.of(context);
    void back() => setState(() => _result = null);
    return switch (_result) {
      null => null,
      true => RucMessage(
        icon: Icons.check_circle_outline_rounded,
        text: done,
        actionLabel: l10n.actionDone,
        onAction: () => Navigator.of(context).pop(),
      ),
      SmartcardRefused(:final message) => RucMessage(
        icon: Icons.error_outline_rounded,
        text: message,
        actionLabel: l10n.actionBack,
        onAction: back,
      ),
      final error => RucFailure(error: error, onRetry: back),
    };
  }
}
