import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import '../failure.dart';
import 'electricity_page.dart';
import 'card_format.dart';
import 'trades_page.dart';

// 缴电费、缴网费、充值三张面板长成一个样子，自上而下：
//
//   标题与一行说明（给谁、从哪张卡）
//   金额 —— 这一屏的主角，最大的字；下面一行小字交代它怎么来的
//   选择 —— 几档电量或金额，同一种格子
//   要填的（校园卡密码）
//   出问题时的一行提示，主按钮
//
// 交完之后整块换成结局（RucSwitcher 淡入淡出，面板高度跟着过渡）。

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
    final room = dormLabel(widget.dorm);
    final kwh = _kwh;
    final cost = kwh == null ? null : electricityCost(widget.power, kwh);
    final balance = ref.watch(cardAccountProvider).value?.balance;
    final problem = switch (cost) {
      final x? when balance != null && x > balance => l10n.feeInsufficient,
      _ => null,
    };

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
        _AmountFigure(cents: cost),
        const SizedBox(height: Gap.xs),
        _Meta(
          kwh == null
              ? l10n.powerPrice('${widget.power.pricePerKwh}')
              : l10n.powerPriceFor('$kwh', '${widget.power.pricePerKwh}'),
        ),
        const SizedBox(height: Gap.xl),
        _Label(l10n.powerTopUp),
        _OptionGrid(
          columns: 5,
          children: [
            for (final option in electricityTopUps)
              _Option(
                label: '$option',
                selected: option == kwh,
                onTap: paying ? null : () => setState(() => _kwh = option),
              ),
          ],
        ),
        const SizedBox(height: Gap.xl),
        _Footer(
          problem: problem,
          balance: balance,
          button: RucButton(
            label: cost == null || problem != null
                ? l10n.feePay
                : l10n.feePayAmount(yuanSign(cost)),
            primary: true,
            busy: paying,
            onPressed: cost == null || problem != null
                ? null
                : () => pay(
                    context,
                    confirmTitle: l10n.powerPay,
                    confirmBody: l10n.powerPayConfirm(
                      room,
                      '$kwh',
                      yuanSign(cost),
                    ),
                    run: () => ref
                        .read(smartcardRepositoryProvider)
                        .payElectricity(widget.dorm, kwh: kwh!, cents: cost),
                  ),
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
  static const _presets = [10, 20, 30, 50];

  final _amount = TextEditingController();

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final account = ref.watch(cardAccountProvider).value?.serial;
    final balance = ref.watch(cardAccountProvider).value?.balance;
    final entry = _AmountEntry.read(_amount);
    final problem = switch (entry) {
      _AmountEntry(invalid: true) => l10n.netFeeInvalid,
      _AmountEntry(cents: final x?) when x > feeCap => l10n.feeOverCap,
      _AmountEntry(cents: final x?) when balance != null && x > balance =>
        l10n.feeInsufficient,
      _ => null,
    };
    final cents = entry.cents;

    return _SheetFrame(
      busy: paying,
      title: l10n.netFeeTitle,
      subtitle: account == null ? null : l10n.netFeeAccount(account),
      outcome: outcome(
        context,
        paidDetail: cents == null ? '' : yuanSign(cents),
      ),
      children: [
        _AmountField(controller: _amount, enabled: !paying, onChanged: _redraw),
        const SizedBox(height: Gap.xl),
        _OptionGrid(
          columns: _presets.length,
          children: [
            for (final yuan in _presets)
              _Option(
                label: '¥$yuan',
                selected: cents == yuan * 100,
                onTap: paying ? null : () => _preset(yuan),
              ),
          ],
        ),
        const SizedBox(height: Gap.xl),
        _Footer(
          problem: problem,
          balance: balance,
          button: RucButton(
            label: cents == null || problem != null
                ? l10n.feePay
                : l10n.feePayAmount(yuanSign(cents)),
            primary: true,
            busy: paying,
            // 确认框要写明给哪个账号充，账号取到之前不让交。
            onPressed: cents == null || problem != null || account == null
                ? null
                : () => pay(
                    context,
                    confirmTitle: l10n.netFeeTitle,
                    confirmBody: l10n.netFeeConfirm(account, yuanSign(cents)),
                    run: () =>
                        ref.read(smartcardRepositoryProvider).payNetFee(cents),
                  ),
          ),
        ),
      ],
    );
  }

  void _redraw() => setState(() {});

  void _preset(int yuan) {
    HapticFeedback.selectionClick();
    _amount.text = '$yuan';
    setState(() {});
  }
}

