// 研讨间（第二个迷你应用）：用假的办事大厅跑一遍盯时段、空出来通知、点通知约下。
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'example_apps.dart';
import 'package:rucgo/capabilities/permissions.dart';
import 'package:rucgo/capabilities/campus/spaces.dart';
import 'package:rucgo/capabilities/capability.dart';
import 'package:rucgo/capabilities/general/notify.dart';
import 'package:rucgo/capabilities/general/store.dart';
import 'package:rucgo/capabilities/general/tile.dart';
import 'package:rucgo/capabilities/registry.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/miniapp/app_view.dart';
import 'package:rucgo/miniapp/tile_view.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/reserve/reserve_repository.dart';
import 'package:rucgo/ui/today/tiles/tile_surface.dart';

final _shots = Platform.environment['MINIAPP_SHOTS'];

class _Caller implements CapabilityCaller {
  final confirmed = <String>[];
  @override
  String get id => studyRoomsApp.caller;
  @override
  String get name => studyRoomsApp.name;
  @override
  Set<String> get scopes => studyRoomsApp.scopes;
  @override
  Future<bool> confirm(Capability capability, String summary) async {
    confirmed.add(summary);
    return true;
  }
}

class _Notifier implements CallerNotifier {
  final shown = <int, String>{};
  final buttons = <int, List<String>>{};

  @override
  Future<void> show(int id, String title, String body,
      {required bool pinned, required String payload, required NotifyChannel channel, List<NotifyAction> actions = const []}) async {
    shown[id] = '${channel.name}|$title|$body';
    buttons[id] = [for (final a in actions) '${a.id} ${a.label}${a.open ? ' 打开' : ''}'];
  }

  @override
  Future<void> schedule(int id, DateTime at, String title, String body,
      {required String payload, required NotifyChannel channel, List<NotifyAction> actions = const []}) async {}

  @override
  Future<void> cancel(int id) async {
    shown.remove(id);
    buttons.remove(id);
  }
}

/// 假的办事大厅：两间研讨室、一间活动室；明天 14–16 点先满着，[freed] 后空出来。
class _Hall implements ReserveRepository {
  var freed = false;
  final booked = <String>[];

  /// 给了就等它完成才交房间清单（看加载中）。
  Completer<void>? roomsGate;

  static ReserveResource _room(int id, String name, String category) => ReserveResource(
      hallId: communityHallId, id: id, name: name, campus: '中关村校区', building: '立德公寓', address: '立德公寓二层',
      capacity: category == '小型研讨室' ? 6 : 20, department: '', category: category);

  @override
  Future<List<ReserveResource>> resources({required int hallId, required DateTime date}) async {
    await roomsGate?.future;
    return _rooms;
  }

  static final _rooms = [
        _room(1, '立德公寓 228', '小型研讨室'),
        _room(2, '立德公寓 230', '小型研讨室'),
        _room(3, '立德公寓 224', '团体活动室'),
      ];

  DateTime get _tomorrow {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day + 1);
  }

  @override
  Future<Map<DateTime, List<ReserveSlot>>> availability(
      {required int resourceId, required DateTime from, required DateTime to}) async {
    ReserveSlot slot(int id, int hour, bool free) => ReserveSlot(
        timeId: id, date: _tomorrow, label: '$hour:00-${hour + 1}:00', from: Duration(hours: hour),
        to: Duration(hours: hour + 1), status: free ? 1 : 1, margin: free ? 1 : 0, total: 1, opensOn: null);
    return {
      _tomorrow: [slot(10, 13, true), slot(11, 14, freed), slot(12, 15, freed), slot(13, 16, true)],
    };
  }

  @override
  Future<ReserveResourceDetail> resource(int id) async => ReserveResourceDetail(
      id: id, name: '立德公寓 228', campus: '', building: '', address: '', capacity: 6, notice: '', subType: 0,
      needsReason: false, needsTeamSize: false, needsCaptcha: false, rangeType: 'd', daysAhead: (0, 7),
      slotLimit: null, relatedMatterId: null, relatedMatterName: '备案');

  @override
  Future<ReserveBooked> book(int resourceId, List<ReserveSlot> slots) async {
    booked.add('$resourceId ${slots.map((s) => s.timeId).join(',')}');
    return const ReserveNeedsApplication(99);
  }

  @override
  Future<List<ReserveOrder>> orders({int page = 1, int pageSize = 20}) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _fonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())))).load();
  }

  await load('Roboto', '/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc');
  await load('Manrope', 'assets/fonts/Manrope.ttf');
  final sdk = Platform.environment['FLUTTER_ROOT'];
  if (sdk != null) await load('MaterialIcons', '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
}

Future<void> _shot(WidgetTester tester, String name) async {
  if (_shots == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('$_shots/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// 把存下来的磁贴按 1×1、2×1、2×2、4×2 排在一起截一张。
Future<void> _tiles(WidgetTester tester, PublishedTile tile, String name) async {
  const cell = 80.0, gap = 10.0;
  Widget one(int w, int h) => SizedBox(
        width: cell * w + gap * (w - 1),
        height: cell * h + gap * (h - 1),
        child: TileLevelScope(
          level: miniTileLevel(tile.forSize(w, h)),
          child: MiniAppTileView(extent: TileExtent(w, h), tree: tile.forSize(w, h)!, onAction: (_) {}),
        ),
      );
  await tester.pumpWidget(RepaintBoundary(
    key: const ValueKey('shot'),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: rucTheme(Brightness.light),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(spacing: gap, runSpacing: gap, children: [one(1, 1), one(2, 1), one(2, 2), one(4, 2)]),
        ),
      ),
    ),
  ));
  await tester.pump();
  await _shot(tester, name);
}

