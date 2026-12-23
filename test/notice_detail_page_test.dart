// ignore_for_file: depend_on_referenced_packages
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/portal/notice.dart';
import 'package:rucgo/ui/notices/notice_detail_page.dart';

/// 没有网页内核的替身：记下每次创建用的设置，高度由测试报。
class _Web extends InAppWebViewPlatform {
  final made = <InAppWebViewSettings>[];
  late Function report;
  late VoidCallback loaded;

  /// 网页自己滚到哪里，屏幕像素。
  final scrolled = ValueNotifier<int>(0);

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(PlatformInAppWebViewWidgetCreationParams params) =>
      _View(params, this);
}

class _View extends PlatformInAppWebViewWidget {
  _View(super.params, this.web) : super.implementation();

  final _Web web;

  @override
  Widget build(BuildContext context) => _Body(key: params.key, web: web, params: params);

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      params.controllerFromPlatform!(controller) as T;

  @override
  void dispose() {}
}

class _Body extends StatefulWidget {
  const _Body({super.key, required this.web, required this.params});

  final _Web web;
  final PlatformInAppWebViewWidgetCreationParams params;

  @override
  State<_Body> createState() => _BodyState();
}

class _BodyState extends State<_Body> {
  @override
  void initState() {
    super.initState();
    widget.web.made.add(widget.params.initialSettings!);
    final controller = _Controller(widget.web);
    final outer = widget.params.controllerFromPlatform?.call(controller) ?? controller;
    widget.params.onWebViewCreated?.call(outer);
    widget.web.loaded = () => widget.params.onLoadStop?.call(outer, null);
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand(key: ValueKey('web'));
}

class _Controller extends Fake with MockPlatformInterfaceMixin implements PlatformInAppWebViewController {
  _Controller(this.web);

  final _Web web;

  @override
  void addJavaScriptHandler({required String handlerName, required Function callback}) => web.report = callback;

  @override
  Future<void> scrollTo({required int x, required int y, bool animated = false}) async => web.scrolled.value = y;
}

Future<_Web> _open(WidgetTester tester, {int files = 0}) async {
  final web = _Web();
  InAppWebViewPlatform.instance = web;
  await tester.pumpWidget(ProviderScope(
    overrides: [
      noticeDetailProvider(1).overrideWith((ref) async => NoticeDetail(
            id: 1,
            articleId: 1,
            title: '示例通知',
            org: '示例部门',
            publishedAt: DateTime(2026, 12, 20),
            categories: const ['公告'],
            visitCount: 3,
            contentHtml: '<p>正文</p>',
            attachments: [
              for (var i = 1; i <= files; i++) NoticeAttachment(name: '附件 $i.pdf', url: Uri.parse('https://example.com/$i')),
            ],
          )),
    ],
    child: MaterialApp(
      theme: rucTheme(Brightness.light),
      locale: const Locale('zh'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const NoticeDetailPage(id: 1, title: '示例通知'),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return web;
}

final _web = find.byKey(const ValueKey('web'), skipOffstage: false);

Future<void> _report(WidgetTester tester, _Web web, double height) async {
  web.report([height]);
  await tester.pump(const Duration(milliseconds: 150));
  await tester.pump();
}

void main() {
  testWidgets('正文用纹理合成，高度停下来才改', (tester) async {
    final web = await _open(tester);
    expect(web.made.single.useHybridComposition, isFalse);
    web.report([500]);
    await tester.pump(const Duration(milliseconds: 60));
    web.report([550]);
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getSize(_web).height, 480);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(tester.getSize(_web).height, 550);
  });

  testWidgets('长文只画一屏：滚动的每一帧，网页的位置与它自己滚的合起来都对得上', (tester) async {
    final web = await _open(tester, files: 2);
    const long = 20000.0;
    await _report(tester, web, long);
    final screen = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(tester.getSize(_web).height, screen);

    final position = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    double inner() => web.scrolled.value / tester.view.devicePixelRatio;
    final start = tester.getTopLeft(_web).dy;
    void check() => expect(tester.getTopLeft(_web).dy - inner(), closeTo(start - position.pixels, 0.5));

    var fixed = 0;
    for (final speed in [-6000.0, 4000.0]) {
      await tester.fling(find.byType(Scrollable).first, Offset(0, speed.sign * 200), speed.abs());
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        check();
        if (inner() > 0) {
          fixed++;
          expect(tester.getTopLeft(_web).dy, closeTo(0, 0.5));
        }
      }
    }
    expect(fixed, greaterThan(60));

    // 末尾跟着列表走，附件接在正文后面。
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    await tester.pump();
    check();
    expect(inner(), long - screen);
    expect(tester.getBottomLeft(_web).dy, lessThan(tester.getTopLeft(find.text('附件 1.pdf')).dy));

    // 重新加载的网页回到了开头，补滚一次。
    web.scrolled.value = 0;
    web.loaded();
    await tester.pump();
    await tester.pump();
    expect(inner(), long - screen);
    expect(web.made, hasLength(1));
  });
}
