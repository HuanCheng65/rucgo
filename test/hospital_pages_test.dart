import 'dart:io';
import 'dart:ui' as ui;

import 'package:rucgo/net/http_client.dart';
import 'package:rucgo/auth/topology.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/components.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/hospital.dart';
import 'package:rucgo/systems/hospital/hospital.dart';
import 'package:rucgo/systems/hospital/hospital_repository.dart';
import 'package:rucgo/ui/hospital/barcode.dart';
import 'package:rucgo/ui/hospital/hospital_page.dart';

import 'support/sign_in.dart';
import 'support/fills.dart';
import 'support/reminders.dart';

/// 校医院页用编的数据走一遍：选时间挂号、取消、放号提醒、就诊记录。不连学校。
///
/// 给了 HOSPITAL_SHOTS（一个目录）就把各个画面存成图，中文字体的几个字重在 HOSPITAL_FONT（冒号隔开）。

final _now = DateTime.now();
DateTime _day(int n) => DateTime(_now.year, _now.month, _now.day + n);

HospitalDay _open(int day, int? morning, int? afternoon) {
  HospitalSession? half(HospitalHalf h, int? left) => left == null
      ? null
      : HospitalSession(date: _day(day), half: h, left: left, query: left == 0 ? const {} : {'d': '$day'});
  return HospitalDay(
    date: _day(day),
    morning: half(HospitalHalf.morning, morning),
    afternoon: half(HospitalHalf.afternoon, afternoon),
  );
}

HospitalDepartment _department(String name, Map<String, List<(int?, int?)>> kinds) => HospitalDepartment(name, [
      for (final MapEntry(key: kind, value: days) in kinds.entries)
        (
          clinic: HospitalClinic(department: name, code: kind, name: kind),
          days: [
            for (var i = 1; i <= 3; i++) _open(i, null, null),
            for (final (i, (a, b)) in days.indexed) _open(i + 4, a, b),
          ],
        ),
    ]);

const _full = (50, 50);
const _none = (null, null);

HospitalBoard _board() => HospitalBoard(
      dates: [for (var i = 1; i <= 7; i++) _day(i)],
      departments: [
        _department('内科', {'内科': [_full, _full, _full, _full]}),
        _department('外科', {'外科': [_full, _full, _full, _full]}),
        _department('口腔科', {
          '口腔科': [(1, 3), (3, 3), (3, 4), (3, null)],
          '口腔科专家(副主任医师)': [_none, _none, _none, (0, null)],
          '口腔科专家(主任医师)': [_none, _none, _none, _none],
        }),
        _department('皮肤科', {'皮肤科': [_none, (15, 9), (null, 10), (15, null)]}),
        _department('眼科', {'眼科': [(15, null), _none, (15, null), _none]}),
        _department('耳鼻喉科', {'耳鼻喉科': [(14, 10), (15, 10), (15, 10), (15, null)]}),
        _department('妇科', {'妇科': [(15, 10), (15, 10), (15, 10), (15, null)]}),
        _department('中医科', {'中医科': [(null, 10), (14, 10), (15, 9), (15, null)]}),
        _department('针灸科', {'针灸科': [(13, 15), (15, 15), (15, 15), (15, null)]}),
        _department('推拿按摩科', {'推拿按摩科': [_none, (0, 0), (0, 0), (0, null)]}),
      ],
    );

HospitalBooking _booking({int day = 4, String department = '口腔科'}) => HospitalBooking(
      department: department,
      kind: '普通门诊',
      start: _day(day).add(const Duration(hours: 9, minutes: 20)),
      active: true,
      cardNumber: '1234567890',
      serial: '32614',
      cancelKey: (yyxh: '1', regid: '2', patient: '3'),
    );

class _Repo implements HospitalRepository {
  _Repo({this.booked = const [], this.only});

  /// 给了就只有这一个科室。
  final HospitalDepartment? only;

  List<HospitalBooking> booked;
  final orders = <HospitalOrder>[];
  int forms = 0;
  Object? bookError;
  int attempts = 0;
  final signIn = SignInDone();
  Object? patientError;

  @override
  Future<HospitalBoard> board() async => switch (only) {
        final department? => HospitalBoard(dates: _board().dates, departments: [department]),
        null => _board(),
      };

  @override
  Future<List<HospitalBooking>> bookings() async => patientError == null ? booked : throw patientError!;

  @override
  Future<HospitalForm> form(HospitalSession session) async {
    forms++;
    return HospitalForm(
      session: session,
      times: [
        for (final m in [500, 530, 560, 590, 620, 650, 680])
          HospitalTime(value: '$m', start: Duration(minutes: m)),
      ],
      fields: const {},
    );
  }

