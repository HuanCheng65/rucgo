import '../../l10n/l10n.dart';
import '../../state/term_calendar.dart';

/// 空页输入条上方的一句示例，点了就问。
///
/// 示例有两个用处：让人看出 Remi 能办哪几类事，把这会儿最可能问的放在手边。句子是
/// 写好的，每一句都有工具答得了；同一类事至多一句。
enum IntroExample {
  todayClasses,
  tomorrowClasses,
  mondayClasses,
  exams,
  grades,
  roomAfternoon,
  roomTonight,
  roomTomorrow,
  card,
  power,
  deadlines,
  certificate;

  String label(L10n l10n) => switch (this) {
        todayClasses => l10n.assistantTryTodayClasses,
        tomorrowClasses => l10n.assistantTryTomorrowClasses,
        mondayClasses => l10n.assistantTryMondayClasses,
        exams => l10n.assistantTryExams,
        grades => l10n.assistantTryGrades,
        roomAfternoon => l10n.assistantTryRoomAfternoon,
        roomTonight => l10n.assistantTryRoomTonight,
        roomTomorrow => l10n.assistantTryRoomTomorrow,
        card => l10n.assistantTryCard,
        power => l10n.assistantTryPower,
        deadlines => l10n.assistantTryDeadlines,
        certificate => l10n.assistantTryCertificate,
      };
}

/// 空页上放几句。
const introExampleCount = 4;

/// 此刻该放哪几句：只看时刻、星期和校历，都是手机上现成的，不联网、不问模型。
///
/// [calendar] 是已经取到的校历，没有时为 null：照学期中排，只是不提考试与成绩。
/// [student] 为假（教职工、校友）时不提课、考试与成绩。
/// - 学期中：课（今天还有没有、明天的、周五晚上与周六问下周一的）、研讨间（上午问下
///   午，下午问今晚，晚上问明天）、校园卡（晚上九点以后换成宿舍电量）、要截止的通知。
/// - 考试周与它前一周：考试与成绩排到最前。
/// - 考完到放假、寒暑假：没课可问，成绩排到最前，再是卡、通知与办事。
/// - 节日放假：卡、通知、办事，成绩垫在最后。
List<IntroExample> introExamples(DateTime now, TermCalendar? calendar, {bool student = true}) {
  final today = DateTime(now.year, now.month, now.day);
  final during = calendar?.during(today)?.kind;
  final inTerm = calendar == null || calendar.weekOf(today) != null;
  final exams = calendar?.milestones
      .where((m) => m.kind == MilestoneKind.exams && !m.end.isBefore(today))
      .firstOrNull;
  final examSoon = exams != null && exams.start.difference(today).inDays <= 7;
  final examsOver = calendar != null &&
      calendar.milestones.any((m) => m.kind == MilestoneKind.exams && m.end.isBefore(today) && !m.start.isBefore(calendar.termStart));
  final classes = student &&
      inTerm && !examsOver && during != MilestoneKind.holiday && during != MilestoneKind.vacation;

  final money = now.hour >= 21 ? IntroExample.power : IntroExample.card;
  final picked = <IntroExample>[
    if (student && examSoon) ...[IntroExample.exams, IntroExample.grades],
    if (student && (examsOver || !inTerm)) IntroExample.grades,
    if (classes) _classes(now),
    if (classes) _room(now),
    money,
    IntroExample.deadlines,
    IntroExample.certificate,
    if (student) IntroExample.grades,
  ];
  return {...picked}.take(introExampleCount).toList();
}

/// 问哪一天的课：工作日五点以前问今天还有没有；之后问明天，明天是周末就问下周一。
IntroExample _classes(DateTime now) {
  if (now.weekday <= DateTime.friday && now.hour < 17) return IntroExample.todayClasses;
  final tomorrow = now.weekday % 7 + 1;
  return tomorrow <= DateTime.friday ? IntroExample.tomorrowClasses : IntroExample.mondayClasses;
}

IntroExample _room(DateTime now) => switch (now.hour) {
      < 12 => IntroExample.roomAfternoon,
      < 18 => IntroExample.roomTonight,
      _ => IntroExample.roomTomorrow,
    };
