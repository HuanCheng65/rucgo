/// 上次看到的样子：课与校历、考试、申请。变没变由代码比对，变了才问模型。
library;

import '../../../agent/tools/format.dart';
import '../../../systems/hall/hall.dart';
import '../../../systems/portal/schedule.dart';
import '../../../systems/undergraduate/exams.dart';

class Snapshot {
  const Snapshot({required this.account, required this.days, this.exams, this.applications});

  factory Snapshot.fromJson(Map<String, dynamic> json) {
    Map<String, String>? strings(Object? value) => (value as Map?)?.cast<String, String>();
    return Snapshot(
      account: json['account'] as String,
      days: {
        for (final MapEntry(:key, :value) in (json['days'] as Map).entries) key as String: (value as List).cast<String>(),
      },
      exams: strings(json['exams']),
      applications: strings(json['applications']),
    );
  }

  /// 是哪个身份的：换了身份就从头看起。
  final String account;

  /// 日期 → 那天的课与校历，一条一行。用户自己加的日程不在里面：改动是用户自己做的。
  final Map<String, List<String>> days;

  /// 考试与申请，编号 → 写法。这次没有取到的为空。
  final Map<String, String>? exams;
  final Map<String, String>? applications;

  Map<String, Object?> toJson() => {
    'account': account,
    'days': days,
    'exams': ?exams,
    'applications': ?applications,
  };

  /// 这次没有取到的，留着 [old] 里的，下次再比。
  Snapshot over(Snapshot? old) => old == null || old.account != account
      ? this
      : Snapshot(
          account: account,
          days: days,
          exams: exams ?? old.exams,
          applications: applications ?? old.applications,
        );
}

Map<String, List<String>> daysOf(List<ScheduleDay> days) => {
  for (final d in days)
    ymd(d.day): [
      for (final e in d.events)
        if (e.categoryId != 0)
          [e.allDay ? '全天' : '${hm(e.from)}-${hm(e.to)}', e.title, if (e.location.isNotEmpty) e.location].join(' '),
    ],
};

Map<String, String> examsOf(List<(ExamBatch, List<Exam>)> batches) => {
  for (final (batch, exams) in batches)
    for (final e in exams)
      '${batch.id}/${e.className}/${e.course}': [
        e.course,
        e.time,
        ?e.room,
        if (e.seat case final seat?) '座位 $seat',
      ].join(' '),
};

/// 撤销是用户自己做的，不算；刚提交、还在办的在 [changesSince] 里不算新消息，靠开头的「办理中」认。
Map<String, String> applicationsOf(List<HallApplication> all) => {
  for (final a in all)
    if (a.status != _revoked)
      '${a.instId}': '${a.ongoing ? _ongoing : ''}${a.name}：${[a.statusText, ?a.node].join('，')}',
};

const _revoked = 1;
const _ongoing = '办理中 ';

/// 从 [old] 到 [now] 变了什么，一条一行。只比 [today] 起、两边都有的日子。
List<String> changesSince(Snapshot old, Snapshot now, {required DateTime today}) {
  if (old.account != now.account) return const [];
  final from = ymd(today);
  final out = <String>[];
  for (final MapEntry(key: day, value: lines) in now.days.entries) {
    final before = old.days[day];
    if (before == null || day.compareTo(from) < 0) continue;
    final gone = _without(before, lines);
    final added = _without(lines, before);
    if (gone.isEmpty && added.isEmpty) continue;
    out.add([
      '$day（${weekdayName(DateTime.parse(day))}）日程',
      if (gone.isNotEmpty) '原来有：${gone.join('；')}',
      if (added.isNotEmpty) '现在是：${added.join('；')}' else '现在没有了',
    ].join('，'));
  }
  if ((old.exams, now.exams) case (final before?, final after?)) {
    for (final MapEntry(:key, :value) in after.entries) {
      if (before[key] == value) continue;
      out.add(before.containsKey(key) ? '考试改为：$value，原来是：${before[key]}' : '新的考试安排：$value');
    }
  }
  if ((old.applications, now.applications) case (final before?, final after?)) {
    for (final MapEntry(:key, :value) in after.entries) {
      if (before[key] == value || (!before.containsKey(key) && value.startsWith(_ongoing))) continue;
      out.add('申请有进展：$value');
    }
  }
  return out;
}

/// [a] 里有、[b] 里没有的，重复的按个数算。
List<String> _without(List<String> a, List<String> b) {
  final rest = [...b];
  return [for (final line in a) if (!rest.remove(line)) line];
}
