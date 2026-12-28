import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../../design/motion.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';

/// 往 [WebScroller] 的网页里送脚本。网页还没准备好时先攒着，好了按顺序送。
class WebScrollerController {
  InAppWebViewController? _web;
  bool _ready = false;
  final _waiting = <String>[];

  void run(String source) {
    if (_ready) {
      unawaited(_web!.evaluateJavascript(source: source));
    } else {
      _waiting.add(source);
    }
  }

  void _open() {
    if (_ready || _web == null) return;
    _ready = true;
    _waiting
      ..forEach(run)
      ..clear();
  }
}

/// 铺满一页、自己滚的网页，放在 [RucPage.scroller] 上。
///
/// 不把网页嵌在 App 的列表里：嵌进去要么内容多高就画多高，长文超过显卡能画的上限，也太占内存；
/// 要么两边各滚各的再对齐，网页总慢一两帧，交接的地方会跳。整页只有一个东西在滚，就没有这些事。
/// 所以页眉、附件、按钮都排进网页，点了用 [handlers] 交回来。
///
/// 上面让出状态栏与顶栏，下面让出手势条，写在根元素的 `--top` 与 `--bottom` 上，变了会更新。
/// 网页里的脚本准备好以后调 `ready` 这个处理器，不调的等加载完。
class WebScroller extends StatefulWidget {
  const WebScroller({
    super.key,
    required this.document,
    required this.controller,
    required this.settings,
    required this.onLink,
    this.baseUrl,
    this.handlers = const {},
    this.cover,
  });

  /// 整个网页，参数是写在 `<html style="…">` 里的那几个变量。只在创建时排一次。
  final String Function(String insets) document;
  final WebScrollerController controller;
  final InAppWebViewSettings settings;
  final String? baseUrl;

  /// 网页里 `window.flutter_inappwebview.callHandler(名字, …)` 调的。
  final Map<String, void Function(List<dynamic> args)> handlers;

  /// 点了链接。页面自己从不跳走。
  final void Function(Uri uri) onLink;

  /// 网页出来之前先垫着的，画在页面底色上。
  final Widget? cover;

  @override
  State<WebScroller> createState() => _WebScrollerState();
}

class _WebScrollerState extends State<WebScroller> {
  bool _shown = false;
  EdgeInsets? _insets;
  late final String _page = widget.document(_vars);

  double _y = 0;
  final _fingers = <int>{};
  Timer? _still;

  String get _vars => '--top: ${_insets!.top}px; --bottom: ${_insets!.bottom}px';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final padding = MediaQuery.paddingOf(context);
    final insets = EdgeInsets.only(top: padding.top + barHeight, bottom: padding.bottom + Gap.xxl);
    if (_insets == insets) return;
    final first = _insets == null;
    _insets = insets;
    if (!first) widget.controller.run("document.documentElement.style.cssText = '$_vars'");
  }

  @override
  void dispose() {
    _still?.cancel();
    super.dispose();
  }

  void _onScroll(double y) {
    if (!mounted || y == _y) return;
    final delta = y - _y;
    _y = y;
    ScrollUpdateNotification(metrics: _metrics, context: context, scrollDelta: delta).dispatch(context);
    _settleSoon();
  }

  /// 网页不说什么时候停。手指离开、又有一会儿没动，就当停了。
  void _settleSoon() {
    _still?.cancel();
    if (_fingers.isNotEmpty) return;
    _still = Timer(const Duration(milliseconds: 120), () {
      if (mounted) ScrollEndNotification(metrics: _metrics, context: context).dispatch(context);
    });
  }

  ScrollMetrics get _metrics => FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: double.infinity,
        pixels: _y,
        viewportDimension: context.size?.height,
        axisDirection: AxisDirection.down,
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
      );

  void _lift(PointerEvent event) {
    _fingers.remove(event.pointer);
    _settleSoon();
  }

  void _show() {
    if (mounted && !_shown) setState(() => _shown = true);
  }

  void _ready() {
    widget.controller._open();
    _show();
  }

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [
          Listener(
            onPointerDown: (event) => _fingers.add(event.pointer),
            onPointerUp: _lift,
            onPointerCancel: _lift,
            child: InAppWebView(
              initialData: InAppWebViewInitialData(
                data: _page,
                baseUrl: widget.baseUrl == null ? null : WebUri(widget.baseUrl!),
              ),
              initialSettings: widget.settings
                // 用纹理合成，与内置浏览器一样：混合合成下滚动很卡，浮在上面的玻璃按钮也取不到
                // 背后的内容。
                ..useHybridComposition = false
                ..useShouldOverrideUrlLoading = true
                ..transparentBackground = true
                ..verticalScrollBarEnabled = false
                ..supportZoom = false,
              gestureRecognizers: {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)},
              onWebViewCreated: (controller) {
                widget.controller._web = controller;
                for (final MapEntry(:key, :value) in {...widget.handlers, 'ready': (List<dynamic> _) => _ready()}.entries) {
                  controller.addJavaScriptHandler(
                    handlerName: key,
                    callback: (args) {
                      if (mounted) value(args);
                      return null;
                    },
                  );
                }
              },
              onPageCommitVisible: (_, _) => _show(),
              onLoadStop: (_, _) => _ready(),
              onScrollChanged: (_, _, y) => _onScroll(y / MediaQuery.devicePixelRatioOf(context)),
              shouldOverrideUrlLoading: (_, action) async {
                final url = action.request.url;
                if (url != null && mounted) widget.onLink(Uri.parse(url.toString()));
                return NavigationActionPolicy.CANCEL;
              },
            ),
          ),
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: _shown ? 0 : 1,
              duration: Motion.enter,
              curve: Motion.enterCurve,
              child: ColoredBox(
                color: context.colors.background,
                child: widget.cover ?? (_shown ? null : const Center(child: RucDelayedSpinner(size: 22))),
              ),
            ),
          ),
        ],
      );
}

/// 令牌写成 CSS。
String cssColor(Color color) {
  final v = color.toARGB32();
  return '#${(v & 0xffffff).toRadixString(16).padLeft(6, '0')}${(v >> 24).toRadixString(16).padLeft(2, '0')}';
}

String cssText(TextStyle style, {Color? color, double? height}) =>
    'font-size:${style.fontSize}px;font-weight:${(style.fontWeight ?? FontWeight.w400).value};'
    'line-height:${height ?? style.height ?? 1.3};letter-spacing:${style.letterSpacing ?? 0}px;'
    'color:${cssColor(color ?? style.color!)};';
