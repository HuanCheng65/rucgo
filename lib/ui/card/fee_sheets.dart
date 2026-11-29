import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'electricity_page.dart';
import 'trades_page.dart';

/// 缴电费：选电量，看清扣多少，确认后从校园卡余额扣。
///
/// 电量只能从网页的那几档里选（见 [electricityTopUps]），金额由电价算出，与网页
/// 一致。房间是学校那边绑定的宿舍，与电费页显示的是同一间。
class ElectricityPaySheet extends ConsumerStatefulWidget {
  const ElectricityPaySheet({
    super.key,
    required this.dorm,
    required this.power,
  });

  final MyDorm dorm;
  final Electricity power;

  static Future<void> open(
    BuildContext context,
    MyDorm dorm,
    Electricity power,
  ) => _openSheet(context, ElectricityPaySheet(dorm: dorm, power: power));

  @override
  ConsumerState<ElectricityPaySheet> createState() =>
      _ElectricityPaySheetState();
}

class _ElectricityPaySheetState extends ConsumerState<ElectricityPaySheet>
    with _FeeFlow {
  int? _kwh;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final room = dormLabel(widget.dorm);
    final kwh = _kwh;
    final cost = kwh == null ? null : electricityCost(widget.power, kwh);

    return _SheetFrame(
      busy: paying,
      title: l10n.powerPay,
      subtitle: room,
      outcome: outcome(
        context,
        paidDetail: kwh == null || cost == null
            ? ''
            : '${l10n.powerPaidDetail(room, '$kwh', yuanSign(cost))}\n'
                  '${l10n.powerPaidDelay}',
      ),
      children: [
        _Amount(cents: cost),
        const SizedBox(height: Gap.xl),
        Padding(
          padding: const EdgeInsets.only(left: Gap.xs, bottom: Gap.m - 2),
          child: Text(l10n.powerTopUp, style: t.label),
        ),
        GridView.count(
          crossAxisCount: 5,
          mainAxisSpacing: 6,
          crossAxisSpacing: 6,
          childAspectRatio: 1.5,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (final option in electricityTopUps)
              _Option(
                label: '$option',
                selected: option == kwh,
                onTap: paying ? null : () => setState(() => _kwh = option),
              ),
          ],
        ),
        const SizedBox(height: Gap.l),
        _PayButton(
          cents: cost,
          paying: paying,
          color: c.textSecondary,
          onPay: (cost) => pay(
            context,
            confirmTitle: l10n.powerPay,
            confirmBody: l10n.powerPayConfirm(room, '${kwh!}', yuanSign(cost)),
            run: () => ref
                .read(smartcardRepositoryProvider)
                .payElectricity(widget.dorm, kwh: kwh, cents: cost),
          ),
        ),
      ],
    );
  }
}

/// 缴网费：给自己的上网账号充值，从校园卡余额扣。
///
/// 网页上账号一栏不让改，只能给自己充；金额自由填，单笔不超过 500 元。学校查不
/// 到网费余额，这里也就不显示。
class NetFeeSheet extends ConsumerStatefulWidget {
  const NetFeeSheet({super.key});

  static Future<void> open(BuildContext context) =>
      _openSheet(context, const NetFeeSheet());

  @override
  ConsumerState<NetFeeSheet> createState() => _NetFeeSheetState();
}

class _NetFeeSheetState extends ConsumerState<NetFeeSheet> with _FeeFlow {
  static const _presets = [10, 20, 30, 50, 100];

