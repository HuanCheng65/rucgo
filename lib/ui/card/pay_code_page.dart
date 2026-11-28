import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr/qr.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/smartcard/smartcard.dart';
import '../app_context.dart';
import '../failure.dart';
import '../web_page.dart';
import 'card_format.dart';

/// 付款码。
///
/// **浅底，不铺人大红。**这一页会被调到最亮、举到别人面前，大面积深红在最高亮度
/// 下扎眼，二维码周围也是越干净越好扫。红色只留给余额那块磁贴。
///
/// 码每 30 秒换一张，与网页一致；只在这一页打开期间换，关掉就停。
class PayCodePage extends StatefulWidget {
  const PayCodePage({super.key, required this.app});

  final AppContext app;

  static Future<void> open(BuildContext context, AppContext app) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => PayCodePage(app: app),
      ));

  @override
  State<PayCodePage> createState() => _PayCodePageState();
}

class _PayCodePageState extends State<PayCodePage>
    with SingleTickerProviderStateMixin {
  static const _window = MethodChannel('rucgo/window');
  static const _lifetime = Duration(seconds: 30);

  Loadable<PayCode> _code = const Loading();
  late final AnimationController _countdown =
      AnimationController(vsync: this, duration: _lifetime)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed) _load();
        });

  @override
  void initState() {
    super.initState();
    _window.invokeMethod<void>('showingSecret', true);
    _load();
  }

  @override
  void dispose() {
    _window.invokeMethod<void>('showingSecret', false);
    _countdown.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _countdown.stop();
    // 换码时旧码留在屏幕上，不闪成转圈：人可能正举着手机等扫。
    if (_code is! Ready) setState(() => _code = const Loading());
    final next = await loadInto(widget.app.smartcard.payCode);
    if (!mounted) return;
    setState(() => _code = next);
    if (next is Ready) _countdown.forward(from: 0);
  }

  Future<void> _signIn(NeedsLogin<PayCode> state) async {
    if (await presentLogin(context, widget.app, state.system) && mounted) {
      await _load();
    }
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
                        style: t.cardTitle.copyWith(fontSize: 17)),
                  ),
                  const SizedBox(width: 44),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.xxl),
                  child: switch (_code) {
                    Loading() => RucMessage.loading(),
                    NeedsLogin() && final state => RucNeedsLogin(
                        system: state.system, onSignIn: () => _signIn(state)),
                    Failed(error: final error) =>
                      RucFailure(error: error, onRetry: _load),
                    Ready(value: final code) => _CodeCard(
                        code: code, countdown: _countdown, l10n: l10n),
                  },
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  pageInset, 0, pageInset, Gap.xl),
              child: RucPillButton(
                label: l10n.payRefresh,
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
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(32),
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
