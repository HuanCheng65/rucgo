/// 学期的骨架：第几周、考试周、放假、寒暑假，全从门户校历里读。
///
/// 不依赖教务的学期信息：研究生拿不到本科教务的那一份，而校历人人都有。实测
/// 校历里有「学期开始」「考试周」（每天一条）、「国庆节放假」这类节日放假、
/// 「学生寒假开始」，以及调课、会议、运动会等与学期进度无关的条目——后面这些
/// 认不出来就跳过，不报错：校历本来就会写各种事。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/portal/schedule.dart';
import 'dependencies.dart';
import 'snapshots.dart';
import 'sources.dart';
import 'plugged.dart';

enum MilestoneKind { exams, holiday, vacation, termStart }

/// 学期里的一个节点：考试周、某个节日放假、寒暑假、下学期开学。
class Milestone {
  const Milestone({required this.kind, required this.name, required this.start, required this.end});

  final MilestoneKind kind;

  /// 「考试周」「国庆节」「寒假」「学期开始」。
  final String name;

  /// 第一天与最后一天（含）。
  final DateTime start;
  final DateTime end;
}

class TermCalendar {
  const TermCalendar({required this.termStart, required this.breakStart, required this.milestones});

  /// 这学期「学期开始」那天。
  final DateTime termStart;

  /// 这学期之后寒假或暑假开始的那天；学期在它前一天结束。
  final DateTime breakStart;

  /// 所有认得出的节点，按开始日期排。
  final List<Milestone> milestones;

  /// 这学期共几周，从开学到放寒暑假。
  int get weekCount => (breakStart.difference(termStart).inDays / DateTime.daysPerWeek).ceil();

  /// [day] 是第几周；不在这学期里（已经放假）是 null。
  int? weekOf(DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    if (d.isBefore(termStart) || !d.isBefore(breakStart)) return null;
    return d.difference(termStart).inDays ~/ DateTime.daysPerWeek + 1;
  }

  /// [day] 落在哪个节点里（正在考试周、正在放假），没有就是 null。
  Milestone? during(DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    return milestones
        .where((m) => m.kind != MilestoneKind.termStart && !d.isBefore(m.start) && !d.isAfter(m.end))
        .firstOrNull;
  }

  /// [day] 之后开始的节点，近的在前。
  List<Milestone> after(DateTime day) {
    final d = DateTime(day.year, day.month, day.day);
    return [for (final m in milestones) if (m.start.isAfter(d)) m];
  }

  /// 从校历里认出 [today] 所在学期的骨架。
  ///
  /// 找不到「学期开始」或其后的寒暑假，说明取的区间不对或者校历的写法变了，直接
  /// 报错，不猜。
  factory TermCalendar.from(List<ScheduleDay> days, {required DateTime today}) {
    final titled = <String, List<DateTime>>{};
    for (final day in days) {
      for (final e in day.events) {
        if (e.categoryId != CalendarNotes.category) continue;
        (titled[e.title] ??= []).add(day.day);
      }
    }

    final milestones = <Milestone>[];
    titled.forEach((title, dates) {
      final kind = switch (title) {
        '学期开始' => MilestoneKind.termStart,
        '考试周' => MilestoneKind.exams,
        _ when title.endsWith('放假') => MilestoneKind.holiday,
        _ when RegExp(r'[寒暑]假开始').hasMatch(title) => MilestoneKind.vacation,
        _ => null,
      };
      if (kind == null) return;
      final name = switch (kind) {
        MilestoneKind.holiday => title.substring(0, title.length - 2),
        MilestoneKind.vacation => RegExp(r'[寒暑]假').firstMatch(title)![0]!,
        _ => title,
      };
      // 同一个标题连续几天是同一个节点（考试周每天一条）；隔开的是另一个。
      dates.sort();
      var start = dates.first;
      var end = dates.first;
      for (final d in dates.skip(1)) {
        if (d.difference(end).inDays <= 1) {
          end = d;
          continue;
        }
        milestones.add(Milestone(kind: kind, name: name, start: start, end: end));
        start = end = d;
      }
      milestones.add(Milestone(kind: kind, name: name, start: start, end: end));
    });
    milestones.sort((a, b) => a.start.compareTo(b.start));

    final d = DateTime(today.year, today.month, today.day);
    final starts = [
      for (final m in milestones)
        if (m.kind == MilestoneKind.termStart && !m.start.isAfter(d)) m.start,
    ];
    if (starts.isEmpty) throw StateError('校历里在 $d 之前没有「学期开始」');
    final termStart = starts.last;
    final breakStart = milestones
        .where((m) => m.kind == MilestoneKind.vacation && m.start.isAfter(termStart))
        .firstOrNull
        ?.start;
    if (breakStart == null) throw StateError('校历里 $termStart 开学之后没有寒暑假开始');
    return TermCalendar(termStart: termStart, breakStart: breakStart, milestones: milestones);
  }
}

/// 「今天」页要的学期骨架。
///
/// 取前五个月月初到后五个月月底：足够找到这学期的「学期开始」和下学期的开学。
/// 区间按月对齐，同一个月里每次问的都是同一段。只用其中的校历，区间长了服务端
/// 不回课也无所谓。
final termCalendarProvider = FutureProvider<TermCalendar>((ref) => ref.plugged(calendarData, null, ref.source(Sources.termCalendar, () async {
  ref.watch(signInEpochProvider);
  final repo = ref.watch(portalRepositoryProvider);
  final now = DateTime.now();
  final from = DateTime(now.year, now.month - 5);
  final to = DateTime(now.year, now.month + 6, 0);
  final days = await repo.schedule(from: from, to: to);
  return TermCalendar.from(days, today: now);
}, snapshot: termCalendarCodec, plugs: const [calendarData])), name: Sources.termCalendar.name);
