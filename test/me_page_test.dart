import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/memory.dart';
import 'package:rucgo/state/assistant.dart';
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
import 'package:rucgo/ui/me/me_page.dart';
import 'agent/fake_data.dart' show FixedAuthSettings, NoCheckModel;

const _student = Identity(
  code: '2026000000', name: '某某', category: '学生', alumni: false,
  orgCode: '101700', orgName: '信息学院', levelText: '硕士');
const _alumni = Identity(
  code: '2022000000', name: '某某', category: '校友', alumni: true,
  orgCode: '101700', orgName: '信息学院');

class _Portal implements PortalRepository {
  @override
  Future<Account> account() async =>
      const Account(identities: [_student, _alumni], currentCode: '2026000000');

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('「我」不该用到 ${invocation.memberName}');
}

/// 微人大没登录。
class _Sessions implements SessionManager {
  @override
  Future<Never> probe(RemoteSystem system, {List<String>? hops, bool refresh = true}) async =>
      throw SessionExpired(system, system.probe, system.probe);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('「我」不该用到 ${invocation.memberName}');
}

class _Switch implements IdentitySwitch {
  final switched = <String>[];

  @override
  Future<void> switchTo(Identity identity) async => switched.add(identity.code);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('「我」不该用到 ${invocation.memberName}');
}

void main() {
  testWidgets('点另一个身份就切过去，切完整个界面从头来过', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final switcher = _Switch();
    var builds = 0;

    await tester.pumpWidget(AppRestart(
      builder: (key) {
        builds++;
        return ProviderScope(
          key: key,
          retry: (_, _) => null,
          overrides: [
      assistantMemoryProvider.overrideWithValue(InMemoryMemoryStore()),
      conversationLogProvider.overrideWithValue(InMemoryConversationLog()),
      authLogProvider.overrideWithValue(MemoryAuthLog()),
      authSettingsProvider.overrideWith(FixedAuthSettings.new),
      checkModelFactoryProvider.overrideWithValue((_) => const NoCheckModel()),
            portalRepositoryProvider.overrideWithValue(_Portal()),
            sessionManagerProvider.overrideWithValue(_Sessions()),
            identitySwitchProvider.overrideWithValue(switcher),
          ],
          child: MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            locale: const Locale('zh'),
            theme: rucTheme(Brightness.light),
            home: const MePage(),
          ),
        );
      },
    ));
    await tester.pumpAndSettle();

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
}