  @override
  Future<void> book(HospitalOrder order) async {
    if (bookError case final e?) {
      attempts++;
      if (e is SessionExpired) signIn.expect = signIn.count == 0;
      throw e;
    }
    orders.add(order);
    booked = [_booking()];
  }

  @override
  Future<void> cancel(HospitalBooking booking) async => booked = [];

  @override
  Future<List<HospitalRecord>> records() async => hospitalRecords(
        visits: [
          (department: '皮肤科', date: DateTime(2026, 12, 9)),
          (department: '内科', date: DateTime(2026, 11, 18)),
        ],
        bills: [
          (date: DateTime(2026, 12, 9), cents: 4620, prescription: '1', invoice: 'A'),
          (date: DateTime(2026, 11, 18), cents: 3150, prescription: '2', invoice: 'B'),
        ],
        checkups: [(id: 'T1', date: DateTime(2026, 9, 8))],
      );

  @override
  Future<List<HospitalMedicine>> medicines(List<HospitalBill> bills) async => const [
        (name: '糠酸莫米松乳膏', quantity: '1', cents: 1860),
        (name: '氯雷他定片', quantity: '2', cents: 1380),
      ];

  @override
  Future<Uint8List> checkupPdf(String id) async => throw UnimplementedError();
}

final _shots = Platform.environment['HOSPITAL_SHOTS'];

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  await tester.runAsync(() async {
    final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(const Key('shot')));
    final image = await box.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
  });
}

late FakeNotifications _port;

