/// 课程平台（OBE）上的作业，存在本机的那部分：用户标过哪些已经交了，排提醒要用的一份，以及
/// 哪些作业与课件已经知道了。
///
/// 小组作业由组员交，平台上仍是没交，也不说是谁交的，只有用户自己知道。
library;

import '../agenda/agenda.dart';

/// 还没截止、也没交的一项，提醒照它排：后台不去登录平台。
typedef ObeUpcoming = ({String id, String title, AgendaLink course, DateTime due});

class ObeBook {
  const ObeBook({this.marked = const {}, this.since = const {}, this.upcoming = const [], this.told = const {}});

  /// 作业编号（`ObeWork.id`）→ 什么时候标的。
  final Map<String, DateTime> marked;

  /// 教学班号 → 第一次取到这门课的时刻。在那以前就截止的不进待办。
  final Map<String, DateTime> since;
  final List<ObeUpcoming> upcoming;

  /// 用户已经知道的（在 App 里看到过，或通知过）：教学班号 → 作业与课件的键 → 内容。新作业、
  /// 新课件是与它比出来的。没有的课是第一次见，现在的样子就是起点。
  final Map<String, Map<String, String>> told;

  /// [at] 为 null 是撤销。
  ObeBook mark(String id, DateTime? at) => ObeBook(
        marked: at == null ? ({...marked}..remove(id)) : {...marked, id: at},
        since: since,
        upcoming: upcoming,
        told: told,
      );

  /// [now] 里的几门课现在的样子，用户都知道了。
  ObeBook tell(Map<String, Map<String, String>> now) => now.entries.every((e) => _same(told[e.key], e.value))
      ? this
      : ObeBook(marked: marked, since: since, upcoming: upcoming, told: {...told, ...now});

  static bool _same(Map<String, String>? a, Map<String, String> b) =>
      a != null && a.length == b.length && b.entries.every((e) => a[e.key] == e.value);

  /// 刚从平台取到一遍。和存着的一样就返回自己，不必写盘。
  ObeBook seen(Iterable<String> courses, List<ObeUpcoming> upcoming, DateTime now) {
    final fresh = {for (final c in courses) if (!since.containsKey(c)) c: now};
    final same = upcoming.length == this.upcoming.length &&
        [for (final (i, u) in upcoming.indexed) u == this.upcoming[i]].every((same) => same);
    return fresh.isEmpty && same ? this : ObeBook(marked: marked, since: {...since, ...fresh}, upcoming: upcoming, told: told);
  }

  Map<String, Object?> toJson() => {
        'marked': {for (final MapEntry(:key, :value) in marked.entries) key: value.toIso8601String()},
        'since': {for (final MapEntry(:key, :value) in since.entries) key: value.toIso8601String()},
        'upcoming': [
          for (final u in upcoming)
            {
              'id': u.id,
              'title': u.title,
              'course': {'to': u.course.to, 'title': u.course.title},
              'due': u.due.toIso8601String(),
            },
        ],
        'told': told,
      };

  static ObeBook fromJson(Object? json) {
    final {'marked': Map<String, dynamic> marked, 'since': Map<String, dynamic> since, 'upcoming': List<dynamic> upcoming} =
        json as Map<String, dynamic>;
    // 早先存的没有这一项。
    final told = json['told'] as Map<String, dynamic>? ?? const {};
    return ObeBook(
      marked: {for (final MapEntry(:key, :value) in marked.entries) key: DateTime.parse(value as String)},
      since: {for (final MapEntry(:key, :value) in since.entries) key: DateTime.parse(value as String)},
      upcoming: [
        for (final u in upcoming.cast<Map<String, dynamic>>())
          (
            id: u['id'] as String,
            title: u['title'] as String,
            course: AgendaLink(to: (u['course'] as Map)['to'] as String, title: (u['course'] as Map)['title'] as String),
            due: DateTime.parse(u['due'] as String),
          ),
      ],
      told: {for (final MapEntry(:key, :value) in told.entries) key: (value as Map<String, dynamic>).cast<String, String>()},
    );
  }
}