  final _input = TextEditingController();

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  /// 输入框里的金额，单位分。空着为 null；填的不是金额抛 [FormatException]。
  int? _cents() {
    final text = _input.text.trim();
    if (text.isEmpty) return null;
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(text)) {
      throw const FormatException('不是金额');
    }
    return parseYuan(text);
  }

  void _preset(int yuan) {
    _input.text = '$yuan';
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final account = ref.watch(cardAccountProvider).value?.serial;

    int? cents;
    var invalid = false;
    try {
      cents = _cents();
      invalid = cents == 0;
    } on FormatException {
      invalid = true;
    }

    return _SheetFrame(
      busy: paying,
      title: l10n.netFeeTitle,
      subtitle: account == null ? null : l10n.netFeeAccount(account),
      outcome: outcome(
        context,
        paidDetail: cents == null ? '' : yuanSign(cents),
      ),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text('¥', style: t.figureL.copyWith(color: c.textPrimary)),
            const SizedBox(width: Gap.xs),
            Expanded(
              child: TextField(
                controller: _input,
                enabled: !paying,
                onChanged: (_) => setState(() {}),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[\d.]')),
                ],
                style: t.figureXL.copyWith(color: c.textPrimary),
                decoration: InputDecoration.collapsed(
                  hintText: l10n.netFeeOther,
                  hintStyle: t.heading.copyWith(color: c.textTertiary),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: Gap.l),
        Wrap(
          spacing: Gap.s,
          runSpacing: Gap.s,
          children: [
            for (final yuan in _presets)
              RucChip(
                label: '¥$yuan',
                selected: cents == yuan * 100,
                onPressed: paying ? () {} : () => _preset(yuan),
              ),
          ],
        ),
        const SizedBox(height: Gap.l),
        _PayButton(
          // 确认框要写明给哪个账号充，账号取到之前不让交。
          cents: invalid || account == null ? null : cents,
          paying: paying,
          color: c.textSecondary,
          invalidText: invalid ? l10n.netFeeInvalid : null,
          onPay: (cents) => pay(
            context,
            confirmTitle: l10n.netFeeTitle,
            confirmBody: l10n.netFeeConfirm(account!, yuanSign(cents)),
            run: () => ref.read(smartcardRepositoryProvider).payNetFee(cents),
          ),
        ),
      ],
    );
  }
}

Future<void> _openSheet(BuildContext context, Widget sheet) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      // 不能拖下去关：拖动关面板不经过 PopScope，交费中途被拖走，结局（包括「未收到
      // 结果」）就没人看见了。不在交费时，点面板外或返回照样能关。
      enableDrag: false,
      backgroundColor: context.colors.surface,
      builder: (_) => sheet,
    );

/// 缴费的结局。没交过为 null。
sealed class _Outcome {
  const _Outcome();
}

class _Paid extends _Outcome {
  const _Paid();
}

/// 学校明说没扣。[message] 是学校的原话。
class _Refused extends _Outcome {
  const _Refused(this.message);
  final String message;
}

/// 扣款请求发出了，结果不明。
class _Unknown extends _Outcome {
  const _Unknown();
}

/// 扣款之前就失败了（断网、建订单的回包认不出），确定没扣钱。
class _Failed extends _Outcome {
  const _Failed(this.error);
  final Object error;
}

