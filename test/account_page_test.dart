import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/hall_history.dart';
import 'package:rucgo/state/hall_history.dart';
import 'package:rucgo/agent/tasks/task_store.dart';
import 'package:rucgo/state/tasks.dart' show taskStoreProvider;
import 'package:rucgo/agent/chat_store.dart';
import 'package:rucgo/state/assistant.dart';
import 'package:rucgo/state/chat_history.dart';
import 'package:rucgo/state/authorization.dart';
import 'package:rucgo/auth/session_manager.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/systems/portal/identity.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/ui/app_restart.dart';
import 'package:rucgo/ui/settings/account_page.dart';
import 'agent/fake_data.dart' show FixedAuthSettings, NoCheckModel;
import 'support/reminders.dart';

const _student = Identity(
  code: '2026000000', name: '某某', category: '学生', alumni: false,
  orgCode: '101700', orgName: '信息学院', levelText: '硕士');
const _alumni = Identity(
  code: '2022000000', name: '某某', category: '校友', alumni: true,
  orgCode: '101700', orgName: '信息学院');

class _Portal implements PortalRepository {
  _Portal({this.guest = false});

  /// 从没登录过。
  final bool guest;

  @override
  Future<Account> account() async => guest
      ? throw SessionExpired(portalSystem, portalSystem.probe, portalSystem.probe)
      : const Account(identities: [_student, _alumni], currentCode: '2026000000');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('账号页不该用到 ${invocation.memberName}');
}

/// 微人大一直没有答案。
class _Stuck extends _Sessions {
  @override
  Future<Never> probe(RemoteSystem system, {List<String>? hops, bool refresh = true}) => Completer<Never>().future;
}

/// 微人大没登录。
class _Sessions implements SessionManager {
  @override
  Future<Never> probe(RemoteSystem system, {List<String>? hops, bool refresh = true}) async =>
      throw SessionExpired(system, system.probe, system.probe);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('账号页不该用到 ${invocation.memberName}');
}

class _Switch implements IdentitySwitch {
  final switched = <String>[];
  var signedOut = 0;

  @override
  Future<void> switchTo(Identity identity) async => switched.add(identity.code);

  @override
  Future<void> signOut() async => signedOut++;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('账号页不该用到 ${invocation.memberName}');
}

void main() {
  Future<void> show(WidgetTester tester, _Switch switcher, void Function() onBuild,
      {SessionManager? sessions, bool guest = false, Widget home = const AccountPage()}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(AppRestart(
      builder: (key) {
        onBuild();
        return ProviderScope(
          key: key,
          retry: (_, _) => null,
          overrides: [
      chatStoreProvider.overrideWithValue(MemoryChatStore()),
      preferencesProvider.overrideWithValue(MemoryPrefs()),
      authLogProvider.overrideWithValue(MemoryAuthLog()),
      hallHistoryProvider.overrideWithValue(MemoryHallHistory()),
      taskStoreProvider.overrideWithValue(MemoryTaskStore()),
      authSettingsProvider.overrideWith(FixedAuthSettings.new),
      checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
            portalRepositoryProvider.overrideWithValue(_Portal(guest: guest)),
            sessionManagerProvider.overrideWithValue(sessions ?? _Sessions()),
            identitySwitchProvider.overrideWithValue(switcher),
          ],
          child: MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            theme: rucTheme(Brightness.light),
            home: home,
          ),
        );
      },
    ));
    // 有转圈时停不下来，只推几帧。
    if (sessions == null) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('微人大查了半分钟没有答案：转圈换成登录按钮', (tester) async {
    await show(tester, _Switch(), () {}, sessions: _Stuck());
    expect(find.text('登录'), findsOneWidget); // 只有组名
    await tester.pump(campusProbeLimit);
    await tester.pump();
    expect(find.text('登录'), findsNWidgets(2));
  });

  testWidgets('点另一个身份就切过去，切完整个界面从头来过', (tester) async {
    final switcher = _Switch();
    var builds = 0;
    await show(tester, switcher, () => builds++);

    expect(find.text('学生 · 硕士 · 信息学院'), findsOneWidget);
    // 校友身份还没当过当前身份，层次不知道，就不写。
    expect(find.text('2022000000 · 信息学院'), findsOneWidget);
    // 统一身份认证登着，微人大没登，给登录按钮。
    expect(find.text('已登录'), findsOneWidget);
    expect(find.text('登录'), findsWidgets);

    // 当前那个点了没用。
    await tester.tap(find.text('学生'));
    await tester.pumpAndSettle();
    expect(switcher.switched, isEmpty);

    await tester.tap(find.text('校友'));
    await tester.pumpAndSettle();
    expect(switcher.switched, ['2022000000']);
    expect(builds, 2);
  });

  testWidgets('退出登录在账号页最下面，确认后退出并从头来过', (tester) async {
    final switcher = _Switch();
    var builds = 0;
    await show(tester, switcher, () => builds++);

    await tester.scrollUntilVisible(find.text('退出登录'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('退出登录'));
    await tester.pumpAndSettle();
    expect(find.text('将清除数智人大与微人大的登录状态，再次使用需重新登录。'), findsOneWidget);
    // 确认框的标题、按钮与页面上的那一行同名：点确认框里的按钮。
    await tester.tap(find.text('退出登录').last);
    await tester.pumpAndSettle();
    expect(switcher.signedOut, 1);
    expect(builds, 2);
  });

  testWidgets('没登录：账号卡写「未登录」与「登录」；账号页没有身份与退出登录', (tester) async {
    await show(tester, _Switch(), () {}, guest: true, home: const Scaffold(body: AccountCard()));
    expect(find.text('未登录'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await show(tester, _Switch(), () {}, guest: true);
    expect(find.text('身份'), findsNothing);
    expect(find.text('退出登录'), findsNothing);
    expect(find.text('登录'), findsWidgets);
  });
}