/// 充值：从登记在校园卡上的工行或中行卡转入，要校园卡密码。
///
/// 照网页的「银校转账」。还没登记银行卡时先在这里登记（网页的「绑定银行卡」，只
/// 交卡号，不要密码也不发验证码）。用微信支付充值只能在学校的小程序里做，App 拉
/// 不起小程序，面板底下用一句话指过去。
class TopUpSheet extends ConsumerStatefulWidget {
  const TopUpSheet({super.key});

  static Future<void> open(BuildContext context) =>
      _openSheet(context, const TopUpSheet());

  @override
  ConsumerState<TopUpSheet> createState() => _TopUpSheetState();
}

class _TopUpSheetState extends ConsumerState<TopUpSheet> with _FeeFlow {
  static const _presets = [50, 100, 150, 200];

  final _amount = TextEditingController();
  final _password = TextEditingController();
  final _number = TextEditingController();
  final _numberAgain = TextEditingController();

  /// 正在更换银行卡。没登记过时不看它，直接是登记的样子。
  bool _changing = false;
  bool _savingCard = false;
  Bank? _bank;

  @override
  void dispose() {
    for (final c in [_amount, _password, _number, _numberAgain]) {
      c.dispose();
    }
    super.dispose();
  }

  void _redraw() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final cards = ref.watch(bankCardsProvider).value;
    final binding = cards != null && (cards.numbers.isEmpty || _changing);
    final bank = cards == null || cards.numbers.isEmpty
        ? null
        : cards.numbers.containsKey(_bank)
        ? _bank!
        : cards.numbers.keys.first;

