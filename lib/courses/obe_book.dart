/// 课程平台（OBE）上的作业，存在本机的那部分：用户标过哪些已经交了，以及排提醒要用的一份。
///
/// 小组作业由组员交，平台上仍是没交，也不说是谁交的，只有用户自己知道。
library;

import '../agenda/agenda.dart';

/// 还没截止、也没交的一项，提醒照它排：后台不去登录平台。
typedef ObeUpcoming = ({String id, String title, AgendaLink course, DateTime due});

class ObeBook {
  const ObeBook({this.marked = const {}, this.since = const {}, this.upcoming = const []});

  /// 作业编号（`ObeWork.id`）→ 什么时候标的。
  final Map<String, DateTime> marked;

  /// 教学班号 → 第一次取到这门课的时刻。在那以前就截止的不进待办。
  final Map<String, DateTime> since;
  final List<ObeUpcoming> upcoming;

  /// [at] 为 null 是撤销。
  ObeBook mark(String id, DateTime? at) => ObeBook(
        marked: at == null ? ({...marked}..remove(id)) : {...marked, id: at},
        since: since,
        upcoming: upcoming,
      );

  /// 刚从平台取到一遍。和存着的一样就返回自己，不必写盘。
  ObeBook seen(Iterable<String> courses, List<ObeUpcoming> upcoming, DateTime now) {
    final fresh = {for (final c in courses) if (!since.containsKey(c)) c: now};
    final same = upcoming.length == this.upcoming.length &&
        [for (final (i, u) in upcoming.indexed) u == this.upcoming[i]].every((same) => same);
    return fresh.isEmpty && same ? this : ObeBook(marked: marked, since: {...since, ...fresh}, upcoming: upcoming);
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
      };

  static ObeBook fromJson(Object? json) {
    final {'marked': Map<String, dynamic> marked, 'since': Map<String, dynamic> since, 'upcoming': List<dynamic> upcoming} =
        json as Map<String, dynamic>;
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
    );
  }
}
