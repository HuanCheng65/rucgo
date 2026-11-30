/// 新成绩：当前身份的成绩，与「看过的」比，见 [WatchedSource]。
///
/// 研究生与本科的成绩来自两个系统、两种形状，这里各自换成 [GradeRecord]，上面
/// 只认这一种。以后的出分推送用同一个来源、另一个游标（`notified`）。
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../systems/portal/identity.dart';
import '../systems/watch.dart';
import 'dependencies.dart';
import 'graduate.dart';
import 'identity.dart';

/// 一门课的一次成绩，两边系统共用的样子。
class GradeRecord implements Watched {
  const GradeRecord({required this.term, required this.course, required this.attempt, required this.score});

  /// 学期名，如「2026-2027学年秋季学期」。
  final String term;
  final String course;

  /// 「首修」「重修」这类；同一门课重修会再出一条，靠它区分。
  final String attempt;

  /// 成绩那一栏：分数或「P」。
  final String score;

  @override
  String get watchKey => '$term|$course|$attempt';

  @override
  String get watchContent => score;
}

/// 游标存在设置的同一个存储里，键形如 `watch.grades.seen`。
class PrefsWatchStore implements WatchStore {
  const PrefsWatchStore(this._prefs);

  final SharedPreferencesWithCache _prefs;

  static String key(String source, String cursor) => 'watch.$source.$cursor';

  @override
  WatchCursor? read(String source, String cursor) {
    final saved = _prefs.getString(key(source, cursor));
    if (saved == null) return null;
    final map = jsonDecode(saved);
    if (map is! Map<String, dynamic>) throw FormatException('存的 $source.$cursor 游标不是对象');
    return map.map((k, v) => MapEntry(k, v as String));
  }

  @override
  Future<void> write(String source, String cursor, WatchCursor value) =>
      _prefs.setString(key(source, cursor), jsonEncode(value));
}

/// 「看过的」游标前移过几次（打开了我的申请、报修页）。
///
/// 替别处说「有了新结果」的地方（「今天」页的此刻）只看一眼手上的数据、不订阅数据
/// 源（订阅了就会因为它而重取），游标前移了靠 watch 这个得知。
final seenRevisionProvider = NotifierProvider<SeenRevision, int>(SeenRevision.new, name: 'seenRevision');

class SeenRevision extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

/// 成绩的两个游标。设置存储要求事先列出所有键，见 [SettingKeys.all]。
const gradesSeenCursor = 'seen';
const gradesNotifiedCursor = 'notified';
final gradeWatchKeys = {
  PrefsWatchStore.key('grades', gradesSeenCursor),
  PrefsWatchStore.key('grades', gradesNotifiedCursor),
};

final gradeSourceProvider = Provider<WatchedSource<GradeRecord>>(
  (ref) => WatchedSource('grades', PrefsWatchStore(ref.watch(preferencesProvider))),
);

/// 当前身份的全部成绩，换成 [GradeRecord]。成绩去哪查由培养层次决定，与成绩页
/// 一致；层次不明的身份没有成绩可看，直接报错，不当成「没有成绩」。
final gradeRecordsProvider = FutureProvider<List<GradeRecord>>((ref) async {
  final level = (await ref.watch(accountProvider.future)).current.level;
  return switch (level) {
    StudyLevel.graduate => [
        for (final (term, grades) in await ref.watch(gradesProvider.future))
          for (final g in grades)
            GradeRecord(term: term.name, course: g.course, attempt: g.attempt, score: g.score),
      ],
    StudyLevel.undergraduate => [
        for (final term in (await ref.watch(undergradTranscriptProvider.future)).terms)
          for (final c in term.courses)
            GradeRecord(term: term.name, course: c.name, attempt: c.exam, score: c.score),
      ],
    StudyLevel.other || null => throw StateError('当前身份的培养层次是「$level」，不知道去哪查成绩'),
  };
}, name: 'gradeRecords');

/// 打开成绩页以来新出的、变了的成绩。
final newGradesProvider = FutureProvider<Changes<GradeRecord>>((ref) async {
  final records = await ref.watch(gradeRecordsProvider.future);
  return ref.watch(gradeSourceProvider).changes(records, gradesSeenCursor);
}, name: 'newGrades');

/// 看过成绩了：把「看过的」前移到现在的样子。「推送过的」一起前移：在 App 里看到了，
/// 后台就不必再为它发通知。
Future<void> markGradesSeen(WidgetRef ref) async {
  final records = await ref.read(gradeRecordsProvider.future);
  final source = ref.read(gradeSourceProvider);
  await source.advance(records, gradesSeenCursor);
  await source.advance(records, gradesNotifiedCursor);
  ref.invalidate(newGradesProvider);
}