    return _SheetFrame(
      busy: paying || _savingCard,
      title: l10n.tradeKindTopUp,
      subtitle: switch ((cards, bank)) {
        (null, _) => null,
        (final cards?, _) when binding =>
          cards.numbers.isEmpty ? l10n.topUpNeedCard : l10n.topUpChangeCard,
        (final cards?, final bank?) => l10n.topUpFrom(
          _bankName(l10n, bank),
          _last4(cards.numbers[bank]!),
        ),
        _ => null,
      },
      trailing: cards != null && !binding
          ? RucTextButton(
              label: l10n.topUpChangeCard,
              onPressed: paying
                  ? () {}
                  : () => setState(() => _changing = true),
            )
          : null,
      footnote: l10n.topUpWeChat,
      outcome: outcome(
        context,
        paidTitle: l10n.topUpPaid,
        unknownDetail: l10n.topUpUnknownDetail,
        paidDetail: switch (_AmountEntry.read(_amount).cents) {
          final cents? => yuanSign(cents),
          null => '',
        },
      ),
      children: [
        RucAsync(
          value: ref.watch(bankCardsProvider),
          onRetry: () => ref.invalidate(bankCardsProvider),
          data: (cards) => RucSwitcher(
            child: binding
                ? KeyedSubtree(
                    key: const ValueKey('bind'),
                    child: _bindForm(context, cards),
                  )
                : KeyedSubtree(
                    key: const ValueKey('pay'),
                    child: _payForm(context, cards, bank!),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _payForm(BuildContext context, BankCards cards, Bank bank) {
    final l10n = L10n.of(context);
    final balance = ref.watch(cardAccountProvider).value?.balance;
    final entry = _AmountEntry.read(_amount);
    final cents = entry.cents;
    final problem = switch (entry) {
      _AmountEntry(invalid: true) => l10n.netFeeInvalid,
      _AmountEntry(cents: final x?)
          when x > bankTopUpCap ||
              (balance != null && balance + x > bankTopUpCap) =>
        l10n.topUpOverCap,
      _ => null,
    };
    final ready =
        cents != null &&
        problem == null &&
        RegExp(r'^\d{6}$').hasMatch(_password.text);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cards.numbers.length > 1) ...[
          _OptionGrid(
            columns: 2,
            children: [
              for (final b in cards.numbers.keys)
                _Option(
                  label: _bankName(l10n, b),
                  selected: b == bank,
                  onTap: paying ? null : () => setState(() => _bank = b),
                ),
            ],
          ),
          const SizedBox(height: Gap.xl),
        ],
        _AmountField(controller: _amount, enabled: !paying, onChanged: _redraw),
        const SizedBox(height: Gap.xl),
        _OptionGrid(
          columns: _presets.length,
          children: [
            for (final yuan in _presets)
              _Option(
                label: '¥$yuan',
                selected: cents == yuan * 100,
                onTap: paying
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        setState(() => _amount.text = '$yuan');
                      },
              ),
          ],
        ),
        const SizedBox(height: Gap.l),
        _Field(
          controller: _password,
          hint: l10n.topUpPassword,
          enabled: !paying,
          obscure: true,
          maxLength: 6,
          onChanged: _redraw,
        ),
        const SizedBox(height: Gap.xl),
        _Footer(
          problem: problem,
          balance: balance,
          button: RucButton(
            label: cents == null || problem != null
                ? l10n.tradeKindTopUp
                : l10n.topUpPay(yuanSign(cents)),
            primary: true,
            busy: paying,
            onPressed: !ready
                ? null
                : () {
                    final password = _password.text;
                    pay(
                      context,
                      confirmTitle: l10n.tradeKindTopUp,
                      confirmBody: l10n.topUpConfirm(
                        _bankName(l10n, bank),
                        _last4(cards.numbers[bank]!),
                        yuanSign(cents),
                      ),
                      keepLabel: l10n.topUpKeep,
                      confirmLabel: l10n.tradeKindTopUp,
                      // 密码只用这一次，交过就清掉。
                      onSettled: _password.clear,
                      run: () => ref
                          .read(smartcardRepositoryProvider)
                          .topUpFromBank(bank, cents, password),
                    );
                  },
          ),
        ),
      ],
    );
  }

  Widget _bindForm(BuildContext context, BankCards cards) {
    final l10n = L10n.of(context);
    final bank = _bank;
    final number = _number.text;
    final again = _numberAgain.text;
    // 卡号输到 16 位才开始挑错：输到一半就报「位数不对」，只会催人。
    final check = number.length < 16 ? null : checkBankCardNumber(number);

    final problem = switch (check) {
      BankCardProblem.length => l10n.bankCardLength,
      BankCardProblem.digits => l10n.bankCardDigits,
      BankCardProblem.prefix => l10n.bankCardPrefix,
      BankCardProblem.checksum => l10n.bankCardChecksum,
      null when again.isNotEmpty && again != number => l10n.bankCardMismatch,
      null => null,
    };
    final ready =
        bank != null && number.isNotEmpty && problem == null && again == number;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _OptionGrid(
          columns: 2,
          children: [
            for (final b in Bank.values)
              _Option(
                label: _bankName(l10n, b),
                selected: b == bank,
                onTap: _savingCard ? null : () => setState(() => _bank = b),
              ),
          ],
        ),
        const SizedBox(height: Gap.l),
        _Field(
          controller: _number,
          hint: l10n.bankCardNumber,
          enabled: !_savingCard,
          maxLength: 19,
          onChanged: _redraw,
        ),
        const SizedBox(height: Gap.s),
        _Field(
          controller: _numberAgain,
          hint: l10n.bankCardNumberAgain,
          enabled: !_savingCard,
          maxLength: 19,
          onChanged: _redraw,
        ),
        const SizedBox(height: Gap.xl),
        _Footer(
          problem: problem,
          button: RucButton(
            label: l10n.bankCardBind,
            primary: true,
            busy: _savingCard,
            onPressed: ready ? () => _bind(context, bank, number) : null,
          ),
        ),
        if (cards.numbers.isNotEmpty) ...[
          const SizedBox(height: Gap.s),
          RucOutlineButton(
            label: l10n.actionBack,
            onPressed: () {
              if (!_savingCard) setState(() => _changing = false);
            },
          ),
        ],
      ],
    );
  }

  Future<void> _bind(BuildContext context, Bank bank, String number) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        backgroundColor: dialog.colors.surface,
        title: Text(l10n.bankCardBind, style: dialog.type.heading),
        content: Text(
          l10n.bankCardBindConfirm(_bankName(l10n, bank), _last4(number)),
          style: dialog.type.body,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.bankCardKeep),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.bankCardBind),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _savingCard = true);
    final result = await AsyncValue.guard(
      () => ref.read(smartcardRepositoryProvider).bindBankCard(bank, number),
    );
    if (!mounted) return;
    setState(() => _savingCard = false);
    switch (result) {
      case AsyncData():
        _number.clear();
        _numberAgain.clear();
        setState(() => _changing = false);
        ref.invalidate(bankCardsProvider);
      case AsyncError(error: SessionExpired(:final system)):
        await signIn(this.context, ref, system);
      case AsyncError(:final error):
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              error is SmartcardRefused ? error.message : l10n.stateFailed,
            ),
          ),
        );
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }
}

