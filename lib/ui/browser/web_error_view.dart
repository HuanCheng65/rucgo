import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/motion.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import 'browser_actions.dart';
import 'tabs.dart';
import 'web_error.dart';

/// 主页面没能加载出来时盖在网页上的一页。
///
/// 一句大字标题说清是哪种情况，是这一页的主角；下面写下一步怎么办，再下面是重试。
/// 网站地址放在标题上方，错误代码放在最下面，向学校报修时照抄即可。
///
/// 没有网络时不用用户去点：隔几秒看一眼网络，通了就自己重新加载。
class WebErrorView extends StatefulWidget {
  const WebErrorView({
    super.key,
    required this.tab,
    required this.error,
    required this.onRetry,
  });

  final BrowserTab tab;
  final WebError error;
  final VoidCallback onRetry;

  @override
  State<WebErrorView> createState() => _WebErrorViewState();
}

class _WebErrorViewState extends State<WebErrorView> {
  static const _backoff = [
    Duration(seconds: 3),
    Duration(seconds: 6),
    Duration(seconds: 12),
    Duration(seconds: 15),
  ];

  Timer? _watch;
  late final AppLifecycleListener _lifecycle;
  bool _foreground = true;
  bool _probing = false;
  int _attempts = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onHide: _pause,
      onPause: _pause,
      onResume: _resume,
    );
    if (widget.error.kind == WebErrorKind.offline) _schedule();
  }

  void _pause() {
    _foreground = false;
    _watch?.cancel();
    _watch = null;
  }

  void _resume() {
    _foreground = true;
    if (widget.error.kind != WebErrorKind.offline) return;
    _attempts = 0;
    unawaited(_probe());
  }

  void _schedule() {
    _watch?.cancel();
    if (!_foreground || !mounted || widget.error.kind != WebErrorKind.offline) return;
    final delay = _backoff[_attempts.clamp(0, _backoff.length - 1)];
    _watch = Timer(delay, _probe);
  }

  /// 能解析出这个网站的地址，就说明网络回来了。
  Future<void> _probe() async {
    if (_probing || !_foreground || !mounted) return;
    _probing = true;
    try {
      await InternetAddress.lookup(widget.tab.url.host);
    } on SocketException {
      _probing = false;
      _attempts++;
      _schedule();
      return;
    }
    _probing = false;
    _watch?.cancel();
    _watch = null;
    if (mounted) widget.onRetry();
  }

  @override
  void dispose() {
    _watch?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final host = widget.tab.url.host;
    final kind = widget.error.kind;
    final (title, body) = switch (kind) {
      WebErrorKind.offline => (l10n.webErrorOffline, l10n.webErrorOfflineBody),
      WebErrorKind.timeout => (
        l10n.webErrorTimeout,
        l10n.webErrorTimeoutBody(host),
      ),
      WebErrorKind.notFound => (
        l10n.webErrorNotFound,
        l10n.webErrorNotFoundBody(host),
      ),
      WebErrorKind.insecure => (
        l10n.webErrorInsecure,
        l10n.webErrorInsecureBody(host),
      ),
      WebErrorKind.other => (l10n.webErrorOther, l10n.webErrorOtherBody(host)),
    };

    return ColoredBox(
      color: c.background,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: pageInset + Gap.xs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Spacer(flex: 2),
            DecoratedBox(
              decoration: ShapeDecoration(
                color: c.surface,
                shape: rucShape(Radii.inner),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Gap.m - 2,
                  vertical: Gap.xs + 1,
                ),
                child: Text(host, style: t.rowMeta),
              ),
            ),
            const SizedBox(height: Gap.l),
            Text(title, style: t.pageTitle),
            const SizedBox(height: Gap.m),
            Text(body, style: t.body),
            const SizedBox(height: Gap.xl),
            Wrap(
              spacing: Gap.s,
              runSpacing: Gap.s,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                RucOutlineButton(
                  label: l10n.webRetry,
                  onPressed: widget.onRetry,
                ),
                if (kind != WebErrorKind.offline)
                  RucTextButton(
                    label: l10n.webOpenInBrowser,
                    onPressed: () =>
                        openInSystemBrowser(context, widget.tab.url),
                  ),
              ],
            ),
            if (kind == WebErrorKind.offline) ...[
              const SizedBox(height: Gap.l),
              Row(
                children: [
                  const _Waiting(),
                  const SizedBox(width: Gap.s),
                  Text(l10n.webWaitingNetwork, style: t.rowMeta),
                ],
              ),
            ],
            const Spacer(flex: 3),
            Text(
              widget.error.code,
              style: t.rowMeta.copyWith(color: c.textTertiary),
            ),
            const SizedBox(height: Gap.l),
          ],
        ),
      ),
    );
  }
}

/// 正在等网络：一个人大红圆点缓缓明暗。减少动态效果时常亮。
class _Waiting extends StatefulWidget {
  const _Waiting();

  @override
  State<_Waiting> createState() => _WaitingState();
}

class _WaitingState extends State<_Waiting>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _pulse.value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: Tween(begin: 0.25, end: 1.0).animate(_pulse),
    child: SizedBox.square(
      dimension: 8,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.colors.brand,
          shape: BoxShape.circle,
        ),
      ),
    ),
  );
}
