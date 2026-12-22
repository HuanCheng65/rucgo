import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/data_services.dart';
import '../systems/graduate/grades.dart';
import '../systems/graduate/study_plan.dart';
import '../systems/graduate/timetable.dart';
import '../systems/undergraduate/transcript.dart';
import 'dependencies.dart';
import 'plugged.dart';
import 'snapshots.dart';
import 'sources.dart';

/// 全部成绩，按学期分组。不落盘，也不随页面丢：期末那几天会反复点进来看。
final gradesProvider = FutureProvider<List<(Term, List<Grade>)>>((ref) async {
  final school = ref.source(Sources.grades, () {
    ref.watch(signInEpochProvider);
    return ref.watch(graduateRepositoryProvider).grades();
  }, snapshot: graduateGradesCodec, plugs: const [gradesData]);
  final data = await ref.plugged(gradesData, null, school.then<GradesData>(GraduateGrades.new));
  return (data as GraduateGrades).terms;
}, name: Sources.grades.name);

/// 本科教务的全部成绩。本科（含校友）身份才查它。
final undergradTranscriptProvider = FutureProvider<UndergradTranscript>((ref) async {
  final school = ref.source(Sources.undergradTranscript, () {
    ref.watch(signInEpochProvider);
    return ref.watch(undergraduateRepositoryProvider).transcript();
  }, snapshot: transcriptCodec, plugs: const [gradesData]);
  final data = await ref.plugged(gradesData, null, school.then<GradesData>(UndergraduateGrades.new));
  return (data as UndergraduateGrades).transcript;
}, name: Sources.undergradTranscript.name);

/// 研究生的学分进度：培养方案、全部成绩、本学期课表三样合起来算，见 [creditProgress]。
/// 成绩与 [gradesProvider] 共用，不重复取。
final creditProgressProvider = FutureProvider.autoDispose<CreditProgress>((ref) => ref.source(Sources.creditProgress, () async {
  ref.watch(signInEpochProvider);
  final repo = ref.watch(graduateRepositoryProvider);
  Future<List<CourseTask>> current() async {
    final terms = await repo.terms();
    return (await repo.timetable(repo.defaultTerm(terms))).timetable.courses;
  }

  final (plan, grades, courses) = await (repo.studyPlan(), ref.watch(gradesProvider.future), current()).wait;
  return creditProgress(plan, [for (final (_, gs) in grades) ...gs], courses);
}), name: Sources.creditProgress.name);
