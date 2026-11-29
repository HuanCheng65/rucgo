import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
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
      children: [
        RucAsync(
          value: holder,
          onRetry: () => ref.invalidate(cardHolderProvider),
          data: (holder) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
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
              const SizedBox(height: Gap.xs),
              SheetMeta(holder.lost ? l10n.cardUnlossHint : l10n.cardLossHint),
              const SizedBox(height: Gap.xl),
              RucButton(
                label: holder.lost ? l10n.cardUnloss : l10n.cardLoss,
                primary: true,
                busy: busy,
                onPressed: () {
                  if (holder.lost) {
                    _done = l10n.cardUnlossDone;
                    submit(
                      context,
                      () => ref
                          .read(smartcardRepositoryProvider)
                          .cancelLoss(holder),
                    );
                  } else {
                    _report(context, holder);
                  }
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _report(BuildContext context, CardHolder holder) async {
    final l10n = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: dialog.colors.surface,
        title: Text(l10n.cardLossConfirmTitle, style: dialog.type.heading),
        content: Text(l10n.cardLossHint, style: dialog.type.body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.cardLossKeep),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.cardLoss),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    _done = l10n.cardLossDone;
    await submit(
      context,
      () => ref.read(smartcardRepositoryProvider).reportLoss(holder),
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
        const SizedBox(height: Gap.xl),
        SheetFooter(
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
      children: [
        RucAsync(
          value: quotas,
          onRetry: () => ref.invalidate(cardQuotasProvider),
          data: (quotas) => _form(context, quotas),
        ),
      ],
    );
  }

  Widget _form(BuildContext context, CardQuotas quotas) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final code = _code ?? quotas.card == null;
    final current = code ? quotas.code : quotas.card;
    if (current == null) {
      // 两样都没开通：学校没给可改的。
      return RucMessage(text: l10n.cardQuotaNone);
    }

    int? read(TextEditingController controller) {
      final text = controller.text.trim();
      if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(text)) return null;
      return parseYuan(text);
    }

    final per = read(_perPayment);
    final daily = read(_daily);
    final typed = _perPayment.text.isNotEmpty || _daily.text.isNotEmpty;
    final String? problem;
    if ((_perPayment.text.isNotEmpty && (per == null || per == 0)) ||
        (_daily.text.isNotEmpty && (daily == null || daily == 0))) {
      problem = l10n.netFeeInvalid;
    } else if ((per ?? 0) > quotaCap || (daily ?? 0) > quotaCap) {
      problem = l10n.cardQuotaOverCap;
    } else {
      problem = null;
    }
    final ready =
        typed &&
        per != null &&
        daily != null &&
        problem == null &&
        (!code || RegExp(r'^\d{6}$').hasMatch(_password.text));

    Widget figure(String label, int cents) => Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            yuanSign(cents),
            style: t.figureL.copyWith(color: c.textPrimary),
          ),
          SheetMeta(label),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (quotas.card != null && quotas.code != null) ...[
          SheetOptionGrid(
            columns: 2,
            children: [
              SheetOption(
                label: l10n.quotaPhysical,
                selected: !code,
                onTap: busy ? null : () => setState(() => _code = false),
              ),
              SheetOption(
                label: l10n.quotaCode,
                selected: code,
                onTap: busy ? null : () => setState(() => _code = true),
              ),
            ],
          ),
          const SizedBox(height: Gap.xl),
        ],
        Row(
          children: [
            figure(l10n.quotaPerPayment, current.perPayment),
            figure(l10n.quotaDaily, current.daily),
          ],
        ),
        const SizedBox(height: Gap.xl),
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
        if (code) ...[
          const SizedBox(height: Gap.s),
          SheetField(
            controller: _password,
            hint: l10n.topUpPassword,
            enabled: !busy,
            obscure: true,
            maxLength: 6,
            onChanged: _redraw,
          ),
        ],
        const SizedBox(height: Gap.xl),
        SheetFooter(
          problem: problem,
          button: RucButton(
            label: l10n.cardQuotaTitle,
            primary: true,
            busy: busy,
            onPressed: !ready
                ? null
                : () {
                    final quota = Quota(perPayment: per, daily: daily);
                    final password = _password.text;
                    final repo = ref.read(smartcardRepositoryProvider);
                    submit(
                      context,
                      () => code
                          ? repo.setCodeQuota(quotas, quota, password)
                          : repo.setCardQuota(quotas, quota),
                    );
                  },
          ),
        ),
      ],
    );
  }

  @override
  void afterSuccess(ProviderContainer container) =>
      container.invalidate(cardQuotasProvider);
}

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
