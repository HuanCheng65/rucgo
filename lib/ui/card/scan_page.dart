import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../../state/settings.dart' show AuthScope;
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import '../auth_prompt.dart';
import '../web_page.dart';
import 'card_format.dart';

/// 扫一扫：扫商户码付款、扫设备码开水阀、扫签到码。
///
/// **扫到就交，交上去就扣款，没有确认金额这一步**——与网页一致（用户要求先照原
/// 版做）。开了「扫码付款」验证时，交之前多一道系统验证。所以这一页最要紧的是「一个码只交一次」：相机每秒会报好几次同一个码，
/// 第一次报上来就关相机、上锁，之后的一概不理。
///
/// 每次收发都记进校园卡的收发记录（「会话调试」里看），回包的形状要等真扫过才
/// 知道。
class ScanPage extends ConsumerStatefulWidget {
  const ScanPage({super.key});

  /// 关掉之后余额与流水作废：扫码多半是付了钱。
  static Future<void> open(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    await Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const ScanPage()));
    invalidateBalance(container);
  }

  @override
  ConsumerState<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends ConsumerState<ScanPage> {
  final _camera = MobileScannerController(formats: [BarcodeFormat.qrCode]);

  /// 已经拿到一个码了。置上之后相机再报什么都不理。
  bool _taken = false;

  /// 交上去的结果。为 null 时还在扫。
  AsyncValue<ScanOutcome>? _result;

  /// 扫到了，正等系统验证。取景框停住，下面说一句在等什么。
  bool _awaitingAuth = false;

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_taken) return;
    _taken = true;
    await _camera.stop();
    if (!mounted) return;

    final text = capture.barcodes.firstOrNull?.rawValue;
    if (text == null) {
      setState(() => _result = AsyncError(
          FormatException(L10n.of(context).scanNoText), StackTrace.current));
      return;
    }

    // 开了「扫码付款」验证时，提交前先过验证；取消就不交，接着扫。网页扫到就
    // 扣款，这里补上了那一步确认。
    if (willAskFor(context, AuthScope.scan)) {
      setState(() => _awaitingAuth = true);
      final ok = await passGuard(context, AuthScope.scan);
      if (!mounted) return;
      setState(() => _awaitingAuth = false);
      if (!ok) {
        _again();
        return;
      }
    }
    setState(() => _result = const AsyncLoading());

    final repo = ref.read(smartcardRepositoryProvider);
    final result = await AsyncValue.guard(() => repo.scan(text));
    if (!mounted) return;
    setState(() => _result = result);

    // 网页在 resultData.url 不为空时不出结果页，而是跳到那一页继续。
    if (result case AsyncData(value: ScanOutcome(:final continueAt?))
        when continueAt.isNotEmpty) {
      final data = Uri.encodeComponent(jsonEncode(result.value.resultData));
      await openInApp(
        context,
        Uri.parse('https://smartcard.ruc.edu.cn/#$continueAt?data=$data'),
        L10n.of(context).cardScan,
      );
    }
  }

  void _again() {
    setState(() {
      _result = null;
      _taken = false;
    });
    _camera.start();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final result = _result;

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            RucPageHeader(title: l10n.cardScan),
            Expanded(child: _body(context, result)),
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AsyncValue<ScanOutcome>? result) {
    final l10n = L10n.of(context);
    return result == null
            ? Padding(
                padding: const EdgeInsets.fromLTRB(
                    pageInset, 0, pageInset, pageInset),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRSuperellipse(
                      borderRadius: BorderRadius.circular(Radii.card),
                      child:
                          MobileScanner(controller: _camera, onDetect: _onDetect),
                    ),
                    if (_awaitingAuth)
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: const EdgeInsets.all(Gap.l),
                          child: RucBadge(label: l10n.scanAwaitingAuth),
                        ),
                      ),
                  ],
                ),
              )
            : Column(
                children: [
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Gap.xxl),
                        child: RucAsync(
                          value: result,
                          onRetry: _again,
                          data: (outcome) => _Outcome(outcome: outcome),
                        ),
                      ),
                    ),
                  ),
                  if (!result.isLoading)
                    Padding(
                      padding:
                          const EdgeInsets.fromLTRB(pageInset, 0, pageInset, Gap.xl),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          RucButton(
                            label: l10n.scanDone,
                            primary: true,
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                          const SizedBox(height: Gap.m - 2),
                          RucButton(
                              label: l10n.scanAgain, onPressed: _again),
                        ],
                      ),
                    ),
                ],
              );
  }
}

/// 结果：标题按类型，成功的话照网页写一句，失败的话原样给服务端的原因。
class _Outcome extends StatelessWidget {
  const _Outcome({required this.outcome});

  final ScanOutcome outcome;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final (title, done) = switch (outcome.kind) {
      ScanKind.checkIn => (l10n.scanTitleCheckIn, l10n.scanDoneCheckIn),
      ScanKind.openValve => (l10n.scanTitleValve, l10n.scanDoneValve),
      ScanKind.tray => (l10n.scanTitleTray, l10n.scanDoneTray),
      ScanKind.payment => (l10n.scanTitlePay, l10n.scanDonePay),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
            outcome.success
                ? Icons.check_circle_rounded
                : Icons.error_outline_rounded,
            size: 56,
            color: outcome.success ? c.positive : c.textSecondary),
        const SizedBox(height: Gap.l),
        Text(title, style: t.heading),
        // 付了钱就写付了多少：人扫完码最想确认的就是这个数。
        if (outcome.amount case final amount? when outcome.success) ...[
          const SizedBox(height: Gap.s),
          Text(yuan(amount), style: t.figureL),
        ],
        const SizedBox(height: Gap.xs),
        Text(
            outcome.success
                ? [done, if (outcome.paidAt case final at?) DateFormat.Hm().format(at)].join(' · ')
                : outcome.message,
            style: t.body.copyWith(color: c.textSecondary),
            textAlign: TextAlign.center),
      ],
    );
  }
}
