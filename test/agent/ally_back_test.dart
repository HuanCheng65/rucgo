// 隔久了再打开 Remi Ally 时说的那句话：先说什么、没取到时不说什么。
import 'package:flutter/widgets.dart' show Locale;
import 'package:intl/date_symbol_data_local.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/l10n/l10n.dart';
import 'package:rucgo/plugins/builtin/ally/back.dart';

void main() {
  setUpAll(() => initializeDateFormatting('zh'));
  final l10n = lookupL10n(const Locale('zh'));
  // 周三。
  final now = DateTime(2026, 12, 23, 11, 40);

  AgendaEvent event(String title, DateTime at, {String? place, String source = AgendaSource.courses}) => AgendaEvent(
        id: '$title$at',
        title: title,
        source: source,
        kind: EventKind.course,
        start: at,
        end: at.add(const Duration(minutes: 90)),
        place: place,
      );
  AgendaTodo work(String title, TodoDue due, {String? course}) => AgendaTodo(
        id: title,
        title: title,
        source: AgendaSource.obe,
        due: due,
        about: [if (course != null) AgendaLink(to: 'course:$course', title: course)],
      );
  AllyBack back(List<AgendaEvent>? events, {List<AgendaTodo> homework = const [], bool known = true}) =>
      allyBack(l10n, now: now, events: events, homework: homework, homeworkKnown: known);

  final db = work('第三章', TodoDue.at(DateTime(2026, 12, 24, 23, 59)), course: '数据库系统');
  final later = work('第四章', TodoDue.at(DateTime(2026, 12, 27, 23, 59)), course: '数据库系统');
  final tomorrow = event('网络与通信', DateTime(2026, 12, 24, 14), place: '明德楼 0301');

  test('今天还有课：说下一节，建议里问怎么去那里', () {
    final b = back([event('高等数学', DateTime(2026, 12, 23, 10, 20)), event('网络与通信', DateTime(2026, 12, 23, 14), place: '明德楼 0301')], homework: [db]);
    expect(b.text, '14:00 有「网络与通信」，\n在明德楼 0301。');
    expect(b.asks, ['怎么去明德楼 0301', '帮我记一件事']);
  });

  test('今天没有课：先说今明两天截止的作业，再说明天的课', () {
    expect(back([tomorrow], homework: [later, db]).text, '今天没有课。\n「数据库系统」的作业明天 23:59 截止。');
    expect(back([tomorrow], homework: [later]).text, '今天没有课。\n明天 14:00 有「网络与通信」，\n在明德楼 0301。');
  });

  test('今天的课上完了、正在上；明天的考试；更远的写周几', () {
    final done = event('高等数学', DateTime(2026, 12, 23, 8));
    expect(back([done, event('线性代数', DateTime(2026, 12, 24, 9), source: AgendaSource.exams, place: '教一 1105')]).text,
        '今天的课上完了。\n明天 09:00 考「线性代数」，\n在教一 1105。');
    expect(back([event('高等数学', DateTime(2026, 12, 23, 10, 30))]).text, '「高等数学」12:00 下课。');
    expect(back([done, event('体育', DateTime(2026, 12, 25, 10))]).text, '今天的课上完了。\n周五 10:00 有「体育」。');
    expect(back([event('体育', DateTime(2026, 12, 28, 10))]).text, '今天没有课。\n下周一 10:00 有「体育」。');
    expect(back(const [], homework: [work('课程论文', TodoDue.day(DateTime(2026, 12, 23)))]).text, '今天没有课。\n「课程论文」今天截止。');
  });

  test('什么都没有：直说；作业没取全时不说没有作业；课表没取到时不说没有课', () {
    final b = back(const []);
    expect(b.text, '接下来一周没有课，\n也没有要交的作业。');
    expect(b.asks.first, '最近有什么活动');
    expect(back(const [], known: false).text, '接下来一周没有课。');
    expect(back(null).text, isNull);
    expect(back(null, homework: [db]).text, '「数据库系统」的作业明天 23:59 截止。');
    expect(back(null).asks, hasLength(2));
  });
}