String _bankName(L10n l10n, Bank bank) => switch (bank) {
  Bank.icbc => l10n.bankIcbc,
  Bank.boc => l10n.bankBoc,
};

/// 卡号末四位。学校回的卡号可能带掩码，只取数字。
String _last4(String number) {
  final digits = number.replaceAll(RegExp(r'\D'), '');
  return digits.length <= 4 ? digits : digits.substring(digits.length - 4);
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
    String? keepLabel,
    String? confirmLabel,
    VoidCallback? onSettled,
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
            child: Text(keepLabel ?? l10n.feeKeep),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(confirmLabel ?? l10n.feePay),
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
    onSettled?.call();
    if (!mounted) return;
    setState(() {
      paying = false;
      _outcome = result;
    });
  }

  /// 有结局时代替面板内容显示的那一块；还没交时为 null。
  Widget? outcome(
    BuildContext context, {
    required String paidDetail,
    String? paidTitle,
    String? unknownDetail,
  }) {
    final l10n = L10n.of(context);
    void close() => Navigator.of(context).pop();
    void back() => setState(() => _outcome = null);
    return switch (_outcome) {
      null => null,
      _Paid() => RucMessage(
        icon: Icons.check_circle_outline_rounded,
        text: paidTitle ?? l10n.feePaid,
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
        detail: unknownDetail ?? l10n.feeUnknownDetail,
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

/// 面板的骨架：标题区、内容（或结局）、脚注。
class _SheetFrame extends StatelessWidget {
  const _SheetFrame({
    required this.busy,
    required this.title,
    required this.subtitle,
    required this.outcome,
    required this.children,
    this.trailing,
    this.footnote,
  });

  /// 正在交费。这时不让关面板：结局要留在这里给人看。
  final bool busy;

  final String title;
  final String? subtitle;

  /// 标题行右侧的文字链接，如「更换银行卡」。
  final Widget? trailing;

  /// 面板最底下的一句话，有结局时不显示。
  final String? footnote;

  /// 有结局时整块换成它。
  final Widget? outcome;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final subtitle = this.subtitle;
    final outcome = this.outcome;
    final footnote = this.footnote;
    return PopScope(
      canPop: !busy,
      child: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            pageInset,
            Gap.xl,
            pageInset,
            Gap.l + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: AnimatedSize(
            duration: Motion.of(context, Motion.page),
            curve: Motion.pageCurve,
            alignment: Alignment.topCenter,
            child: RucSwitcher(
              child: outcome != null
                  ? Padding(
                      key: const ValueKey('outcome'),
                      padding: const EdgeInsets.symmetric(vertical: Gap.xl),
                      child: outcome,
                    )
                  : Column(
                      key: const ValueKey('form'),
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(child: Text(title, style: t.heading)),
                            ?trailing,
                          ],
                        ),
                        if (subtitle != null) ...[
                          const SizedBox(height: Gap.xs),
                          Text(
                            subtitle,
                            style: t.body.copyWith(color: c.textSecondary),
                          ),
                        ],
                        const SizedBox(height: Gap.xl),
                        ...children,
                        if (footnote != null) ...[
                          const SizedBox(height: Gap.l),
                          Text(
                            footnote,
                            textAlign: TextAlign.center,
                            style: t.rowMeta.copyWith(color: c.textTertiary),
                          ),
                        ],
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 要扣的钱，这一屏的主角。还没选时是灰的 ¥0.00；换了档位，数字滚过去。
class _AmountFigure extends StatelessWidget {
  const _AmountFigure({required this.cents});

  final int? cents;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: (cents ?? 0).toDouble()),
      duration: Motion.of(context, Motion.enter),
      curve: Motion.enterCurve,
      builder: (context, value, _) => Text(
        yuanSign(value.round()),
        style: t.figureXL.copyWith(
          color: cents == null ? c.textTertiary : c.textPrimary,
        ),
      ),
    );
  }
}

/// 填金额的地方，与 [_AmountFigure] 同一个大小：主角是要交的钱，不论它是选的
/// 还是填的。
class _AmountField extends StatelessWidget {
  const _AmountField({
    required this.controller,
    required this.enabled,
    required this.onChanged,
  });

  final TextEditingController controller;
  final bool enabled;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final style = t.figureXL.copyWith(color: c.textPrimary);
    return TextField(
      controller: controller,
      enabled: enabled,
      onChanged: (_) => onChanged(),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d.]'))],
      style: style,
      decoration: InputDecoration.collapsed(
        hintText: '0',
        hintStyle: style.copyWith(color: c.textTertiary),
      ).copyWith(prefixText: '¥', prefixStyle: style),
    );
  }
}

/// 金额框里填的是什么。
class _AmountEntry {
  const _AmountEntry._(this.cents, {this.invalid = false});

  static const empty = _AmountEntry._(null);
  static const bad = _AmountEntry._(null, invalid: true);

  factory _AmountEntry.read(TextEditingController controller) {
    final text = controller.text.trim();
    if (text.isEmpty) return empty;
    if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(text)) return bad;
    final cents = parseYuan(text);
    return cents == 0 ? bad : _AmountEntry._(cents);
  }

  /// 单位分；空着或不对时为 null。
  final int? cents;

  /// 填的不是金额，或者是 0。
  final bool invalid;
}