void main() {
  setUp(allowExamples);

  testWidgets('盯时段、空出来通知、点通知约下', (tester) async {
    await tester.runAsync(_fonts);
    final dir = await tester.runAsync(() => Directory.systemTemp.createTemp('studyrooms'));
    addTearDown(() => dir!.delete(recursive: true));
    final notifier = _Notifier();
    final hall = _Hall();
    final registry = CapabilityRegistry([
      ...storeCapabilities(CallerStores(() async => dir!)),
      ...notifyCapabilities(notifier),
      ...permissionCapabilities(),
      ...tileCapabilities(TileStore(() async => dir!)),
      ...spaceCapabilities(() async => hall, book: (room, slots) => hall.book(room.id, slots), cancel: hall.cancel),
    ]);
    final caller = _Caller();
    final actions = StreamController<String>.broadcast();
    addTearDown(actions.close);
    tester.view.physicalSize = const Size(390 * 2, 844 * 2);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    Widget view() => RepaintBoundary(
          key: const ValueKey('shot'),
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: rucTheme(Brightness.light),
            home: MiniAppView(
              title: '研讨间',
              runtime: File('assets/miniapp/runtime.js').readAsStringSync(),
              bundle: File('test/fixtures/miniapps/studyrooms.js').readAsStringSync(),
              capabilities: (name, args) => registry.call(name, args, caller),
              onLog: (level, message) => debugPrint('[$level] $message'),
              actions: actions.stream,
            ),
          ),
        );
    await tester.pumpWidget(view());
    await _settle(tester);
    expect(find.text('暂无空位提醒'), findsOneWidget);
    await _shot(tester, 'rooms-empty');

    // 选房间：清单没到时先是转圈（过 300 毫秒才出来），到了默认只列研讨室。
    hall.roomsGate = Completer();
    await tester.tap(find.text('添加空位提醒').last);
    await _settle(tester);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await _shot(tester, 'rooms-loading');
    hall.roomsGate!.complete();
    await _settle(tester);
    expect(find.text('立德公寓 228'), findsOneWidget);
    expect(find.text('立德公寓 224'), findsNothing);
    await _shot(tester, 'rooms-pick');
    await tester.tap(find.text('立德公寓 228'));
    await _settle(tester);

    // 明天 14–16 点满着：选两格，按钮是「空出来时提醒我」。
    await tester.tap(find.text('明天'));
    await _settle(tester);
    expect(find.text('已满'), findsNWidgets(2));
    await tester.tap(find.text('14:00–15:00'));
    await _settle(tester);
    await tester.tap(find.text('15:00–16:00'));
    await _settle(tester);
    expect(find.text('有空位时提醒'), findsOneWidget);
    await _shot(tester, 'rooms-times');
    await tester.tap(find.text('有空位时提醒'));
    await _settle(tester);
    expect(find.text('空位提醒'), findsOneWidget);
    expect(find.textContaining('明天 14:00–16:00'), findsOneWidget);
    await _shot(tester, 'rooms-watching');
    expect(notifier.shown, isEmpty);

    // 空出来了：重新打开时看一眼，发通知，按钮点了要打开应用。
    hall.freed = true;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(view());
    await _settle(tester);
    expect(notifier.shown.values.single, contains('立德公寓 228 有空位|明天 14:00–16:00'));
    final button = notifier.buttons.values.single.single;
    expect(button, endsWith(' 预约 打开'));
    expect(find.text('预约'), findsOneWidget);
    await _shot(tester, 'rooms-free');

    PublishedTile? published;
    for (var i = 0; i < 20 && published == null; i++) {
      await _settle(tester);
      published = await tester.runAsync<PublishedTile?>(() => TileStore(() async => dir!).read('app:studyrooms'));
    }
    expect(published!.sizes.keys, containsAll(['1x1', '2x2']));
    await _tiles(tester, published, 'rooms-tiles');
    await tester.pumpWidget(view());
    await _settle(tester);

    // 点通知上的「约下」：确认卡写的是学校那边的房间名与时段，约好了还要交表。
    actions.add(button.split(' ').first);
    await _settle(tester);
    expect(hall.booked, ['1 11,12']);
    expect(caller.confirmed.single, matches(RegExp(r'^预约 立德公寓 228\n\d+月\d+日 周. 14:00–16:00$')));
    expect(find.text('待提交申请表'), findsOneWidget);
    expect(notifier.shown, isEmpty);
    await _shot(tester, 'rooms-booked');

    // 划过头移除：整行滑出去，再收起；逐帧存下来看全过程。
    await tester.drag(find.text('立德公寓 228'), const Offset(-600, 0));
    for (var i = 0; i < 36; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (i.isEven) await _shot(tester, 'remove-${i.toString().padLeft(2, '0')}');
      // 应用在另一个线程里跑：每帧给它一点真实时间回话（真机上一两帧就到）。
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    }
    await _settle(tester);
    expect(find.text('待提交申请表'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
