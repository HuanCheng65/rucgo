import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/theme.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/systems/booking/booking.dart';
import 'package:rucgo/ui/booking/room_timeline.dart';
import 'package:rucgo/ui/booking/slot_picker.dart';

Duration h(num hours) => Duration(minutes: (hours * 60).round());
TimeRange r(num from, num to) => (from: h(from), to: h(to));

final _date = DateTime(2026, 12, 24);

DayAvailability _day(List<(num, num)> blocked) => DayAvailability(
      date: _date,
      opensAt: h(8),
      closesAt: h(22),
      slice: h(0.5),
      blocked: [for (final (a, b) in blocked) r(a, b)],
    );

BookPolicy _policy({int min = 30, int max = 240}) => BookPolicy(
      minDuration: Duration(minutes: min),
      maxDuration: Duration(minutes: max),
      minUsers: 1,
      maxUsers: 6,
      openDays: 3,
    );

Future<void> _show(WidgetTester tester, Widget child) => tester.pumpWidget(MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      locale: const Locale('zh'),
      theme: rucTheme(Brightness.light),
      home: Scaffold(body: Align(alignment: Alignment.topLeft, child: child)),
    ));

/// 测试字体每个字一样宽、不等于真字体，这里给足宽度：一小时 100。
Widget _timeline(List<(num, num)> blocked, {double width = 1400}) => OverflowBox(
      maxWidth: width,
      alignment: Alignment.topLeft,
      child: SizedBox(width: width, child: RoomTimeline(day: _day(blocked), window: r(8, 22))),
    );

class _Host extends StatefulWidget {
  const _Host(this.day, this.policy);
  final DayAvailability day;
  final BookPolicy policy;
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  TimeRange? selection;
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 700,
        child: SlotPicker(
          day: widget.day,
          policy: widget.policy,
          selection: selection,
          now: _date.subtract(const Duration(days: 1)),
          onChanged: (s) => setState(() => selection = s),
        ),
      );
}