/// 两张缴费面板共用的流程：确认 → 交 → 按结局显示。
mixin _FeeFlow<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  bool paying = false;
  _Outcome? _outcome;

  Future<void> pay(
    BuildContext context, {
    required String confirmTitle,
    required String confirmBody,
    required Future<void> Function() run,
  }) async {
    final l10n = L10n.of(context);
    // 钱可能动了：不论结局如何，余额、流水、账单都作废重取。面板可能已经关了，
    // 所以先拿住容器。
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: dialog.colors.surface,
        title: Text(confirmTitle, style: dialog.type.heading),
        content: Text(confirmBody, style: dialog.type.body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.feeKeep),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.feePay),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => paying = true);
    _Outcome result;
    try {
      await run();
      result = const _Paid();
    } on SmartcardRefused catch (e) {
      result = _Refused(e.message);
    } on FeeOutcomeUnknown {
      result = const _Unknown();
    } on SessionExpired catch (e) {
      // 确定没扣钱。登录回来停在原处，再点一次即可。
      invalidateBalance(container);
      if (!mounted) return;
      setState(() => paying = false);
      await signIn(this.context, ref, e.system);
      return;
    } catch (e) {
      result = _Failed(e);
    }
    invalidateBalance(container);
    container.invalidate(dormPowerProvider);
    if (!mounted) return;
    setState(() {
      paying = false;
      _outcome = result;
    });
  }

  /// 有结局时代替面板内容显示的那一块；还没交时为 null。
  Widget? outcome(BuildContext context, {required String paidDetail}) {
    final l10n = L10n.of(context);
    void close() => Navigator.of(context).pop();
    void back() => setState(() => _outcome = null);
    return switch (_outcome) {
      null => null,
      _Paid() => RucMessage(
        icon: Icons.check_circle_outline_rounded,
        text: l10n.feePaid,
        detail: paidDetail,
        actionLabel: l10n.actionDone,
        onAction: close,
      ),
      _Refused(:final message) => RucMessage(
        icon: Icons.error_outline_rounded,
        text: l10n.feeNotCharged,
        detail: message,
        actionLabel: l10n.actionBack,
        onAction: back,
      ),
      _Unknown() => RucMessage(
        icon: Icons.help_outline_rounded,
        text: l10n.feeUnknown,
        detail: l10n.feeUnknownDetail,
        actionLabel: l10n.feeViewTrades,
        onAction: () {
          final navigator = Navigator.of(context);
          navigator.pop();
          navigator.push(
            MaterialPageRoute<void>(builder: (_) => const TradesPage()),
          );
        },
      ),
      _Failed(:final error) => RucFailure(error: error, onRetry: back),
    };
  }
}

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({
    required this.busy,
    required this.title,
    required this.subtitle,
    required this.outcome,
    required this.children,
  });

  /// 正在交费。这时不让关面板：结局要留在这里给人看。
  final bool busy;

  final String title;
  final String? subtitle;

  /// 有结局时整块换成它。
  final Widget? outcome;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final subtitle = this.subtitle;
    return PopScope(
      canPop: !busy,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            Gap.xl,
            Gap.xl,
            Gap.xl,
            Gap.xl + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: t.heading),
              if (subtitle != null) ...[
                const SizedBox(height: Gap.xs),
                Text(subtitle, style: t.body.copyWith(color: c.textSecondary)),
              ],
              const SizedBox(height: Gap.xl),
              ...switch (outcome) {
                final shown? => [shown],
                null => children,
              },
            ],
          ),
        ),
      ),
    );
  }
}

/// 要扣的钱，这一屏的主角。还没选时是灰的 ¥0.00。
class _Amount extends StatelessWidget {
  const _Amount({required this.cents});

  final int? cents;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Text(
      yuanSign(cents ?? 0),
      style: t.figureXL.copyWith(
        color: cents == null ? c.textTertiary : c.textPrimary,
      ),
    );
  }
}

/// 余额一行加缴费按钮。余额不够、超过单笔上限时按钮不可点，并说明原因。
class _PayButton extends ConsumerWidget {
  const _PayButton({
    required this.cents,
    required this.paying,
    required this.color,
    required this.onPay,
    this.invalidText,
  });

  final int? cents;
  final bool paying;
  final Color color;
  final void Function(int cents) onPay;

  /// 输入的不是金额时的提示。
  final String? invalidText;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final balance = ref.watch(cardAccountProvider).value?.balance;
    final cents = this.cents;

    final String? problem =
        invalidText ??
        switch (cents) {
          null => null,
          final x when x > feeCap => l10n.feeOverCap,
          final x when balance != null && x > balance => l10n.feeInsufficient,
          _ => null,
        };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          problem ??
              (balance == null ? '' : l10n.feeBalance(yuanSign(balance))),
          style: t.rowMeta.copyWith(color: problem == null ? color : c.warning),
        ),
        const SizedBox(height: Gap.m - 2),
        RucButton(
          label: cents == null || problem != null
              ? l10n.feePay
              : l10n.feePayAmount(yuanSign(cents)),
          primary: true,
          busy: paying,
          onPressed: cents == null || problem != null
              ? null
              : () => onPay(cents),
        ),
      ],
    );
  }
}

/// 电量的一档。与选宿舍的格子同一种样子。
class _Option extends StatelessWidget {
  const _Option({required this.label, required this.selected, this.onTap});

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Material(
      color: selected ? c.textPrimary : c.surfaceMuted,
      shape: rucShape(Radii.control),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Center(
          child: Text(
            label,
            style: t.figureS.copyWith(
              color: selected ? c.surface : c.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
