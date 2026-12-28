// ignore_for_file: depend_on_referenced_packages
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/session_store.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/ui/login_page.dart';

/// 没有网页内核的替身：加载完由测试来说，记下刷新了几次。
class _Web extends InAppWebViewPlatform {
  late VoidCallback loaded;
  int reloads = 0;

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(PlatformInAppWebViewWidgetCreationParams params) =>
      _View(params, this);
}

class _View extends PlatformInAppWebViewWidget {
  _View(super.params, this.web) : super.implementation();

  final _Web web;
  late final _controller = params.controllerFromPlatform?.call(_Controller(web));
  bool _created = false;

  @override
  Widget build(BuildContext context) {
    if (!_created) {
      _created = true;
      params.onWebViewCreated?.call(_controller);
      web.loaded = () => params.onLoadStop?.call(_controller, null);
    }
    return const SizedBox.expand();
  }

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) =>
      params.controllerFromPlatform!(controller) as T;

  @override
  void dispose() {}
}

class _Controller extends Fake with MockPlatformInterfaceMixin implements PlatformInAppWebViewController {
  _Controller(this.web);

  final _Web web;

  @override
  Future<WebUri?> getUrl() async => null;

  @override
  Future<void> reload() async => web.reloads++;
}

class _Store implements SessionStore {
  @override
  Future<int> harvest(List<Uri> origins) async => 1;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('登录页不该用到 ${invocation.memberName}');
}

class _Manager implements SessionManager {
  Object? fail;

  @override
  bool loginFormOpen = false;

  @override
  Future<Never> probe(RemoteSystem system, {List<String>? hops, bool refresh = true}) async =>
      throw fail ?? SessionExpired(system, system.probe, system.probe);

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('登录页不该用到 ${invocation.memberName}');
}

void main() {
  testWidgets('验证没跑成：不露原始报错，给「重试」；能刷新', (tester) async {
    final web = _Web();
    InAppWebViewPlatform.instance = web;
    final manager = _Manager()..fail = const FormatException('Unexpected character <html>');
    await tester.pumpWidget(MaterialApp(
      theme: rucTheme(Brightness.light),
      locale: const Locale('zh'),
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: LoginPage(provider: casProvider, verifyWith: portalSystem, store: _Store(), manager: manager),
    ));
    await tester.pumpAndSettle();
    web.loaded();
    await tester.pumpAndSettle();
    expect(find.textContaining('Unexpected'), findsNothing);
    expect(find.text('重试'), findsOneWidget);

    // 再查一次，这回只是还没登好：不再说出错。
    manager.fail = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsNothing);

    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(web.reloads, 1);
  });
}
