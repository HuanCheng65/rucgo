import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/actions/campus.dart';
import 'package:rucgo/actions/statement.dart';
import 'package:rucgo/systems/reserve/reserve.dart';
import 'package:rucgo/systems/visitor/visitor.dart';

void main() {
  final day = DateTime(2026, 12, 23);
  ReserveSlot slot(int from) => ReserveSlot(
    timeId: from, date: day, label: '$from', from: Duration(hours: from), to: Duration(hours: from + 1),
    status: 1, margin: 1, total: 1, opensOn: null,
  );

  test('时间：一天之内、到半夜、跨天、几天；给模型的带年份', () {
    final a = When(day, const Duration(hours: 14), const Duration(hours: 16));
    expect(a.text, '12月23日 周三 14:00–16:00');
    expect(a.iso, '2026-12-23（周三）14:00-16:00');
    final late = When.span(DateTime(2026, 12, 23, 22), DateTime(2026, 12, 24, 2));
    expect(late.iso, contains('2026-12-24（周四）'));
    expect(late.text, contains('02:00'));
    expect(When.days([day, DateTime(2026, 12, 25)]).text, '12月23日 周三、12月25日 周五');
  });

  test('确认卡与核对模型看的是同一份内容', () {
    final s = bookCommunityStatement('研讨室', [slot(9), slot(8), slot(14)], application: '申请表');
    expect(s.card, contains('08:00–10:00'));
    expect(s.card, contains('14:00–15:00'));
    expect(s.line, contains('08:00-10:00'));
    expect(s.line, contains('14:00-15:00'));
    for (final text in [s.card, s.line]) {
      expect(text, startsWith('预约 研讨室'));
      expect(text, contains('申请表'));
    }
  });

  test('访客预约：交上去以后记录没读回来，不当成失败', () async {
    var submitted = 0;
    final done = await submitVisitors(
      before: const [],
      bookings: () async => throw StateError('断了'),
      submit: () async => submitted++,
    );
    expect(submitted, 1);
    expect(done.unread, isTrue);
    await expectLater(
      submitVisitors(before: const [], bookings: () async => const [], submit: () async => throw const VisitorFailure('x', '不行')),
      throwsA(isA<VisitorFailure>()),
    );
  });
}