/// 主角下面一行小字，交代金额怎么来的。
class _Meta extends StatelessWidget {
  const _Meta(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: context.type.rowMeta.copyWith(color: context.colors.textSecondary),
  );
}

/// 一组选项上面的名字。
class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: Gap.xs, bottom: Gap.m - 2),
    child: Text(text, style: context.type.label),
  );
}

/// 余额、出了什么问题，和主按钮。有问题时余额那一行换成问题。
class _Footer extends StatelessWidget {
  const _Footer({required this.problem, required this.button, this.balance});

  final String? problem;
  final Widget button;

  /// 校园卡余额，单位分；取到之前、或这一屏不用余额时为 null。
  final int? balance;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final problem = this.problem;
    final balance = this.balance;
    final line =
        problem ??
        (balance == null ? null : l10n.feeBalance(yuanSign(balance)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (line != null) ...[
          RucSwitcher(
            fast: true,
            child: Row(
              key: ValueKey(line),
              children: [
                if (problem != null) ...[
                  Icon(Icons.info_outline_rounded, size: 16, color: c.warning),
                  const SizedBox(width: Gap.xs),
                ],
                Expanded(
                  child: Text(
                    line,
                    style: t.rowMeta.copyWith(
                      color: problem == null ? c.textSecondary : c.warning,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: Gap.m),
        ],
        button,
      ],
    );
  }
}

/// 一组等宽的格子。
class _OptionGrid extends StatelessWidget {
  const _OptionGrid({required this.columns, required this.children});

  final int columns;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = Gap.s;
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children)
            SizedBox(width: width, height: 48, child: child),
        ],
      );
    },
  );
}

/// 一个选项格子：浅底，选中变成黑底白字，按下有按压态，颜色变化走即时反馈那一档。
class _Option extends StatelessWidget {
  const _Option({required this.label, required this.selected, this.onTap});

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final color = selected ? c.surface : c.textPrimary;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onTap!();
                },
          customBorder: rucShape(Radii.control),
          child: AnimatedContainer(
            duration: Motion.press,
            curve: Motion.pressCurve,
            decoration: ShapeDecoration(
              color: selected ? c.textPrimary : c.surfaceMuted,
              shape: rucShape(Radii.control),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              maxLines: 1,
              style: RegExp(r'^[¥\d]').hasMatch(label)
                  ? t.figureS.copyWith(color: color)
                  : t.button.copyWith(color: color),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一个待填的输入框：浅底、圆角，提示写在框里。只收数字。
class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.hint,
    required this.enabled,
    required this.onChanged,
    this.obscure = false,
    this.maxLength,
  });

  final TextEditingController controller;
  final String hint;
  final bool enabled;
  final bool obscure;
  final int? maxLength;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: Gap.l),
      alignment: Alignment.centerLeft,
      decoration: ShapeDecoration(
        color: c.surfaceMuted,
        shape: rucShape(Radii.control),
      ),
      child: TextField(
        controller: controller,
        enabled: enabled,
        obscureText: obscure,
        onChanged: (_) => onChanged(),
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          if (maxLength != null) LengthLimitingTextInputFormatter(maxLength),
        ],
        style: t.figureS.copyWith(color: c.textPrimary),
        decoration: InputDecoration.collapsed(
          hintText: hint,
          hintStyle: t.body.copyWith(color: c.textTertiary),
        ),
      ),
    );
  }
}