void main() {
  group('时间轴画到哪里', () {
    test('别的日子画满开放时段', () {
      expect(timelineWindow([_day(const [])], DateTime(2026, 12, 23, 15)), r(8, 22));
    });
    test('今天从当前整点画起', () {
      expect(timelineWindow([_day(const [(8, 15.5)])], DateTime(2026, 12, 24, 15, 20)), r(15, 22));
    });
    test('快关门时至少留四小时，不裁掉可约的', () {
      expect(timelineWindow([_day(const [(8, 22)])], DateTime(2026, 12, 24, 21, 20)), r(18, 22));
      expect(timelineWindow([_day(const [(8, 14)])], DateTime(2026, 12, 24, 15, 20)), r(14, 22));
    });
  });

  group('时刻放在哪里', () {
    testWidgets('放得下写一行，窄了叠两行，再窄写在旁边', (tester) async {
      await _show(tester, _timeline(const [(9.5, 12), (12.5, 20)]));
      // 8–9:30 有 150 宽；12–12:30 只有 50 宽，两边都是空档；20–22 有 200。
      expect(find.text('8–9:30'), findsOneWidget);
      expect(find.text('20–22'), findsOneWidget);
      // 写在块的正中，不贴着上沿。
      expect(tester.getCenter(find.text('20–22')).dy, tester.getCenter(find.byType(FreeBlock).last).dy);
      final block = tester.getRect(find.byType(FreeBlock).at(1));
      final outside = tester.getRect(find.byType(OutsideLabel));
      expect(outside.left, greaterThanOrEqualTo(block.right));
      expect(find.descendant(of: find.byType(OutsideLabel), matching: find.text('12–12:30')), findsOneWidget);
    });

    testWidgets('有一段哪儿都放不下，整条改在下面列出', (tester) async {
      await _show(tester, _timeline(const [(8.5, 9), (9.5, 10), (10.5, 22)], width: 700));
      final bar = tester.getRect(find.byType(FreeBlock).first);
      for (final text in ['8–8:30', '9–9:30', '10–10:30']) {
        expect(tester.getRect(find.text(text)).top, greaterThan(bar.bottom));
      }
    });

    testWidgets('约满时写明', (tester) async {
      await _show(tester, _timeline(const [(8, 22)]));
      expect(find.text('当天已约满'), findsOneWidget);
    });
  });

  group('选时段的规则', () {
    final rules = SlotRules(_policy(), h(0.5));
    final block = r(14, 19);

    test('点一下先选一小时，靠近末尾就短一些', () {
      expect(rules.pick(block, h(15.2)), r(15, 16));
      expect(rules.pick(block, h(18.7)), r(18.5, 19));
      expect(rules.pick(block, h(13)), r(14, 15));
      expect(rules.pick(block, h(19)), r(18.5, 19));
    });
    test('拖两端不出这一段，不短于最短、不长于最长', () {
      expect(rules.dragStart(block, r(15, 16), h(9)), r(14, 16));
      expect(rules.dragStart(block, r(15, 16), h(18)), r(15.5, 16));
      expect(rules.dragEnd(block, r(14, 15), h(22)), r(14, 18));
      expect(rules.dragEnd(block, r(14, 15), h(9)), r(14, 14.5));
      expect(rules.dragStart(block, r(18, 19), h(14)), r(15, 19));
    });
    test('整段挪动与加减开始，长短不变', () {
      expect(rules.move(block, r(14, 16), h(21)), r(17, 19));
      expect(rules.stepStart(block, r(14, 16), 1), r(14.5, 16.5));
      expect(rules.stepStart(block, r(17, 19), 1), r(17.5, 19));
      expect(rules.stepStart(block, r(14, 16), -1), r(14, 16));
    });
    test('最短一小时：点哪儿都不少于一小时，不够长的整段给出去', () {
      final hour = SlotRules(_policy(min: 60, max: 120), h(0.5));
      expect(hour.pick(block, h(18.7)), r(18, 19));
      expect(hour.pick(r(9, 9.5), h(9)), r(9, 9.5));
      expect(hour.dragEnd(r(9, 9.5), r(9, 9.5), h(9)), r(9, 9.5));
    });
  });

  testWidgets('点一段放大并选中，拖末端延长，查看全天后选中的还在', (tester) async {
    // 700 宽、14 小时：一小时 50。可约 9–12、14–19。
    await _show(tester, _Host(_day(const [(8, 9), (12, 14), (19, 22)]), _policy()));
    await tester.pumpAndSettle();
    _HostState host() => tester.state(find.byType(_Host));
    final bar = tester.getRect(find.byType(FreeBlock).first);
    Offset at(num hour, num from, num to) => Offset((hour - from) / (to - from) * 700, bar.center.dy);

    expect(find.text('点击可预约的时段'), findsOneWidget);
    expect(find.text('查看全天'), findsNothing);
    await tester.tapAt(at(14.2, 8, 22));
    await tester.pumpAndSettle();
    expect(host().selection, r(14, 15));
    expect(find.text('查看全天'), findsOneWidget);

    // 放大到 13:30–19:30，一小时 116.7。拖末端多两小时。
    final from = at(14.95, 13.5, 19.5);
    final drag = await tester.startGesture(from);
    await drag.moveBy(const Offset(30, 0));
    await drag.moveTo(from + const Offset(2 * 700 / 6, 0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(host().selection, r(14, 17));

    await tester.tap(find.byTooltip('开始，推后 30 分钟'));
    await tester.pumpAndSettle();
    expect(host().selection, r(14.5, 17.5));

    await tester.tap(find.text('查看全天'));
    await tester.pumpAndSettle();
    expect(find.text('查看全天'), findsNothing);
    expect(host().selection, r(14.5, 17.5));

    // 换一段。
    await tester.tapAt(at(10.1, 8, 22));
    await tester.pumpAndSettle();
    expect(host().selection, r(10, 11));
  });

  testWidgets('拖动时深色块跟着手指，松手滑到选中的整格上', (tester) async {
    await _show(tester, _Host(_day(const [(8, 9), (12, 14), (19, 22)]), _policy()));
    await tester.pumpAndSettle();
    final bar = tester.getRect(find.byType(FreeBlock).first);
    await tester.tapAt(Offset((14.2 - 8) / 14 * 700, bar.center.dy));
    await tester.pumpAndSettle();
    final pill = find.byWidgetPredicate((w) => '${w.runtimeType}' == '_Pill');
    // 放大到 13:30–19:30，一小时 116.7。末端拖到 17:10，选中的是 17:00。
    const hour = 700 / 6;
    final from = Offset((14.95 - 13.5) * hour, bar.center.dy);
    final start = tester.getRect(pill).right;
    final drag = await tester.startGesture(from);
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();
    await drag.moveTo(from + const Offset(2 * hour + hour / 6, 0));
    await tester.pump();
    expect((tester.state(find.byType(_Host)) as _HostState).selection, r(14, 17));
    expect(tester.getRect(pill).right, closeTo(start + 2 * hour + hour / 6, 0.5));

    await drag.up();
    await tester.pump();
    expect(tester.getRect(pill).right, greaterThan(start + 2 * hour + 1));
    await tester.pumpAndSettle();
    expect(tester.getRect(pill).right, closeTo(start + 2 * hour, 0.5));
  });
}
