import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/dependencies.dart';
import '../../state/settings.dart' show AuthScope;
import '../../plugins/points.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../auth_prompt.dart';
import '../browser/browser.dart';
import 'balance_card.dart';
import 'card_format.dart';
import 'card_rail.dart';
import 'scan_session.dart';
import 'trades_page.dart';

/// 校园卡页上余额那张卡的位置，以及「它被拿起来了」这件事。扫一扫从校园卡页打开
/// 时才有：卡从这里被拿起，付完落回这里。
class CardSlot {
  CardSlot({required this.measure, required this.lifted, required this.prepare});

  /// 余额卡现在在屏幕上的位置。量不到（不在树上）时为 null。
  final Rect? Function() measure;

  /// 置为真时页面让出这一格，并把横滑与卡面复位。
  final ValueNotifier<bool> lifted;

  /// 拿起之前把页面摆回原位（滚到顶），好让卡从它平时的位置起飞。
  final VoidCallback prepare;
}

/// 认码的来源。平时是相机；组件测试与演示里换成能直接报码的假相机——真码不能拿
/// 来试，模拟器的相机也拍不到码。
abstract interface class CodeReader {
  /// 取景画面，认出码时调 [onDetect]。
  Widget preview(void Function(BarcodeCapture capture) onDetect);

  /// 定格：画面停在这一帧，不再认码。
  Future<void> pause();

  /// 接着认。
  Future<void> resume();

  /// 画面方向，换算码的四角时要用。
  DeviceOrientation get orientation;

  void dispose();
}

/// 相机。
class CameraReader implements CodeReader {
  final _controller = MobileScannerController(formats: [BarcodeFormat.qrCode]);

  @override
  Widget preview(void Function(BarcodeCapture capture) onDetect) =>
      MobileScanner(controller: _controller, fit: BoxFit.cover, onDetect: onDetect);

  @override
  Future<void> pause() => _controller.pause();

  @override
  Future<void> resume() => _controller.start();

  @override
  DeviceOrientation get orientation => _controller.value.deviceOrientation;

  @override
  void dispose() => _controller.dispose();
}

/// 扫一扫用哪个认码来源。测试里换成假相机。
final codeReaderProvider = Provider<CodeReader Function()>((ref) => CameraReader.new, name: 'codeReader');

/// 量 [key] 对应的组件在屏幕上的位置。
Rect? globalRectOf(GlobalKey key) {
  final box = key.currentContext?.findRenderObject();
  if (box is! RenderBox || !box.hasSize) return null;
  return box.localToGlobal(Offset.zero) & box.size;
}

/// 扫一扫：从头到尾是同一块面在变形。
///
/// 点「扫一扫」，按钮原地长成全屏取景框；认出码，取景角标吸到码的四角、画面定格；
/// 交上去时，取景框收成底部的一层，余额卡从页面上它的位置被拿起来，悬在这一层上
/// 方——付钱的是这张卡。输密码、等结果、看结果都在这一层里；付成了，余额在卡上当
/// 场滚到新值。点「完成」，这一层退下，卡落回原处。
///
/// 从别处打开（「今天」的磁贴、更多功能）时没有按钮可长、没有卡位可飞：取景框从
/// 屏幕中间长出来，卡随这一层从屏幕下方升起、再一起沉下去。
abstract final class ScanFlow {
  static Future<void> open(BuildContext context, {Rect? origin, CardSlot? slot}) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final reader = container.read(codeReaderProvider)();
    try {
      await Navigator.of(context, rootNavigator: true).push(
        PageRouteBuilder<void>(
          opaque: false,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => _ScanFlowView(origin: origin, slot: slot, reader: reader),
        ),
      );
    } finally {
      // 路由异常弹出（如通知跳转 popUntil）且原页面仍在时确保余额卡归位，不永久隐藏。
      if (context.mounted && slot != null && slot.lifted.value) {
        slot.lifted.value = false;
      }
      // 扫码多半付了钱：余额、流水、账单都作废。
      invalidateBalance(container);
    }
  }
}

class _ScanFlowView extends ConsumerStatefulWidget {
  const _ScanFlowView({this.origin, this.slot, required this.reader});

  final Rect? origin;
  final CardSlot? slot;
  final CodeReader reader;

  @override
  ConsumerState<_ScanFlowView> createState() => _ScanFlowViewState();
}

class _ScanFlowViewState extends ConsumerState<_ScanFlowView> with TickerProviderStateMixin {
  CodeReader get _camera => widget.reader;
  late final ScanSession _session;

  /// 按钮长成取景框。
  late final _open = AnimationController(vsync: this, duration: Motion.page);

