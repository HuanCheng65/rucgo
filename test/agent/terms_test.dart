import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agent/prompt.dart';
import 'package:rucgo/agent/terms.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/portal/identity.dart';

void main() {
  // 照教务学期字典的真实样本（test/fixtures/undergraduate_timetable.json）。
  const dictionary = [
    Term(code: '2026-2027-4', name: '2026-2027学年国际小学期'),
    Term(code: '2026-2027-3', name: '2026-2027-寒假'),
    Term(code: '2026-2027-2', name: '2026-2027学年春季学期'),
    Term(code: '2026-2027-1', name: '2026-2027学年秋季学期'),
  ];

  test('本科：成绩里的学期名在字典里反查代码，秋、春、寒假、国际小学期四种', () {
    expect(undergradTermCodeOf('2026-2027学年秋季学期', dictionary), '2026-2027-1');
    expect(undergradTermCodeOf('2026-2027学年春季学期', dictionary), '2026-2027-2');
    expect(undergradTermCodeOf('2026-2027-寒假', dictionary), '2026-2027-3');
    expect(undergradTermCodeOf('2026-2027学年国际小学期', dictionary), '2026-2027-4');
    for (final MapEntry(:key, :value) in termSuffixes.entries) {
      expect(dictionary.singleWhere((t) => t.code.endsWith('-$key')).name, endsWith(value));
    }
  });

  test('本科：字典里没有的学期名、或者字典给了没见过的序号，不硬套，代码为空', () {
    expect(undergradTermCodeOf('2026-2027学年夏季学期', dictionary), isNull);
    expect(undergradTermCode(const Term(code: '2026-2027-5', name: '2026-2027学年短学期')), isNull);
  });

  test('研究生：第一、第二学期按代码加名字换成统一写法，别的不硬套', () {
    expect(graduateTermCode(const Term(code: '20261', name: '2026-2027学年 第一学期')), '2026-2027-1');
    expect(graduateTermCode(const Term(code: '20252', name: '2025-2026学年 第二学期')), '2025-2026-2');
    expect(graduateTermCode(const Term(code: '20263', name: '2026-2027学年 第三学期')), isNull);
    // 代码与名字对不上：也不换。
    expect(graduateTermCode(const Term(code: '20261', name: '2026-2027学年 第二学期')), isNull);
  });

  group('研究生的本学期', () {
    const next = Term(code: '20262', name: '2026-2027学年 第二学期');
    const now = Term(code: '20261', name: '2026-2027学年 第一学期');
    const last = Term(code: '20252', name: '2025-2026学年 第二学期');
    final today = DateTime(2026, 11, 30, 15);
    Future<DateTime?> Function(Term) starts(Map<String, DateTime?> m) => (t) async => m[t.code];

    test('下学期清单提前开放：仍取开学日已到、开学最晚的本学期', () async {
      final got = await graduateCurrentTerm([next, now, last], today,
          starts({'20262': DateTime(2027, 2, 22), '20261': DateTime(2026, 9, 7), '20252': DateTime(2026, 2, 23)}));
      expect(got, same(now));
    });

    test('开学当天算已开学；下学期课表还没排（拿不到开学日）就跳过它', () async {
      expect(await graduateCurrentTerm([now, last], DateTime(2026, 9, 7, 8), starts({'20261': DateTime(2026, 9, 7)})), same(now));
      expect(await graduateCurrentTerm([next, now], today, starts({'20261': DateTime(2026, 9, 7)})), same(now));
    });

    test('都拿不到开学日时才退回清单第一个', () async {
      expect(await graduateCurrentTerm([next, now], today, starts({})), same(next));
      expect(await graduateCurrentTerm(const [], today, starts({})), isNull);
    });
  });

  test('<context> 写本学期与第几周；没有代码时只写名字；取不到就不写这一行', () {
    final now = DateTime(2026, 11, 30, 9);
    String context(CurrentTerm? term) =>
        userMessage(now: now, level: StudyLevel.undergraduate, events: const [], text: '好', term: term);
    expect(context(CurrentTerm(term: dictionary[3], code: '2026-2027-1', week: 13)),
        contains('身份：本科生\n本学期：2026-2027-1（2026-2027学年秋季学期），第 13 周\n</context>'));
    expect(context(const CurrentTerm(term: Term(code: '20263', name: '2026-2027学年 第三学期'), code: null, week: null)),
        contains('本学期：2026-2027学年 第三学期\n</context>'));
    expect(context(null), contains('身份：本科生\n</context>'));
  });
}
