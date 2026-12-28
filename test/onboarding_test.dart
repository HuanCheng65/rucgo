import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/brand_mark.dart';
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
import 'package:rucgo/ui/settings/debug_page.dart';
import 'package:rucgo/ui/today/tiles/tile_specs.dart';
import 'package:rucgo/ui/today/today_page.dart';
import 'package:rucgo/ui/welcome/app_entry.dart';
import 'package:rucgo/ui/welcome/opening.dart';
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

/// 一帧。动画要过了终点那一刻才算播完，恰好停在终点不算。
const _frameTime = Duration(milliseconds: 16);

/// 开场中盖在最上面、点一下跳到终态的那一层。
final _skipLayer = find.byKey(const ValueKey('welcome-opening-skip'));

/// 按 390×844 的屏幕摆。
void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

/// 记下 AppEntry 让系统启动画面怎么退场：true 是直接撤掉。
List<Object?> _splashExits(WidgetTester tester) {
  const channel = MethodChannel('rucgo/window');
  final exits = <Object?>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method != 'splashExit') throw StateError('启动时不该调 ${call.method}');
    exits.add(call.arguments);
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return exits;
}

List<Override> _welcomeDeps(MemoryPrefs prefs) => [
      preferencesProvider.overrideWithValue(prefs),
      portalRepositoryProvider.overrideWithValue(_Portal(signedIn: false)),
    ];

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
      _phone(tester);
      _splashExits(tester);
      final semantics = tester.ensureSemantics();
      final prefs = MemoryPrefs();
      await tester.pumpWidget(_app(_welcomeDeps(prefs), const AppEntry()));
      // 开场播完以后主视觉一直在浮动，等不到静止，只往前走一段。
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));

      expect(find.byType(WelcomePage), findsOneWidget);
      expect(find.bySemanticsLabel('在人大的每一天'), findsOneWidget);
      expect(find.text('上课、自习、办事，都在 RUCGo'), findsOneWidget);
      expect(find.text('数智人大登录'), findsOneWidget);
      semantics.dispose();

      // 外壳要的东西太多，这里只看点下去以后记成了看过；换到外壳由 AppEntry 按
      // welcomeProvider 决定，上面两条普通测试已经覆盖。
      await tester.pumpWidget(_app(_welcomeDeps(prefs), const WelcomePage()));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('先随便看看'));
      await tester.pump();
      expect(prefs.values[OnboardingKeys.welcomeSeen], isTrue);
    });

    testWidgets('减少动态效果时主视觉不动', (tester) async {
      await tester.pumpWidget(MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _app(_welcomeDeps(MemoryPrefs()), const WelcomePage()),
      ));
      await tester.pump(const Duration(seconds: 1));
      // 进场动画也结束以后，再没有要画的帧。
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('开场', () {
    testWidgets('第一次启动就播：第一帧只有正中的标志，与启动画面一样大', (tester) async {
      _phone(tester);
      final exits = _splashExits(tester);
      final prefs = MemoryPrefs();
      await tester.pumpWidget(_app(_welcomeDeps(prefs), const AppEntry()));
      await tester.pump();

      expect(exits, [true]);
      expect(_skipLayer, findsOneWidget);
      final mark = tester.getRect(find.byType(BrandMark));
      expect(mark.center.dx, moreOrLessEquals(195, epsilon: 0.01));
      expect(mark.center.dy, moreOrLessEquals(422, epsilon: 0.01));
      expect(mark.width, moreOrLessEquals(Opening.splashMarkDiameter, epsilon: 0.01));
      // 开始播就记下，下次启动不再播。
      expect(prefs.values[OnboardingKeys.openingPlayed], isTrue);

      // 播完：标志落在标语上方的槽位里，跳过的那一层撤掉。第一帧画完的下一帧才起步。
      await tester.pump();
      await tester.pump(Opening.total + _frameTime);
      await tester.pump();
      expect(_skipLayer, findsNothing);
      final slot = tester.getRect(find.byType(BrandMark));
      expect(slot.left, moreOrLessEquals(24, epsilon: 0.01));
      expect(slot.width, moreOrLessEquals(Opening.markDiameter, epsilon: 0.01));
    });

    testWidgets('播过一次以后启动不再播，直接是终态', (tester) async {
      _phone(tester);
      final exits = _splashExits(tester);
      await tester.pumpWidget(_app(
        _welcomeDeps(MemoryPrefs({OnboardingKeys.openingPlayed: true})),
        const AppEntry(),
      ));
      await tester.pump();

      expect(exits, [false]);
      expect(find.byType(WelcomePage), findsOneWidget);
      expect(_skipLayer, findsNothing);
      expect(tester.getRect(find.byType(BrandMark)).left, moreOrLessEquals(24, epsilon: 0.01));
    });

    testWidgets('中途点屏幕任意处跳到终态；跳过之前按钮不接点击', (tester) async {
      _phone(tester);
      final prefs = MemoryPrefs();
      await tester.pumpWidget(_app(_welcomeDeps(prefs), const WelcomePage(opening: true)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // 点在「先随便看看」上：这一下只是跳过，不算点了按钮。
      await tester.tap(find.text('先随便看看'), warnIfMissed: false);
      await tester.pump();
      expect(_skipLayer, findsNothing);
      expect(prefs.values[OnboardingKeys.welcomeSeen], isNull);
      expect(tester.getRect(find.byType(BrandMark)).left, moreOrLessEquals(24, epsilon: 0.01));

      await tester.tap(find.text('先随便看看'));
      await tester.pump();
      expect(prefs.values[OnboardingKeys.welcomeSeen], isTrue);
    });

    testWidgets('横屏、平板：文案不压在磁贴上，按钮不拉成长条', (tester) async {
      for (final size in const [Size(1200, 750), Size(750, 1200), Size(800, 360), Size(320, 640)]) {
        tester.view
          ..physicalSize = size
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(_app(_welcomeDeps(MemoryPrefs()), WelcomePage(key: ValueKey(size))));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: '$size');
        final button = tester.getRect(find.byType(RucButton));
        expect(button.width, lessThanOrEqualTo(480));
        expect(button.right, lessThanOrEqualTo(size.width > size.height ? size.width / 2 : size.width));
        expect(tester.getRect(find.byType(BrandMark)).top, greaterThanOrEqualTo(0), reason: '$size');
      }
    });

    testWidgets('减少动态效果时不动位置，整页一次淡入', (tester) async {
      _phone(tester);
      await tester.pumpWidget(MediaQuery(
        data: MediaQueryData(size: tester.view.physicalSize / tester.view.devicePixelRatio, disableAnimations: true),
        child: _app(_welcomeDeps(MemoryPrefs()), const WelcomePage(opening: true)),
      ));
      await tester.pump();
      // 第一帧标志已经在槽位里，只是整页还没显出来。
      expect(tester.getRect(find.byType(BrandMark)).left, moreOrLessEquals(24, epsilon: 0.01));
      expect(_skipLayer, findsOneWidget);

      await tester.pump();
      await tester.pump(Opening.reducedFade + _frameTime);
      await tester.pump();
      expect(_skipLayer, findsNothing);
      // 磁贴也不浮动：再没有要画的帧。
      await tester.pump(const Duration(seconds: 1));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('调试里再看一次开场', () {
    Future<MemoryPrefs> openReplay(WidgetTester tester) async {
      _phone(tester);
      final prefs = MemoryPrefs({OnboardingKeys.welcomeSeen: true, OnboardingKeys.openingPlayed: true});
      await tester.pumpWidget(_app(_welcomeDeps(prefs), const DebugPage()));
      await tester.tap(find.text('再看一次开场'));
      await tester.pump();
      return prefs;
    }

    testWidgets('从启动画面那一帧重播；点按钮只是关掉，不登录、不改记录', (tester) async {
      final prefs = await openReplay(tester);
      final before = Map.of(prefs.values);

      expect(find.byType(WelcomePage), findsOneWidget);
      expect(_skipLayer, findsOneWidget);
      final mark = tester.getRect(find.byType(BrandMark));
      expect(mark.center.dx, moreOrLessEquals(195, epsilon: 0.01));
      expect(mark.width, moreOrLessEquals(Opening.splashMarkDiameter, epsilon: 0.01));

      await tester.pump();
      await tester.pump(Opening.total + _frameTime);
      await tester.pump();
      expect(_skipLayer, findsNothing);

      // 门户只回答「有没有账号」，登录要用到别的方法，一用就抛错。
      await tester.tap(find.text('数智人大登录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(WelcomePage), findsNothing);
      expect(find.byType(DebugPage), findsOneWidget);
      expect(prefs.values, before);
    });

    testWidgets('中途点屏幕跳到终态；系统返回回到调试页', (tester) async {
      final prefs = await openReplay(tester);
      final before = Map.of(prefs.values);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tapAt(const Offset(195, 600));
      await tester.pump();
      expect(_skipLayer, findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(WelcomePage), findsNothing);
      expect(find.byType(DebugPage), findsOneWidget);
      expect(prefs.values, before);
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