  /// 角标吸到码上、画面压暗。
  late final _lock = AnimationController(vsync: this, duration: Motion.enter);

  /// 取景框收成底部那一层，卡被拿起。
  late final _lift = AnimationController(vsync: this, duration: Motion.page);

  /// 等回话时圆环转。
  late final _spin = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

  /// 圆环闭合，画出对勾或感叹号。
  late final _settle = AnimationController(vsync: this, duration: Motion.enter);

  /// 输满 6 位：键盘下沉，6 个点汇成圆环。
  late final _collapse = AnimationController(vsync: this, duration: Motion.enter);

  /// 这一层退下，卡落回原处。
  late final _put = AnimationController(vsync: this, duration: Motion.page);

  /// 认出的码在取景画面上的位置；拿不到四角时为 null，角标不吸过去。
  Rect? _codeRect;

  /// 卡平时的位置（拿起前量的）；没有卡位时在屏幕下方。
  Rect? _home;

  /// 拿起时的余额，与付成后重新取到的余额。
  int? _before;
  int? _after;

  /// 付成的那一笔在流水里的商户名。
  String? _merchant;

  /// 认出了但读不出内容时，提示一句，接着扫。
  bool _unreadable = false;

  String _password = '';

  @override
  void initState() {
    super.initState();
    final repo = ref.read(smartcardRepositoryProvider);
    _session = ScanSession(submit: repo.scan, payWithPassword: repo.payWithPassword)..addListener(_onStage);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _open.animateTo(1, duration: Motion.of(context, Motion.page), curve: Motion.pageCurve);
    });
  }

  @override
  void dispose() {
    _session.dispose();
    _camera.dispose();
    for (final c in [_open, _lock, _lift, _spin, _settle, _collapse, _put]) {
      c.dispose();
    }
    super.dispose();
  }

  Duration _d(Duration d) => Motion.of(context, d);

  void _onStage() {
    if (!mounted) return;
    setState(() {});
    switch (_session.stage) {
      case ScanStage.submitting:
        _spin.repeat();
      case ScanStage.done:
        _spin.stop();
        _settle.animateTo(1, duration: _d(Motion.enter), curve: Motion.enterCurve);
        _refreshAfterPaying();
      case ScanStage.declined:
        _spin.stop();
        _settle.animateTo(1, duration: _d(Motion.enter), curve: Motion.enterCurve);
      case ScanStage.unknown:
        _spin.stop();
        _settle.animateTo(1, duration: _d(Motion.enter), curve: Motion.enterCurve);
        // 说不清扣没扣：余额与流水重新取，校园卡页上看到的就是实情。
        invalidateBalance(ProviderScope.containerOf(context, listen: false));
      case ScanStage.web:
        _spin.stop();
        _continueOnWeb();
      case ScanStage.scanning || ScanStage.locked || ScanStage.password:
        _spin.stop();
    }
  }

  // ---- 扫描 ----

  Future<void> _onDetect(BarcodeCapture capture, Size view) async {
    if (_session.stage != ScanStage.scanning) return;
    final barcode = capture.barcodes.firstOrNull;
    final text = barcode?.rawValue;
    if (text == null) {
      setState(() => _unreadable = true);
      return;
    }
    if (!_session.detect(text)) return;
    unawaited(HapticFeedback.mediumImpact());
    await _camera.pause();
    if (!mounted) return;
    setState(() {
      _unreadable = false;
      _codeRect = barcode == null ? null : _mapCorners(barcode.corners, capture.size, view);
    });
    await _lock.animateTo(1, duration: _d(Motion.enter), curve: Motion.enterCurve);
    if (!mounted) return;

    // 开了「扫码付款」验证时，交之前先过验证；取消就不交，接着扫。
    if (willAskFor(context, AuthScope.scan)) {
      final ok = await passGuard(context, AuthScope.scan);
      if (!mounted) return;
      if (!ok) {
        await _lock.animateBack(0, duration: _d(Motion.exit), curve: Motion.exitCurve);
        _session.release();
        await _camera.resume();
        return;
      }
    }

    // 交之前把卡从页面上拿起来。相机盖着整屏，页面复位的那一下看不见。
    final slot = widget.slot;
    if (slot != null) {
      slot.prepare();
      slot.lifted.value = true;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    _before = ref.read(cardAccountProvider).value?.balance;
    final size = MediaQuery.sizeOf(context);
    final stage = _stageRect(size, MediaQuery.paddingOf(context));
    _home = slot?.measure() ?? Rect.fromLTWH(stage.left, size.height + Gap.xl, stage.width, stage.height);
    unawaited(_session.send());
    await _lift.animateTo(1, duration: _d(Motion.page), curve: Motion.pageCurve);
  }

  /// 码的四角从相机画面换到取景区上，与 mobile_scanner 自带的 [BarcodePainter]
  /// 同一种算法（按 [BoxFit.cover] 缩放后居中裁切）。
  Rect? _mapCorners(List<Offset> corners, Size preview, Size view) {
    if (corners.length < 4 || preview.isEmpty) return null;
    final orientation = _camera.orientation;
    final landscape = orientation == DeviceOrientation.landscapeLeft || orientation == DeviceOrientation.landscapeRight;
    final source = landscape ? preview.flipped : preview;
    final ratios = ScanWindowUtils.calculateBoxFitRatio(boxFit: BoxFit.cover, cameraPreviewSize: source, size: view);
    final dx = (source.width * ratios.widthRatio - view.width) / 2;
    final dy = (source.height * ratios.heightRatio - view.height) / 2;
    final points = [for (final c in corners) Offset(c.dx * ratios.widthRatio - dx, c.dy * ratios.heightRatio - dy)];
    final xs = points.map((p) => p.dx), ys = points.map((p) => p.dy);
    // 四角外各留一点，角标套在码外面而不是压在码上。
    return Rect.fromLTRB(
      xs.reduce(math.min),
      ys.reduce(math.min),
      xs.reduce(math.max),
      ys.reduce(math.max),
    ).inflate(Gap.s);
  }

  // ---- 结果 ----

  /// 付成了：重新取余额与流水。余额在卡上滚到新值，商户名从流水里对出来。
  Future<void> _refreshAfterPaying() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final outcome = _session.outcome;
    // 取不到也不在这里报：校园卡页上那几块会各自显示出错，这里只是不滚、不写商户。
    final account = await container
        .refresh(cardAccountProvider.future)
        .then<CardAccount?>((a) => a, onError: (_) => null);
    if (mounted && account != null) setState(() => _after = account.balance);
    if (outcome == null) return;
    final trades = await container
        .refresh(monthTradesProvider((thisMonth(), TradeKind.all)).future)
        .then<List<Trade>?>((t) => t, onError: (_) => null);
    final trade = trades == null ? null : paidTrade(outcome, trades);
    if (mounted && trade != null) setState(() => _merchant = trade.merchant);
  }

  Future<void> _continueOnWeb() async {
    final outcome = _session.outcome!;
    final data = Uri.encodeComponent(jsonEncode(outcome.resultData));
    await openInApp(
      context,
      Uri.parse('https://smartcard.ruc.edu.cn/#${outcome.continueAt}?data=$data'),
      L10n.of(context).cardScan, refresh: [cardAccountProvider, monthTradesProvider, monthlyBillProvider]);
    if (mounted) await _finish();
  }

  Future<void> _submitPassword() async {
    final password = _password;
    setState(() => _password = '');
    unawaited(_session.pay(password));
    await _collapse.animateTo(1, duration: _d(Motion.enter), curve: Motion.enterCurve);
  }

  // ---- 退场 ----

  /// 已经在退场：再点一下关闭或返回，不能把底下那一页也带走。
  bool _leaving = false;

  /// 扫描中关掉：取景框收回按钮。
  Future<void> _close() async {
    if (_leaving || _session.stage != ScanStage.scanning) return;
    _leaving = true;
    // 从整屏收回一个按钮，走的路与面板收起一样长。
    await _open.animateBack(0, duration: _d(Motion.sheetExit), curve: Motion.exitCurve);
    if (mounted) Navigator.of(context).pop();
  }

  /// 这一层退下，卡落回原处。
  Future<void> _finish() async {
    if (_leaving) return;
    _leaving = true;
    await _put.animateTo(1, duration: _d(Motion.page), curve: Motion.pageCurve);
    widget.slot?.lifted.value = false;
    if (mounted) Navigator.of(context).pop();
  }

  /// 说不清扣没扣：卡落回去以后打开流水，让人自己核对。
  Future<void> _viewTrades() async {
    if (_leaving) return;
    final navigator = Navigator.of(context);
    await _finish();
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => AppPages.trades(const TradesPage()))));
  }

  /// 没成以后再扫：与拿起卡那一下正好倒过来——这一层重新铺满成取景框，卡落回原
  /// 处，圆环散开成取景角标回到取景框。结果留在原地随这一层淡出，不先跳回转圈。
  Future<void> _rescan() async {
    if (_leaving) return;
    // 角标从圆环回到取景框，不回上一个码的位置。
    setState(() => _codeRect = null);
    unawaited(_camera.resume());
    unawaited(_lock.animateBack(0, duration: _d(Motion.page), curve: Motion.pageCurve));
    await _lift.animateBack(0, duration: _d(Motion.page), curve: Motion.pageCurve);
    // 途中按了返回：不再扫。
    if (!mounted || _leaving) return;
    widget.slot?.lifted.value = false;
    _settle.value = 0;
    _collapse.value = 0;
    setState(() {
      _merchant = null;
      _after = null;
    });
    _session.rescan();
  }

  void _onBack() {
    switch (_session.stage) {
      case ScanStage.scanning:
        _close();
      // 交上去了还没回话：不让走，回话马上就到，走了就看不到扣没扣。
      case ScanStage.locked || ScanStage.submitting || ScanStage.web:
        break;
      // 还没输密码就走，没有扣款。
      case ScanStage.password || ScanStage.done || ScanStage.declined || ScanStage.unknown:
        _finish();
    }
  }

  // ---- 版面 ----

  /// 被拿起的卡悬停的位置：横向居中，在状态栏下面。
  Rect _stageRect(Size size, EdgeInsets padding) {
    final card = _home?.size ?? CardRail.restSize(math.min(size.width, maxContentWidth));
    return Rect.fromLTWH((size.width - card.width) / 2, padding.top + Gap.xxl, card.width, card.height);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final c = context.colors;
    final full = Offset.zero & size;
    final origin = widget.origin ?? Rect.fromCenter(center: full.center, width: 72, height: 72);
    final stage = _stageRect(size, padding);
    // 这一层压住卡的下沿一点，看得出是叠在卡上的。
    final sheet = Rect.fromLTRB(0, stage.bottom - Gap.l, size.width, size.height);
    final side = size.width * 0.62;
    final frame = Rect.fromCenter(center: Offset(size.width / 2, size.height * 0.42), width: side, height: side);
    final ringBox = Rect.fromCenter(
      center: Offset(sheet.center.dx, sheet.top + _SheetContent.ringTop + _Ring.size / 2),
      width: _Ring.size - 8,
      height: _Ring.size - 8,
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: AnimatedBuilder(
        animation: Listenable.merge([_open, _lock, _lift, _put, _settle, _collapse]),
        builder: (context, _) {
          final open = _open.value, lock = _lock.value, lift = _lift.value, put = _put.value;
          final surface = lift > 0
              ? Rect.lerp(full, sheet, lift)!.shift(Offset(0, (size.height - sheet.top) * put))
              : Rect.lerp(origin, full, open)!;
          final radius = lift > 0 ? Radii.card * lift : lerpDouble(Radii.control, 0, open)!;
          final cornerRect = lift > 0
              ? Rect.lerp(_codeRect ?? frame, ringBox, lift)!
              : _codeRect != null && lock > 0
              ? Rect.lerp(frame, _codeRect, lock)!
              : Rect.lerp(origin.deflate(Gap.s), frame, open)!;
          final home = _home;
          final card = home == null ? null : Rect.lerp(Rect.lerp(home, stage, lift)!, home, put)!;

          // 这一层路由盖在页面上，没有 Scaffold：按键的水波与文字样式要一个 Material 托底。
          return Material(
            type: MaterialType.transparency,
            child: Stack(
              children: [
                // 卡被拿起时页面压暗退后。
                IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.38 * lift * (1 - put)),
                    child: const SizedBox.expand(),
                  ),
                ),
                Positioned.fromRect(
                  rect: surface,
                  child: ClipRRect(
                    borderRadius: lift > 0
                        ? BorderRadius.vertical(top: Radius.circular(radius))
                        : BorderRadius.circular(radius),
                    child: ColoredBox(
                      color: c.surface,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (lift < 1)
                            Opacity(
                              opacity: (open * (1 - lift * 1.6)).clamp(0, 1).toDouble(),
                              child: OverflowBox(
                                // 取景画面始终按整屏排，长出来、收进去时只是露出的部分变了。
                                alignment: Alignment.topLeft,
                                minWidth: size.width,
                                maxWidth: size.width,
                                minHeight: size.height,
                                maxHeight: size.height,
                                child: Transform.translate(
                                  offset: -surface.topLeft,
                                  child: _Camera(
                                    reader: _camera,
                                    dim: lock,
                                    hint: _unreadable ? L10n.of(context).scanNoText : L10n.of(context).scanAim,
                                    hintVisible: _session.stage == ScanStage.scanning,
                                    frameBottom: frame.bottom,
                                    onDetect: (capture) => _onDetect(capture, size),
                                    onClose: _close,
                                  ),
                                ),
                              ),
                            ),
                          if (lift > 0)
                            Opacity(
                              opacity: ((lift - 0.6) / 0.4).clamp(0, 1).toDouble(),
                              child: _SheetContent(
                                session: _session,
                                spin: _spin,
                                settle: _settle.value,
                                collapse: _collapse.value,
                                password: _password,
                                amountShown: !_session.paidWithPassword,
                                merchant: _merchant,
                                bottomInset: padding.bottom,
                                onDigit: (d) {
                                  if (_password.length >= 6) return;
                                  setState(() => _password += d);
                                  if (_password.length == 6) _submitPassword();
                                },
                                onDelete: () {
                                  if (_password.isEmpty) return;
                                  setState(() => _password = _password.substring(0, _password.length - 1));
                                },
                                onFinish: _finish,
                                onRescan: _rescan,
                                onViewTrades: _viewTrades,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                // 取景角标：从按钮四角展开，吸到码上，拿起卡时合拢成圆环的位置。
                IgnorePointer(
                  child: Opacity(
                    opacity: (lift < 0.85 ? 1 : (1 - lift) / 0.15).clamp(0, 1).toDouble() * (1 - put),
                    child: CustomPaint(
                      size: size,
                      painter: _CornersPainter(
                        rect: cornerRect,
                        color: Color.lerp(Colors.white, c.textPrimary, lift)!,
                        length: lerpDouble(28, (_Ring.size - 8) / 2, lift)!,
                      ),
                    ),
                  ),
                ),
                if (card != null && lift > 0)
                  Positioned.fromRect(
                    rect: card,
                    child: IgnorePointer(
                      // 取景画面铺满时页面看不见，卡也不该浮在相机上：面板收起、页面
                      // 露出来的前一段里卡才显出来；重新扫描时倒过来，面板铺满前卡隐去。
                      child: Opacity(
                        opacity: (lift / 0.4).clamp(0, 1).toDouble(),
                        child: DecoratedBox(
                          decoration: ShapeDecoration(
                            shape: rucShape(Radii.card),
                            shadows: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.22 * lift * (1 - put)),
                                blurRadius: 32,
                                offset: const Offset(0, 14),
                              ),
                            ],
                          ),
                          child: _LiftedCard(before: _before, after: _after),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 卡上的余额：付成后从拿起时的数滚到新取到的数。取到之前一直是拿起时的数。
class _LiftedCard extends ConsumerWidget {
  const _LiftedCard({required this.before, required this.after});

  final int? before;
  final int? after;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return BalanceCard(
      account: ref.watch(cardAccountProvider),
      shownBalance: before == null ? null : after ?? before,
    );
  }
}

/// 整屏的取景画面。码认出后压暗（[dim] 从 0 到 1）。
class _Camera extends StatelessWidget {
  const _Camera({
    required this.reader,
    required this.dim,
    required this.hint,
    required this.hintVisible,
    required this.frameBottom,
    required this.onDetect,
    required this.onClose,
  });

  final CodeReader reader;
  final double dim;
  final String hint;
  final bool hintVisible;
  final double frameBottom;
  final void Function(BarcodeCapture) onDetect;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final padding = MediaQuery.paddingOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Colors.black),
        reader.preview(onDetect),
        ColoredBox(color: Colors.black.withValues(alpha: 0.45 * dim)),
        Positioned(
          left: pageInset,
          right: pageInset,
          top: frameBottom + Gap.xl,
          child: AnimatedOpacity(
            opacity: hintVisible ? 1 : 0,
            duration: Motion.exit,
            curve: Motion.enterCurve,
            child: RucSwitcher(
              child: Text(
                hint,
                key: ValueKey(hint),
                textAlign: TextAlign.center,
                style: context.type.body.copyWith(color: Colors.white.withValues(alpha: 0.85)),
              ),
            ),
          ),
        ),
        Positioned(
          left: pageInset - Gap.xs,
          top: padding.top + Gap.s,
          child: IconButton(
            tooltip: l10n.scanClose,
            onPressed: onClose,
            style: IconButton.styleFrom(backgroundColor: Colors.white.withValues(alpha: 0.16)),
            icon: const Icon(Icons.close_rounded, color: Colors.white),
          ),
        ),
      ],
    );
  }
}

/// 叠在卡下那一层里的内容：输密码，或等结果、看结果。一律居中：这一层的中心是
/// 圆环，密码与结果都围着它排。
class _SheetContent extends StatelessWidget {
  const _SheetContent({
    required this.session,
    required this.spin,
    required this.settle,
    required this.collapse,
    required this.password,
    required this.amountShown,
    required this.merchant,
    required this.bottomInset,
    required this.onDigit,
    required this.onDelete,
    required this.onFinish,
    required this.onRescan,
    required this.onViewTrades,
  });

  /// 内容顶端离这一层上沿多远。这一层压住卡底 [Gap.l]，露出来的空白要够，看着
  /// 才不挤。圆环、密码标题都从这里起，取景角标合拢到圆环上。
  static const contentTop = 2 * Gap.xxl + Gap.s;
  static const ringTop = contentTop;

  final ScanSession session;
  final Animation<double> spin;
  final double settle;
  final double collapse;
  final String password;
  final bool amountShown;
  final String? merchant;
  final double bottomInset;
  final ValueChanged<String> onDigit;
  final VoidCallback onDelete;
  final VoidCallback onFinish;
  final VoidCallback onRescan;
  final VoidCallback onViewTrades;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final stage = session.stage;
    final outcome = session.outcome;
    final typing = stage == ScanStage.password;
    // 输满 6 位后到圆环转起来之间，密码那一块还在，跟着 [collapse] 退场。不看 [collapse] 是否
    // 大于 0：交密码的那一帧它还是 0，会闪一下圆环。
    final showPassword = typing || ((outcome?.needsPassword ?? false) && collapse < 1);

    final (ringState, title, detail) = switch (stage) {
      ScanStage.done => (
        _RingState.done,
        switch (outcome?.kind) {
          ScanKind.checkIn => l10n.scanDoneCheckIn,
          ScanKind.openValve => l10n.scanDoneValve,
          ScanKind.tray => l10n.scanDoneTray,
          _ => l10n.scanPaid,
        },
        [?merchant, if (outcome?.paidAt case final at?) DateFormat.Hm().format(at)].join(' · '),
      ),
      ScanStage.declined => (_RingState.failed, l10n.scanNotCharged, session.message ?? ''),
      ScanStage.unknown => (_RingState.failed, l10n.scanUnknown, l10n.scanUnknownDetail),
      _ => (_RingState.spinning, l10n.scanSubmitting, ''),
    };
    final amount = outcome?.amount;
    final settled = stage == ScanStage.done || stage == ScanStage.declined || stage == ScanStage.unknown;
    final showAmount = stage == ScanStage.done && amountShown && amount != null && outcome?.kind == ScanKind.payment;

    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          top: ringTop,
          left: pageInset,
          right: pageInset,
          // 要输密码时圆环淡出让开；输完由里面那层跟着 [collapse] 带回来，这一层直接放行。
          child: AnimatedOpacity(
            opacity: typing ? 0 : 1,
            duration: typing ? Motion.exit : Duration.zero,
            curve: Motion.enterCurve,
            child: Opacity(
              opacity: showPassword && !typing ? collapse : 1,
              child: Column(
                children: [
                  Transform.scale(
                    scale: showPassword && !typing ? lerpDouble(0.3, 1, collapse)! : 1,
                    child: _Ring(state: ringState, spin: spin, settle: settle),
                  ),
                  const SizedBox(height: Gap.xl),
                  // 等结果时只是一句状态，轻；有了结果，结果本身是标题，金额与它一起淡入。
                  RucSwitcher(
                    child: Column(
                      key: ValueKey(title),
                      children: [
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: settled ? t.heading : t.body.copyWith(color: c.textSecondary),
                        ),
                        if (showAmount) ...[
                          const SizedBox(height: Gap.xs),
                          Text(yuanSign(amount), style: t.figureL),
                        ],
                      ],
                    ),
                  ),
                  // 商户名要等流水取回来才对得出，晚一步淡进来。
                  RucSwitcher(
                    child: detail.isEmpty
                        ? const SizedBox.shrink()
                        : Padding(
                            key: ValueKey(detail),
                            padding: const EdgeInsets.only(top: Gap.s),
                            child: Text(
                              detail,
                              textAlign: TextAlign.center,
                              style: t.body.copyWith(color: c.textSecondary),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (showPassword)
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: Motion.enter,
            curve: Motion.enterCurve,
            builder: (context, shown, pad) => Opacity(opacity: shown, child: pad),
            child: _PasswordPad(
              password: password,
              leaving: !typing,
              collapse: collapse,
              bottomInset: bottomInset,
              onDigit: onDigit,
              onDelete: onDelete,
            ),
          ),
        Positioned(
          left: pageInset,
          right: pageInset,
          bottom: bottomInset + Gap.l,
          child: RucSwitcher(
            alignment: Alignment.bottomCenter,
            child: !settled
                ? const SizedBox.shrink()
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (stage == ScanStage.declined) ...[
                        // 这一层是白底，白底按钮看不出是按钮，用浅灰底。
                        RucButton(label: l10n.scanAgain, muted: true, onPressed: onRescan),
                        const SizedBox(height: Gap.s + 2),
                      ],
                      if (stage == ScanStage.unknown) ...[
                        RucButton(label: l10n.feeViewTrades, muted: true, onPressed: onViewTrades),
                        const SizedBox(height: Gap.s + 2),
                      ],
                      RucButton(label: l10n.scanDone, primary: true, onPressed: onFinish),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

/// 输支付密码：标题、6 个点、数字键，居中排。输满 6 位后随 [collapse] 退场：键盘
/// 下沉，6 个点汇向圆环所在处。
class _PasswordPad extends StatelessWidget {
  const _PasswordPad({
    required this.password,
    required this.leaving,
    required this.collapse,
    required this.bottomInset,
    required this.onDigit,
    required this.onDelete,
  });

  /// 6 个点那一行的上沿；标题与说明从 [_SheetContent.contentTop] 起排在它上面。
  static const dotsTop = _SheetContent.contentTop + 96;
  static const dot = 16.0;
  static const dotGap = 20.0;

  final String password;

  /// 输满交上去了，正在退场。
  final bool leaving;
  final double collapse;
  final double bottomInset;
  final ValueChanged<String> onDigit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    // 输满时 password 已清空，6 个点照满的画，直到汇完。
    final filled = leaving ? 6 : password.length;
    final fade = (1 - collapse * 2).clamp(0, 1).toDouble();

    return LayoutBuilder(
      builder: (context, box) {
        final ringCenter = Offset(box.maxWidth / 2, _SheetContent.ringTop + _Ring.size / 2);
        const rowWidth = 6 * dot + 5 * dotGap;
        final rowLeft = (box.maxWidth - rowWidth) / 2;
        return Stack(
          children: [
            Positioned(
              top: _SheetContent.contentTop,
              left: pageInset,
              right: pageInset,
              child: Opacity(
                opacity: fade,
                child: Column(
                  children: [
                    Text(l10n.scanPasswordTitle, style: t.heading.copyWith(fontSize: 24)),
                    const SizedBox(height: Gap.s),
                    Text(l10n.scanPasswordOverLimit, style: t.body.copyWith(color: c.textSecondary)),
                  ],
                ),
              ),
            ),
            for (var i = 0; i < 6; i++)
              Builder(
                builder: (context) {
                  final home = Offset(rowLeft + i * (dot + dotGap) + dot / 2, dotsTop + dot / 2);
                  final at = Offset.lerp(home, ringCenter, collapse)!;
                  final on = i < filled;
                  return Positioned(
                    left: at.dx - dot / 2,
                    top: at.dy - dot / 2,
                    child: Opacity(
                      opacity: (1 - collapse * collapse).clamp(0, 1).toDouble(),
                      // 空着是一圈细线，输了一位就填实，填的那一下略放大再落定。
                      child: AnimatedScale(
                        scale: on ? 1 : 0.85,
                        duration: Motion.of(context, Motion.press),
                        curve: Motion.pressCurve,
                        child: AnimatedContainer(
                          duration: Motion.of(context, Motion.press),
                          curve: Motion.pressCurve,
                          width: dot,
                          height: dot,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: on ? c.textPrimary : Colors.transparent,
                            border: Border.all(color: on ? c.textPrimary : c.textTertiary, width: 2),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            Positioned(
              left: pageInset,
              right: pageInset,
              bottom: bottomInset + Gap.l,
              child: Transform.translate(
                offset: Offset(0, 360 * collapse),
                child: _Keypad(onDigit: onDigit, onDelete: onDelete, enabled: !leaving),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 数字键：三列四行，左下空着，右下删除。每个键是一枚浅灰键帽，按下时颜色加深、
/// 略缩小（[RucPressScale]）——应用里关掉了水波，键要自己给出按下的反馈。
class _Keypad extends StatelessWidget {
  const _Keypad({required this.onDigit, required this.onDelete, required this.enabled});

  final ValueChanged<String> onDigit;
  final VoidCallback onDelete;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    Widget digit(String d) => _Key(
      enabled: enabled,
      onTap: () => onDigit(d),
      child: Text(d, style: t.figureM.copyWith(fontSize: 26)),
    );
    Widget row(List<Widget> keys) => Row(
      children: [
        for (final (i, key) in keys.indexed) ...[if (i > 0) const SizedBox(width: Gap.s + 2), Expanded(child: key)],
      ],
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, digits) in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ].indexed) ...[
          if (i > 0) const SizedBox(height: Gap.s + 2),
          row([for (final d in digits) digit(d)]),
        ],
        const SizedBox(height: Gap.s + 2),
        row([
          const SizedBox(),
          digit('0'),
          _Key(
            enabled: enabled,
            plain: true,
            semantics: l10n.scanPasswordDelete,
            onTap: onDelete,
            child: const Icon(Icons.backspace_outlined),
          ),
        ]),
      ],
    );
  }
}

class _Key extends StatefulWidget {
  const _Key({required this.enabled, required this.onTap, required this.child, this.plain = false, this.semantics});

  final bool enabled;
  final VoidCallback onTap;
  final Widget child;

  /// 不画键帽（删除键），按下时才显出底色。
  final bool plain;
  final String? semantics;

  @override
  State<_Key> createState() => _KeyState();
}

class _KeyState extends State<_Key> {
  bool _down = false;

  void _set(bool down) {
    if (_down != down) setState(() => _down = down);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final idle = widget.plain ? Colors.transparent : c.surfaceMuted;
    return Semantics(
      button: true,
      label: widget.semantics,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.enabled ? (_) => _set(true) : null,
        onTapCancel: () => _set(false),
        onTapUp: (_) => _set(false),
        onTap: widget.enabled
            ? () {
                HapticFeedback.selectionClick();
                widget.onTap();
              }
            : null,
        child: RucPressScale(
          enabled: widget.enabled,
          scale: 0.94,
          child: AnimatedContainer(
            duration: Motion.press,
            curve: Motion.pressCurve,
            height: 60,
            decoration: ShapeDecoration(
              color: _down ? Color.alphaBlend(c.textPrimary.withValues(alpha: 0.12), c.surfaceMuted) : idle,
              shape: rucShape(Radii.control),
            ),
            alignment: Alignment.center,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

enum _RingState { spinning, done, failed }

/// 等回话时转的圆环；有了结果就闭合，画出对勾（成了）或感叹号（没成、说不清）。
class _Ring extends StatelessWidget {
  const _Ring({required this.state, required this.spin, required this.settle});

  static const size = 64.0;

  final _RingState state;
  final Animation<double> spin;
  final double settle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return AnimatedBuilder(
      animation: spin,
      builder: (context, _) => CustomPaint(
        size: const Size.square(size),
        painter: _RingPainter(
          turn: spin.value,
          close: state == _RingState.spinning ? 0 : settle,
          mark: state,
          ink: c.textPrimary,
          end: state == _RingState.done ? c.positive : c.textSecondary,
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({required this.turn, required this.close, required this.mark, required this.ink, required this.end});

  final double turn;
  final double close;
  final _RingState mark;
  final Color ink;
  final Color end;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2 - 4;
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..color = Color.lerp(ink, end, close)!;
    // 转动时是四分之一圈的弧；闭合时弧长到整圈。
    final sweep = lerpDouble(math.pi / 2, math.pi * 2, close)!;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      turn * math.pi * 2 - math.pi / 2,
      sweep,
      false,
      ring,
    );
    if (mark == _RingState.spinning) return;

    final drawn = ((close - 0.5) / 0.5).clamp(0, 1).toDouble();
    if (drawn == 0) return;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = end;
    final s = size.width / 64;
    final path = mark == _RingState.done
        ? (Path()
            ..moveTo(19 * s, 33 * s)
            ..lineTo(28 * s, 42 * s)
            ..lineTo(45 * s, 23 * s))
        : (Path()
            ..moveTo(32 * s, 18 * s)
            ..lineTo(32 * s, 35 * s)
            ..moveTo(32 * s, 45 * s)
            ..lineTo(32 * s, 45.5 * s));
    for (final metric in path.computeMetrics()) {
      canvas.drawPath(metric.extractPath(0, metric.length * drawn), stroke);
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.turn != turn || old.close != close || old.mark != mark || old.ink != ink || old.end != end;
}

/// 四个取景角标，各是一段 L 形。
class _CornersPainter extends CustomPainter {
  _CornersPainter({required this.rect, required this.color, required this.length});

  final Rect rect;
  final Color color;
  final double length;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round
      ..color = color;
    final l = math.min(length, math.min(rect.width, rect.height) / 2);
    for (final (corner, dx, dy) in [
      (rect.topLeft, 1.0, 1.0),
      (rect.topRight, -1.0, 1.0),
      (rect.bottomLeft, 1.0, -1.0),
      (rect.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(corner.dx, corner.dy + dy * l)
          ..lineTo(corner.dx, corner.dy)
          ..lineTo(corner.dx + dx * l, corner.dy),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_CornersPainter old) => old.rect != rect || old.color != color || old.length != length;
}
