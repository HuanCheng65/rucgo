import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/booking.dart';
import 'package:rucgo/state/grade_watch.dart';
import 'package:rucgo/state/hall.dart';
import 'package:rucgo/state/onboarding.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/state/smartcard.dart';
import 'package:rucgo/state/term_calendar.dart';
import 'package:rucgo/state/tile_grid.dart';
import 'package:rucgo/state/today_tiles.dart';
import 'package:rucgo/systems/portal/portal_repository.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/ui/today/today_page.dart';
import 'package:rucgo/ui/welcome/app_entry.dart';
import 'package:rucgo/ui/welcome/welcome_page.dart';

import 'support/reminders.dart' show MemoryPrefs;

/// 只回答「本机有没有登录过的账号」的门户。
class _Portal implements PortalRepository {
  _Portal({required this.signedIn});

  final bool signedIn;

  @override
  Future<bool> hasAccount() async => signedIn;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('欢迎页不该用到 ${invocation.memberName}');
}

Future<bool> _welcomeDue(MemoryPrefs prefs, {required bool signedIn}) {
  final container = ProviderContainer(overrides: [
    preferencesProvider.overrideWithValue(prefs),
    portalRepositoryProvider.overrideWithValue(_Portal(signedIn: signedIn)),
  ]);
  addTearDown(container.dispose);
  return container.read(welcomeProvider.future);
}

Widget _app(List<Override> overrides, Widget home) => ProviderScope(
      retry: (_, _) => null,
      overrides: overrides,
      child: MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        locale: const Locale('zh'),
        theme: rucTheme(Brightness.light),
        home: home,
      ),
    );

/// 就地提示的原文。中文在逗号处断成两行：放不下一整行时，句末不会只剩一个字掉下来。
const _tip = '按住磁贴可以拖动、改大小，\n或换成别的内容。';

Future<T> _skipped<T>(Ref ref) => Future.error(StateError('测试里不取'));

void main() {
  group('欢迎页', () {
    test('没登录过、也没看过才出现', () async {
      expect(await _welcomeDue(MemoryPrefs(), signedIn: false), isTrue);
      expect(await _welcomeDue(MemoryPrefs({OnboardingKeys.welcomeSeen: true}), signedIn: false),
          isFalse);
    });

    test('升级上来的老用户不出现，并且记成看过：退出登录以后也不出现', () async {
      final prefs = MemoryPrefs();
      expect(await _welcomeDue(prefs, signedIn: true), isFalse);
      expect(prefs.values[OnboardingKeys.welcomeSeen], isTrue);
      expect(await _welcomeDue(prefs, signedIn: false), isFalse);
    });

    testWidgets('启动后第一屏是欢迎页；点「先随便看看」记成看过', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final prefs = MemoryPrefs();
      final overrides = [
        preferencesProvider.overrideWithValue(prefs),
        portalRepositoryProvider.overrideWithValue(_Portal(signedIn: false)),
      ];
      await tester.pumpWidget(_app(overrides, const AppEntry()));
      // 主视觉一直在浮动，等不到静止，只往前走一段。
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.byType(WelcomePage), findsOneWidget);
      expect(find.text('你好，人大。'), findsOneWidget);
      expect(find.text('人大的日常，触手可及。'), findsOneWidget);
      expect(find.text('数智人大登录'), findsOneWidget);

      // 外壳要的东西太多，这里只看点下去以后记成了看过；换到外壳由 AppEntry 按
      // welcomeProvider 决定，上面两条普通测试已经覆盖。
      await tester.pumpWidget(_app(overrides, const WelcomePage()));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('先随便看看'));
      await tester.pump();
      expect(prefs.values[OnboardingKeys.welcomeSeen], isTrue);
    });

    testWidgets('减少动态效果时主视觉不动', (tester) async {
      await tester.pumpWidget(MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _app([
          preferencesProvider.overrideWithValue(MemoryPrefs()),
          portalRepositoryProvider.overrideWithValue(_Portal(signedIn: false)),
        ], const WelcomePage()),
      ));
      await tester.pump(const Duration(seconds: 1));
      // 进场动画也结束以后，再没有要画的帧。
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('磁贴的就地提示', () {
    Future<MemoryPrefs> showToday(WidgetTester tester, MemoryPrefs prefs) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(_app([
        preferencesProvider.overrideWithValue(prefs),
        cardAccountProvider.overrideWith(_skipped),
        monthTradesProvider.overrideWith((ref, _) async => const []),
        hallApplicationsProvider.overrideWith(_skipped),
        myReservationsProvider.overrideWith(_skipped),
        dormPowerProvider.overrideWith(_skipped),
        newGradesProvider.overrideWith(_skipped),
        termCalendarProvider.overrideWith(_skipped),
        scheduleOutlookProvider.overrideWith(_skipped),
        noticePreviewProvider.overrideWith(_skipped),
        accountProvider.overrideWith(_skipped),
        avatarProvider.overrideWith(_skipped),
      ], Scaffold(body: TodayPage(nav: TodayNav(openCard: () {}, openTimetable: () {})))));
      await tester.pumpAndSettle();
      return prefs;
    }

    MemoryPrefs layout([Map<String, Object> extra = const {}]) => MemoryPrefs({
          todayTilesKey: jsonEncode([
            const TileSlot(key: 'b', members: ['balance'], rect: GridRect('b', 0, 0, 2, 2)).toJson(),
          ]),
          ...extra,
        });

    testWidgets('第一次出现，点「知道了」以后不再出现', (tester) async {
      final prefs = await showToday(tester, layout());
      expect(find.text(_tip), findsOneWidget);

      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
      expect(find.text(_tip), findsNothing);
      expect(prefs.values[OnboardingKeys.tileTipSeen], isTrue);

      // 下次打开也没有。
      await tester.pumpWidget(const SizedBox());
      await showToday(tester, prefs);
      expect(find.text(_tip), findsNothing);
    });

    testWidgets('长按过磁贴也算看过', (tester) async {
      final prefs = await showToday(tester, layout());
      await tester.longPress(find.byKey(const ValueKey('b')));
      await tester.pumpAndSettle();
      expect(find.text(_tip), findsNothing);
      expect(prefs.values[OnboardingKeys.tileTipSeen], isTrue);
    });
  });
}