Future<ProviderContainer> _show(
  WidgetTester tester,
  _Repo repo, {
  Widget page = const HospitalPage(),
  Brightness brightness = Brightness.light,
  List<ui.Image> papers = const [],
  Locale locale = const Locale('zh'),
}) async {
  tester.view.physicalSize = const Size(390 * 3, 844 * 3);
  tester.view.devicePixelRatio = 3;
  if (_shots != null) tester.view.padding = tester.view.viewPadding = const FakeViewPadding(top: 44 * 3, bottom: 20 * 3);
  addTearDown(tester.view.reset);
  final prefs = MemoryPrefs();
  _port = FakeNotifications();
  await tester.pumpWidget(RepaintBoundary(
    key: const Key('shot'),
    child: ProviderScope(
      retry: (_, _) => null,
      overrides: [
        hospitalRepositoryProvider.overrideWithValue(repo),
        hospitalCheckupProvider.overrideWith((ref, id) async => papers),
        preferencesProvider.overrideWithValue(prefs),
        reminderSchedulerProvider.overrideWithValue(
          ReminderScheduler(port: _port, settings: ReminderSettings(prefs), locale: () => const Locale('zh')),
        ),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        builder: fillsHost,
        navigatorObservers: [repo.signIn],
        locale: locale,
        theme: rucTheme(brightness),
        home: page,
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(HospitalPage)));
}

bool _enabled(WidgetTester tester, String label) =>
    tester.widget<RucButton>(find.widgetWithText(RucButton, label)).onPressed != null;

void main() {
  setUpAll(() async {
    if (_shots == null) return;
    Future<void> load(String family, Iterable<String> paths) {
      final loader = FontLoader(family);
      for (final p in paths) {
        loader.addFont(Future.value(ByteData.sublistView(File(p).readAsBytesSync())));
      }
      return loader.load();
    }

    await load('Roboto', Platform.environment['HOSPITAL_FONT']!.split(':'));
    await load('Manrope', ['assets/fonts/Manrope.ttf']);
    await load('MaterialIcons',
        ['${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
  });

  testWidgets('挂号：选上午，默认最早的时间，换一个，提交的就是它；面板收起后号在最上面', (tester) async {
    final repo = _Repo();
    final container = await _show(tester, repo);
    await _shot(tester, '1-挂号');

    await tester.tap(find.text('口腔科'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(RucButton, '挂号'));
    await tester.pumpAndSettle();
    expect(find.text('请先选择就诊时段'), findsOneWidget);
    expect(repo.orders, isEmpty);
    expect(repo.forms, 0, reason: '没选之前不去开确认页');
    await tester.tap(find.textContaining('上午').hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.textContaining('11:00 前带证件取号'), findsOneWidget);
    expect(_enabled(tester, '挂号'), isTrue);
    await tester.tap(find.text('09:20'));
    await tester.pumpAndSettle();
    await _shot(tester, '2-选时间');
    await tester.tap(find.widgetWithText(RucButton, '挂号'));
    if (_shots != null) {
      for (var i = 0; i < 16; i++) {
        await tester.pump(const Duration(milliseconds: 33));
        await _shot(tester, 'film/${10 + i}');
      }
    }
    await tester.pumpAndSettle();

    expect(repo.orders.single.start, _booking().start);
    expect(repo.orders.single.clinic.code, '口腔科');
    expect(find.text('已挂号，就诊前一天可取消'), findsOneWidget);
    expect(find.text('建议到诊'), findsOneWidget);
    expect(find.text('11:00 前取号'), findsOneWidget);
    expect(container.read(hospitalUsedProvider), isTrue);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    await _shot(tester, '3-已挂号');
  });

  testWidgets('只有一个半天有号就直接选上；当天的号先确认，可以不挂', (tester) async {
    final repo = _Repo(
      only: HospitalDepartment('眼科', [
        (clinic: const HospitalClinic(department: '眼科', code: '眼科', name: '眼科'), days: [_open(0, 3, 0), _open(1, 0, null)]),
      ]),
    );
    await _show(tester, repo);
    await tester.tap(find.text('眼科'));
    await tester.pumpAndSettle();
    expect(repo.forms, 1);
    await tester.tap(find.widgetWithText(RucButton, '挂号'));
    await tester.pumpAndSettle();
    expect(find.text('挂今天的号'), findsOneWidget);
    await tester.tap(find.text('暂不挂号'));
    await tester.pumpAndSettle();
    expect(repo.orders, isEmpty);

    await tester.tap(find.widgetWithText(RucButton, '挂号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('挂号').last);
    await tester.pumpAndSettle();
    expect(repo.orders, hasLength(1));
    expect(find.text('已挂号'), findsOneWidget);
  });

  testWidgets('学校拒绝：说原因，面板留着，时间重新取一遍', (tester) async {
    final repo = _Repo()..bookError = const HospitalRefused('repeat');
    await _show(tester, repo);
    await tester.tap(find.text('口腔科'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('上午').hitTestable().first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(RucButton, '挂号'));
    await tester.pumpAndSettle();
    expect(find.text('挂号失败'), findsOneWidget);
    expect(find.text('学校提示重复预约。'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(repo.forms, 2);
    expect(find.text('09:20'), findsOneWidget);
  });

  testWidgets('登录一直过期：重取确认页后只重来一次；没等到回应：收起面板去核对', (tester) async {
    final repo = _Repo()..bookError = SessionExpired(portalSystem, Uri(), Uri());
    await _show(tester, repo);
    await tester.tap(find.text('口腔科'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('上午').hitTestable().first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(RucButton, '挂号'));
    await tester.pumpAndSettle();
    expect((repo.signIn.count, repo.attempts), (1, 2));
    expect(repo.forms, greaterThanOrEqualTo(2));
    expect(find.text('挂号失败'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    repo.bookError = noReply();
    await tester.tap(find.widgetWithText(RucButton, '挂号'));
    await tester.pumpAndSettle();
    expect(find.text('未收到提交结果'), findsOneWidget);
    await tester.tap(find.text('查看校医院'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(RucButton, '挂号'), findsNothing);
  });

  testWidgets('详情里有条码；取消要确认，取消后最上面收起', (tester) async {
    final repo = _Repo(booked: [_booking()]);
    await _show(tester, repo, page: HospitalPage(booking: _booking()));
    expect(find.byType(Barcode), findsOneWidget);
    expect(find.text('32614'), findsOneWidget);
    await _shot(tester, '4-详情');
    await tester.tap(find.widgetWithText(RucButton, '取消挂号'));
    await tester.pumpAndSettle();
    expect(repo.booked, isNotEmpty);
    await tester.tap(find.text('取消挂号').last);
    await tester.pumpAndSettle();
    expect(repo.booked, isEmpty);
    expect(find.text('已取消挂号'), findsOneWidget);
    expect(find.text('建议到诊'), findsNothing);
  });

  testWidgets('当天的号：不给取消键，写去哪里办', (tester) async {
    await _show(tester, _Repo(booked: [_booking(day: 0)]), page: HospitalPage(booking: _booking(day: 0)));
    expect(find.text('当天取消请到校医院窗口办理'), findsOneWidget);
    expect(find.text('取消挂号'), findsNothing);
    expect(find.text('今天上午'), findsOneWidget);
  });

  testWidgets('约满的科室：定 6:10 的提醒，再点撤掉；没有通知权限时说明', (tester) async {
    await _show(tester, _Repo());
    await tester.tap(find.text('推拿按摩科'));
    await tester.pumpAndSettle();
    expect(find.text('每天 6:10 放新号'), findsOneWidget);
    await _shot(tester, '5-约满');
    _port
      ..allowed = false
      ..grant = false;
    await tester.tap(find.text('6:10 提醒我'));
    await tester.pumpAndSettle();
    expect(find.text('通知未开启'), findsOneWidget);
    expect(_port.pending, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    _port.allowed = true;
    await tester.tap(find.text('6:10 提醒我'));
    await tester.pumpAndSettle();
    final reminder = _port.pending.values.single;
    expect(reminder.at, nextHospitalRelease(DateTime.now()));
    expect((reminder.title, reminder.body), ('校医院已放新号', '查看推拿按摩科的号'));
    expect(ReminderTarget.decode(reminder.target.encode()), const OpenHospital());
    await tester.tap(find.text('取消提醒'));
    await tester.pumpAndSettle();
    expect(_port.pending, isEmpty);
  });

  testWidgets('没有排班的号别', (tester) async {
    await _show(tester, _Repo());
    await tester.tap(find.text('口腔科'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('主任医师'));
    await tester.pumpAndSettle();
    expect(find.text('近 7 天无排班'), findsOneWidget);
    expect(find.text('6:10 提醒我'), findsOneWidget);
  });

  testWidgets('还没有就诊人：给添加的入口，号照样能看', (tester) async {
    await _show(tester, _Repo()..patientError = const HospitalNoPatient());
    expect(find.text('添加就诊人'), findsOneWidget);
    expect(find.text('口腔科'), findsOneWidget);
  });

  testWidgets('就诊记录：按月分组、能筛选；门诊看药品与合计，体检看报告，检验去网页', (tester) async {
    late final List<ui.Image> papers;
    await tester.runAsync(() async {
      Future<ui.Image> paper() async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder)..drawColor(const Color(0xFFFFFFFF), BlendMode.src);
        for (var y = 200.0; y < 1500; y += 90) {
          canvas.drawRect(Rect.fromLTWH(120, y, 1000, 24), Paint()..color = const Color(0xFFDDDDDD));
        }
        return recorder.endRecording().toImage(1240, 1754);
      }

      papers = [await paper(), await paper()];
    });
    await _show(tester, _Repo(), papers: papers);
    await tester.tap(find.text('就诊记录'));
    await tester.pumpAndSettle();
    expect(find.text('2026年12月'), findsOneWidget);
    expect(find.text('¥46.20'), findsOneWidget);
    await _shot(tester, '6-就诊记录');
    await tester.tap(find.text('皮肤科'));
    await tester.pumpAndSettle();
    expect(find.text('氯雷他定片'), findsOneWidget);
    expect(find.text('数量 2，单价 ¥13.80'), findsOneWidget);
    expect(find.text('合计'), findsOneWidget);
    await _shot(tester, '7-门诊');
    await tester.tapAt(const Offset(195, 40));
    await tester.pumpAndSettle();

    await tester.tap(find.text('体检'));
    await tester.pumpAndSettle();
    expect(find.text('皮肤科'), findsNothing);
    await tester.tap(find.text('体检报告'));
    await tester.pumpAndSettle();
    await _shot(tester, '8-体检');
    await tester.tap(find.bySemanticsLabel('第 1 页，共 2 页'));
    await tester.pumpAndSettle();
    await _shot(tester, '9-全屏');
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(195, 40));
    await tester.pumpAndSettle();

    await tester.tap(find.text('检验'));
    await tester.pumpAndSettle();
    expect(find.text('打开学校网页'), findsOneWidget);
  });

  testWidgets('两个号：近的是大卡，另一个是普通行；深色', (tester) async {
    await _show(tester, _Repo(booked: [_booking(), _booking(day: 5, department: '内科')]), brightness: Brightness.dark);
    expect(find.text('建议到诊'), findsOneWidget);
    expect(find.widgetWithText(RucListRow, '内科'), findsOneWidget);
    await _shot(tester, '10-深色');
    await tester.tap(find.text('口腔科').last);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('上午').hitTestable().first);
    await tester.pumpAndSettle();
    await _shot(tester, '11-深色选时间');
  });

  testWidgets('英文放得下', (tester) async {
    await _show(tester, _Repo(), locale: const Locale('en'));
    await tester.tap(find.text('口腔科'));
    await tester.pumpAndSettle();
    await _shot(tester, '12-英文');
  });
}
