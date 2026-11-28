import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr/qr.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../net/http_client.dart';
import '../../state/dependencies.dart';
import '../../state/settings.dart';
import '../../state/smartcard.dart';
import '../../systems/smartcard/smartcard.dart';
import '../async_view.dart';
import '../auth_prompt.dart';
import 'card_format.dart';

/// 付款码。
///
/// **浅底，不铺人大红。**这一页会被调到最亮、举到别人面前，大面积深红在最高亮度
/// 下扎眼，二维码周围也是越干净越好扫。红色只留给余额那块磁贴。
///
/// 码每 30 秒换一张，与网页一致；只在这一页打开期间换，关掉就停。
class PayCodePage extends ConsumerStatefulWidget {
  const PayCodePage({super.key});

  /// 关掉之后余额与流水作废：打开这一页多半就是为了付钱。
  ///
  /// 开了「出示付款码」验证时，先过验证再打开；取消就留在原处。
  static Future<void> open(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    if (!await passGuard(context, AuthScope.payCode) || !context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => const PayCodePage(),
    ));
    invalidateBalance(container);
  }

  @override
  ConsumerState<PayCodePage> createState() => _PayCodePageState();
}

class _PayCodePageState extends ConsumerState<PayCodePage>
    with SingleTickerProviderStateMixin {
  static const _window = MethodChannel('rucgo/window');
  static const _lifetime = Duration(seconds: 30);

  /// 付款码不进共享的缓存：任何时候都不能亮出一张过期的码。
  AsyncValue<PayCode> _code = const AsyncLoading();
  late final AnimationController _countdown =
      AnimationController(vsync: this, duration: _lifetime)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed) _load();
        });

  /// 网页每 3 秒问一次这张码被扫了没有，这里照抄。
  static const _pollEvery = Duration(seconds: 3);

  /// 第几轮轮询。换码、退到后台、关页时加一，旧的那一轮看到对不上就停，它带回来
  /// 的结果也丢掉——那是上一张码的。
  int _round = 0;

  /// 扫过了：付成了或付失败了。有它时码收起来，换成结果。
  PayStatus? _outcome;

  /// 轮询出了错。码照旧亮着（人可能正在付），下面说一句查不到了。不弹登录：
  /// 每 3 秒弹一次没人受得了，点「重新查询」时才走登录。
  Object? _pollError;

  late final AppLifecycleListener _lifecycle;

  /// 打开时把屏幕调亮了没有。关页面时照着还原。
  late final bool _brightened;

  @override
  void initState() {
    super.initState();
    _window.invokeMethod<void>('secure', true);
    // 调亮与否在打开时定下；页面开着时改设置不会碰到这一页。
    _brightened = ref.read(settingsProvider).brightenPayCode;
    if (_brightened) _window.invokeMethod<void>('brighten', true);
    _load();
    // 在别处登录完成后，这一页要是停在「需要登录」，跟着重取。
    ref.listenManual(signInEpochProvider, (_, _) => _load());
    // 退到后台就不换码、不轮询，与网页 onHide 一致；回来时换一张新的。
    _lifecycle = AppLifecycleListener(
      onHide: _pause,
      onShow: () {
        if (_outcome == null) _load();
      },
    );
  }

  @override
  void dispose() {
    _round++;
    _lifecycle.dispose();
    _window.invokeMethod<void>('secure', false);
    if (_brightened) _window.invokeMethod<void>('brighten', false);
    _countdown.dispose();
    super.dispose();
  }

  void _pause() {
    _round++;
    _countdown.stop();
  }

  Future<void> _load() async {
    _pause();
    final round = _round;
    // 换码时旧码留在屏幕上，不闪成转圈：人可能正举着手机等扫。
    if (_code is! AsyncData) setState(() => _code = const AsyncLoading());
    final next =
        await AsyncValue.guard(ref.read(smartcardRepositoryProvider).payCode);
    if (!mounted || round != _round) return;
    setState(() {
      _code = next;
      _outcome = null;
      _pollError = null;
    });
    if (next case AsyncData(value: final code)) {
      _countdown.forward(from: 0);
      _poll(code, round);
    }
  }

  /// 问完一次再等 3 秒问下一次，不用定时器：服务端慢的时候，定时器会让几次请求
  /// 叠在一起。
  Future<void> _poll(PayCode code, int round) async {
    final repo = ref.read(smartcardRepositoryProvider);
    while (true) {
      await Future<void>.delayed(_pollEvery);
      if (!mounted || round != _round) return;
      final result = await AsyncValue.guard(() => repo.payStatus(code));
      if (!mounted || round != _round) return;
      switch (result) {
        case AsyncData(value: PayPending()):
          continue;
        case AsyncData(value: final status):
          _pause();
          // 付成、付失败各震一下：人多半没在看屏幕，举着手机等扫码机响。
          status is PayDone
              ? HapticFeedback.mediumImpact()
              : HapticFeedback.heavyImpact();
          setState(() => _outcome = status);
          // 钱动过了，余额与流水作废。
          if (status is PayDone) {
            invalidateBalance(ProviderScope.containerOf(context, listen: false));
          }
          return;
        case AsyncError(:final error):
          setState(() => _pollError = error);
          return;
        case AsyncLoading():
          throw StateError('AsyncValue.guard 不会返回加载中');
      }
    }
  }

  /// 「重新查询」：查一次，会话失效就去登录。
  Future<void> _retryPoll(PayCode code) async {
    final error = _pollError;
    if (error is SessionExpired) {
      await signIn(context, ref, error.system);
      return;
    }
    setState(() => _pollError = null);
    _poll(code, _round);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;

    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, 0),
              child: Row(
                children: [
                  IconButton.filled(
                    onPressed: () => Navigator.of(context).pop(),
                    style: IconButton.styleFrom(
                        backgroundColor: c.surface,
                        foregroundColor: c.textPrimary,
                        fixedSize: const Size(44, 44)),
                    icon: const Icon(Icons.close_rounded, size: 20),
                    tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  ),
                  Expanded(
                    child: Text(l10n.cardPayCode,
                        textAlign: TextAlign.center,
                        style: t.heading),
                  ),
                  const SizedBox(width: 44),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.xxl),
                  // 码收起、结果出来是在原地换：码淡出，结果淡入。
                  child: RucSwitcher(
                    alignment: Alignment.center,
                    child: switch (_outcome) {
                    final PayStatus outcome =>
                      _Outcome(key: ValueKey(outcome), status: outcome),
                    null => RucAsync(
                        key: const ValueKey('code'),
                        value: _code,
                        onRetry: _load,
                        data: (code) => Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _CodeCard(
                                code: code, countdown: _countdown, l10n: l10n),
                            if (_pollError != null)
                              Padding(
                                padding: const EdgeInsets.only(top: Gap.l),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(l10n.payStatusLost,
                                          style: t.rowMeta.copyWith(
                                              color: c.textSecondary)),
                                    ),
                                    RucTextButton(
                                      label: l10n.payStatusRetry,
                                      onPressed: () => _retryPoll(code),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                  },
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  pageInset, 0, pageInset, Gap.xl),
              child: RucButton(
                label: _outcome == null ? l10n.payRefresh : l10n.payShowAgain,
                icon: Icons.refresh_rounded,
                onPressed: _load,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 扫过之后：服务端给的标题与说法，付成了再写上金额。
///
/// 话照搬服务端的：付失败的原因五花八门（余额不足、超限额），自己编一句只会说错。
class _Outcome extends StatelessWidget {
  const _Outcome({super.key, required this.status});

  final PayStatus status;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    final (done, title, message, amount) = switch (status) {
      PayDone(:final title, :final message, :final amount) =>
        (true, title, message, amount),
      PayFailed(:final title, :final message) => (false, title, message, null),
      PayPending() => throw StateError('没扫的码不该走到结果这里'),
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 勾从小长到原大，比文字晚一点落定：这一页最要紧的就是它。
        TweenAnimationBuilder<double>(
          tween: Tween(begin: Motion.reduced(context) ? 1 : 0.6, end: 1),
          duration: Motion.page,
          curve: Motion.pageCurve,
          builder: (context, scale, icon) =>
              Transform.scale(scale: scale, child: icon),
          child: Icon(
              done ? Icons.check_circle_rounded : Icons.error_outline_rounded,
              size: 56,
              color: done ? c.positive : c.textSecondary),
        ),
        const SizedBox(height: Gap.l),
        if (amount != null) ...[
          Text(yuanSign(amount), style: t.figureL),
          const SizedBox(height: Gap.s),
        ],
        Text(title, style: t.heading, textAlign: TextAlign.center),
        if (message.isNotEmpty) ...[
          const SizedBox(height: Gap.xs),
          Text(message,
              style: t.body.copyWith(color: c.textSecondary),
              textAlign: TextAlign.center),
        ],
      ],
    );
  }
}

class _CodeCard extends StatelessWidget {
  const _CodeCard({
    required this.code,
    required this.countdown,
    required this.l10n,
  });

  final PayCode code;
  final Animation<double> countdown;
  final L10n l10n;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(Gap.xl + 6),
          decoration: ShapeDecoration(
            color: Colors.white,
            shape: rucShape(Radii.card),
          ),
          child: Column(
            children: [
              AspectRatio(
                aspectRatio: 1,
                child: Semantics(
                  label: l10n.cardPayCode,
                  image: true,
                  child: CustomPaint(painter: _QrPainter(code.payload)),
                ),
              ),
              const SizedBox(height: Gap.l + 2),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: AnimatedBuilder(
                  animation: countdown,
                  builder: (context, _) => LinearProgressIndicator(
                    value: 1 - countdown.value,
                    minHeight: 4,
                    backgroundColor: const Color(0xFFEEECE8),
                    color: const Color(0xFF161413),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: Gap.xl),
        Text(yuanSign(code.balance), style: t.figureL),
        const SizedBox(height: Gap.xs),
        Text(l10n.cardBalance, style: t.body.copyWith(color: c.textSecondary)),
      ],
    );
  }
}

/// 按字节模式编码付款码，黑块画在白底上。
///
/// 码卡固定白底黑块，不跟主题走：深色主题下反色的二维码不少读卡机认不出。
class _QrPainter extends CustomPainter {
  _QrPainter(this.payload)
      : _image = QrImage(QrCode.fromUint8List(
          data: payload,
          errorCorrectLevel: QrErrorCorrectLevel.M,
        ));

  final Uint8List payload;
  final QrImage _image;

  @override
  void paint(Canvas canvas, Size size) {
    final n = _image.moduleCount;
    final cell = size.width / n;
    final paint = Paint()
      ..color = const Color(0xFF161413)
      ..isAntiAlias = false;
    for (var row = 0; row < n; row++) {
      for (var col = 0; col < n; col++) {
        if (_image.isDark(row, col)) {
          // 每格多画半个像素，免得相邻两格之间漏出一道白缝。
          canvas.drawRect(
              Rect.fromLTWH(col * cell, row * cell, cell + 0.5, cell + 0.5),
              paint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.payload != payload;
}
