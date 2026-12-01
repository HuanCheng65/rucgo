import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/auth.dart';
import 'package:rucgo/state/settings.dart';
import 'package:rucgo/ui/settings/card_settings_page.dart';

import 'support/auth.dart';
import 'support/settings.dart';

AppSettings _guarding(Set<AuthScope> scopes, [AuthGrace grace = AuthGrace.oneMinute]) =>
    AppSettings(
      theme: ThemeMode.system,
      locale: null,
      brightenPayCode: true,
      guarded: scopes,
      grace: grace,
    );

void main() {
  group('验证这道门', () {
    test('没开的那一处直接放行，不弹验证', () async {
      final auth = FakeAuth();
      final gate = AuthGate(auth);

      expect(await gate.guard(_guarding({}), AuthScope.payCode, '…'), isTrue);
      expect(auth.asked, 0);
    });

    test('验证过一次，有效期内几处共用；退到后台就作废', () async {
      final auth = FakeAuth();
      final gate = AuthGate(auth);
      final settings = _guarding({AuthScope.cardFace, AuthScope.payCode});

      expect(await gate.guard(settings, AuthScope.cardFace, '…'), isTrue);
      expect(await gate.guard(settings, AuthScope.payCode, '…'), isTrue);
      expect(auth.asked, 1);

      gate.forget();
      expect(gate.wouldAsk(settings, AuthScope.payCode), isTrue);
      await gate.guard(settings, AuthScope.payCode, '…');
      expect(auth.asked, 2);
    });

    test('「每次都验证」就每次都问', () async {
      final auth = FakeAuth();
      final gate = AuthGate(auth);
      final settings = _guarding({AuthScope.payCode}, AuthGrace.always);

      await gate.guard(settings, AuthScope.payCode, '…');
      await gate.guard(settings, AuthScope.payCode, '…');
      expect(auth.asked, 2);
    });

    test('取消就是不放行，不算出错；取消不计入有效期', () async {
      final auth = FakeAuth()
        ..answer = const LocalAuthException(code: LocalAuthExceptionCode.userCanceled);
      final gate = AuthGate(auth);
      final settings = _guarding({AuthScope.scan});

      expect(await gate.guard(settings, AuthScope.scan, '…'), isFalse);
      expect(gate.wouldAsk(settings, AuthScope.scan), isTrue);
    });

    test('被锁定要说出来，不能当成取消', () async {
      final auth = FakeAuth()
        ..answer = const LocalAuthException(
            code: LocalAuthExceptionCode.biometricLockout);
      final gate = AuthGate(auth);

      expect(
        () => gate.guard(_guarding({AuthScope.scan}), AuthScope.scan, '…'),
        throwsA(isA<AuthUnavailable>().having((e) => e.lockedOut, 'lockedOut', isTrue)),
      );
    });
  });

  group('校园卡设置页', () {
    Future<ProviderContainer> show(WidgetTester tester, FakeAuth auth) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        retry: (_, _) => null,
        overrides: [
          settingsProvider.overrideWith(MemorySettings.new),
          authGateProvider.overrideWithValue(AuthGate(auth)),
        ],
        child: MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          theme: rucTheme(Brightness.light),
          home: const CardSettingsPage(),
        ),
      ));
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(tester.element(find.byType(CardSettingsPage)));
    }

    testWidgets('开一项要先过验证；取消就还是关着', (tester) async {
      final auth = FakeAuth()..answer = false;
      final container = await show(tester, auth);

      await tester.tap(find.text('出示校园码'));
      await tester.pumpAndSettle();
      expect(auth.asked, 1);
      expect(container.read(settingsProvider).guarded, isEmpty);

      auth.answer = true;
      await tester.tap(find.text('出示校园码'));
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).guarded, {AuthScope.payCode});
    });

    testWidgets('一项都没开时不显示有效期；开了一项才出现，选了就存', (tester) async {
      final container = await show(tester, FakeAuth()..answer = true);
      expect(find.text('每次都验证'), findsNothing);

      await tester.tap(find.text('出示卡面'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('每次都验证'));
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).grace, AuthGrace.always);
    });

    testWidgets('出示校园码时调高亮度在「校园码」一组里', (tester) async {
      final container = await show(tester, FakeAuth());
      expect(find.text('校园码'), findsOneWidget);
      await tester.tap(find.text('出示校园码时调高亮度'));
      await tester.pumpAndSettle();
      expect(container.read(settingsProvider).brightenPayCode, isFalse);
    });

    testWidgets('设备没设锁屏密码：说明原因，开关全灰', (tester) async {
      final auth = FakeAuth()..supported = false;
      final container = await show(tester, auth);

      expect(find.text('此设备未设置锁屏密码'), findsOneWidget);
      await tester.tap(find.text('出示卡面'));
      await tester.pumpAndSettle();
      expect(auth.asked, 0);
      expect(container.read(settingsProvider).guarded, isEmpty);
    });
  });
}
