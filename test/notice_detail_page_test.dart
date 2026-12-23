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
    widget.params.onWebViewCreated?.call(widget.params.controllerFromPlatform?.call(controller) ?? controller);
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand(key: ValueKey('web'));
}

class _Controller extends Fake with MockPlatformInterfaceMixin implements PlatformInAppWebViewController {
  _Controller(this.web);

  final _Web web;

  @override
  void addJavaScriptHandler({required String handlerName, required Function callback}) => web.report = callback;
}

void main() {
  testWidgets('正文用纹理合成，高度停下来才改；太长的换成混合合成，不截断', (tester) async {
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
              attachments: const [],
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
    double height() => tester.getSize(find.byKey(const ValueKey('web'), skipOffstage: false)).height;

    expect(web.made.single.useHybridComposition, isFalse);
    web.report([600]);
    await tester.pump(const Duration(milliseconds: 60));
    web.report([900]);
    await tester.pump(const Duration(milliseconds: 60));
    expect(height(), 480);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(height(), 900);
    expect(web.made, hasLength(1));

    final tall = 9000 / tester.view.devicePixelRatio;
    web.report([tall]);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(height(), tall);
    expect([for (final s in web.made) s.useHybridComposition], [false, true]);

    // 量出来又短了一些，不来回换。
    web.report([1000]);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(height(), 1000);
    expect(web.made, hasLength(2));
  });
}
