import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../plugins/points.dart';
import '../../state/dependencies.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import '../failure.dart';
import 'electricity_page.dart';
import 'card_format.dart';
import 'card_sheet.dart';
import 'trades_page.dart';

// 三张面板的骨架与零件在 card_sheet.dart。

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
  ) => openCardSheet(context, ElectricityPaySheet(dorm: dorm, power: power));

  @override
  ConsumerState<ElectricityPaySheet> createState() =>
      _ElectricityPaySheetState();
}

class _ElectricityPaySheetState extends ConsumerState<ElectricityPaySheet>
    with _FeeFlow {
  /// 上次缴的那一档先选上。
  late int? _kwh = switch (lastFee(ref, LastFee.power)) {
    final kwh? when electricityTopUps.contains(kwh) => kwh,
    _ => null,
  };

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

    return CardSheetFrame(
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
      action: SheetFooter(
          problem: problem,
          balance: balance,
          missing: kwh == null ? l10n.feeNeedKwh : null,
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
                    onPaid: (container) {
                      rememberFee(container, LastFee.power, kwh!);
                      container.read(powerArrivalProvider.notifier).watch();
                    },
                  ),
        ),
      ),
      children: [
        Padding(padding: sheetTextInset, child: _AmountFigure(cents: cost)),
        const SizedBox(height: Gap.xs),
        SheetMeta(
          kwh == null
              ? l10n.powerPrice('${widget.power.pricePerKwh}')
              : l10n.powerPriceFor('$kwh', '${widget.power.pricePerKwh}'),
        ),
        const SizedBox(height: Gap.xl),
        SheetLabel(l10n.powerTopUp),
        SheetOptionGrid(
          columns: 5,
          children: [
            for (final option in electricityTopUps)
              SheetOption(
                label: '$option',
                selected: option == kwh,
                onTap: paying ? null : () => setState(() => _kwh = option),
              ),
          ],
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
      openCardSheet(context, const NetFeeSheet());

  @override
  ConsumerState<NetFeeSheet> createState() => _NetFeeSheetState();
}

class _NetFeeSheetState extends ConsumerState<NetFeeSheet> with _FeeFlow {
  static const _presets = [10, 20, 30, 50];

  late final _amount = TextEditingController(text: _lastAmount(ref, LastFee.net));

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

    return CardSheetFrame(
      busy: paying,
      title: l10n.netFeeTitle,
      subtitle: account == null ? null : l10n.netFeeAccount(account),
      outcome: outcome(
        context,
        paidDetail: cents == null ? '' : yuanSign(cents),
      ),
      action: SheetFooter(
          problem: problem,
          balance: balance,
          missing: cents == null ? l10n.feeNeedAmount : null,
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
                    onPaid: (container) =>
                        rememberFee(container, LastFee.net, cents),
                  ),
        ),
      ),
      children: [
        _AmountField(controller: _amount, enabled: !paying, onChanged: _redraw),
        const SizedBox(height: Gap.xl),
        SheetOptionGrid(
          columns: _presets.length,
          children: [
            for (final yuan in _presets)
              SheetOption(
                label: '¥$yuan',
                selected: cents == yuan * 100,
                onTap: paying ? null : () => _preset(yuan),
              ),
          ],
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
      openCardSheet(context, const TopUpSheet());

  @override
  ConsumerState<TopUpSheet> createState() => _TopUpSheetState();
}

class _TopUpSheetState extends ConsumerState<TopUpSheet> with _FeeFlow {
  static const _presets = [50, 100, 150, 200];

  late final _amount = TextEditingController(text: _lastAmount(ref, LastFee.topUp));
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

    return CardSheetFrame(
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
      // 已登记过卡时，标题行的文字动作在「更换银行卡」与退回之间切换。
      trailing: switch (cards) {
        null => null,
        _ when !binding => (
          label: l10n.topUpChangeCard,
          onTap: paying ? null : () => setState(() => _changing = true),
        ),
        final cards when cards.numbers.isNotEmpty => (
          label: l10n.actionBack,
          onTap: _savingCard ? null : () => setState(() => _changing = false),
        ),
        _ => null,
      },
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
      action: switch (cards) {
        null => null,
        _ when binding => _bindFooter(context),
        final cards => _payFooter(context, cards, bank!),
      },
      children: [
        RucAsync(
          value: ref.watch(bankCardsProvider),
          onRetry: () => ref.invalidate(bankCardsProvider),
          data: (cards) => RucSwitcher(
            child: binding
                ? KeyedSubtree(
                    key: const ValueKey('bind'),
                    child: _bindForm(context),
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

  /// 转入金额、有什么问题、还差什么；两样都没有就能交。
  ({int? cents, String? problem, String? missing}) _payCheck(L10n l10n) {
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
    final missing = cents == null
        ? l10n.feeNeedAmount
        : RegExp(r'^\d{6}$').hasMatch(_password.text)
        ? null
        : l10n.feeNeedPassword;
    return (cents: cents, problem: problem, missing: missing);
  }

  Widget _payForm(BuildContext context, BankCards cards, Bank bank) {
    final l10n = L10n.of(context);
    final cents = _payCheck(l10n).cents;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (cards.numbers.length > 1)
          RucSheetGroup(
            children: [
              for (final b in cards.numbers.keys)
                RucSheetOption(
                  label: _bankName(l10n, b),
                  selected: b == bank,
                  onTap: paying
                      ? null
                      : () {
                          HapticFeedback.selectionClick();
                          setState(() => _bank = b);
                        },
                ),
            ],
          ),
        _AmountField(controller: _amount, enabled: !paying, onChanged: _redraw),
        const SizedBox(height: Gap.xl),
        SheetOptionGrid(
          columns: _presets.length,
          children: [
            for (final yuan in _presets)
              SheetOption(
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
        SheetField(
          controller: _password,
          hint: l10n.topUpPassword,
          enabled: !paying,
          obscure: true,
          maxLength: 6,
          onChanged: _redraw,
        ),
      ],
    );
  }

  Widget _payFooter(BuildContext context, BankCards cards, Bank bank) {
    final l10n = L10n.of(context);
    final (:cents, :problem, :missing) = _payCheck(l10n);
    return SheetFooter(
      problem: problem,
      missing: missing,
      balance: ref.watch(cardAccountProvider).value?.balance,
      button: RucButton(
        label: cents == null || problem != null
            ? l10n.topUpAction
            : l10n.topUpPay(yuanSign(cents)),
        primary: true,
        busy: paying,
        onPressed: problem != null || missing != null
            ? null
            : () {
                final password = _password.text;
                pay(
                  context,
                  confirmTitle: l10n.topUpAction,
                  confirmBody: l10n.topUpConfirm(
                    _bankName(l10n, bank),
                    _last4(cards.numbers[bank]!),
                    yuanSign(cents!),
                  ),
                  keepLabel: l10n.topUpKeep,
                  confirmLabel: l10n.topUpAction,
                  // 密码只用这一次，交过就清掉。
                  onSettled: _password.clear,
                  run: () => ref
                      .read(smartcardRepositoryProvider)
                      .topUpFromBank(bank, cents, password),
                  onPaid: (container) =>
                      rememberFee(container, LastFee.topUp, cents),
                );
              },
      ),
    );
  }

  /// 要登记的卡号有什么问题、还差什么；两样都没有就能登记。
  ({String? problem, String? missing}) _bindCheck(L10n l10n) {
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
    final missing = _bank == null
        ? l10n.bankCardNeedBank
        : number.length < 16
        ? l10n.bankCardNeedNumber
        : again.isEmpty
        ? l10n.bankCardNeedAgain
        : null;
    return (problem: problem, missing: missing);
  }

  Widget _bindForm(BuildContext context) {
    final l10n = L10n.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucSheetGroup(
          children: [
            for (final b in Bank.values)
              RucSheetOption(
                label: _bankName(l10n, b),
                selected: b == _bank,
                onTap: _savingCard
                    ? null
                    : () {
                        HapticFeedback.selectionClick();
                        setState(() => _bank = b);
                      },
              ),
          ],
        ),
        SheetField(
          controller: _number,
          hint: l10n.bankCardNumber,
          enabled: !_savingCard,
          maxLength: 19,
          onChanged: _redraw,
        ),
        const SizedBox(height: Gap.s),
        SheetField(
          controller: _numberAgain,
          hint: l10n.bankCardNumberAgain,
          enabled: !_savingCard,
          maxLength: 19,
          onChanged: _redraw,
        ),
      ],
    );
  }

  Widget _bindFooter(BuildContext context) {
    final l10n = L10n.of(context);
    final (:problem, :missing) = _bindCheck(l10n);
    return SheetFooter(
      problem: problem,
      missing: missing,
      button: RucButton(
        label: l10n.bankCardBind,
        primary: true,
        busy: _savingCard,
        onPressed: problem == null && missing == null
            ? () => _bind(context, _bank!, _number.text)
            : null,
      ),
    );
  }

  Future<void> _bind(BuildContext context, Bank bank, String number) async {
    final l10n = L10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showRucConfirm(
      context,
      title: l10n.bankCardBind,
      body: l10n.bankCardBindConfirm(_bankName(l10n, bank), _last4(number)),
      confirm: l10n.bankCardBind,
      dismiss: l10n.bankCardKeep,
    );
    if (!ok || !mounted) return;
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
        messenger.showRucSnackBar(switch (error) {
          SmartcardRefused(:final message) => message,
          SystemClosed() => closedReason(l10n, error),
          _ => l10n.stateFailed,
        });
      case AsyncLoading():
        throw StateError('AsyncValue.guard 不会返回加载中');
    }
  }
}

/// 上次缴成的金额，填进金额框里；没缴过是空的。
String _lastAmount(WidgetRef ref, LastFee fee) => switch (lastFee(ref, fee)) {
  final cents? => yuanInput(cents),
  null => '',
};

String _bankName(L10n l10n, Bank bank) => switch (bank) {
  Bank.icbc => l10n.bankIcbc,
  Bank.boc => l10n.bankBoc,
};

/// 卡号末四位。学校回的卡号可能带掩码，只取数字。
String _last4(String number) {
  final digits = number.replaceAll(RegExp(r'\D'), '');
  return digits.length <= 4 ? digits : digits.substring(digits.length - 4);
}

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
    void Function(ProviderContainer container)? onPaid,
  }) async {
    final l10n = L10n.of(context);
    // 钱可能动了：不论结局如何，余额、流水、账单都作废重取。面板可能已经关了，
    // 所以先拿住容器。
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await showRucConfirm(
      context,
      title: confirmTitle,
      body: confirmBody,
      confirm: confirmLabel ?? l10n.feePay,
      dismiss: keepLabel ?? l10n.feeKeep,
    );
    if (!ok || !mounted) return;

    setState(() => paying = true);
    _Outcome result;
    try {
      await run();
      result = const _Paid();
      onPaid?.call(container);
    } on SmartcardRefused catch (e) {
      result = _Refused(e.message);
    } on SystemClosed catch (e) {
      result = _Refused(closedReason(l10n, e));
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
            MaterialPageRoute<void>(builder: (_) => AppPages.trades(const TradesPage())),
          );
        },
      ),
      _Failed(:final error) => RucFailure(error: error, onRetry: back),
    };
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
    // 「¥」不用输入框的 prefixText：那个只在框获得焦点或有内容时才显示，刚打开时
    // 只剩一个灰的占位数字，还空着前缀的位置。
    return Padding(
      padding: sheetTextInset,
      child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        ListenableBuilder(
          listenable: controller,
          builder: (context, _) => Text(
            '¥',
            style: controller.text.isEmpty
                ? style.copyWith(color: c.textTertiary)
                : style,
          ),
        ),
        Expanded(
          child: TextField(
            controller: controller,
            enabled: enabled,
            onChanged: (_) => onChanged(),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[\d.]')),
            ],
            style: style,
            decoration: InputDecoration.collapsed(
              hintText: '0',
              hintStyle: style.copyWith(color: c.textTertiary),
            ),
          ),
        ),
      ],
      ),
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
