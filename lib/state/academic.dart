/// 本科教务里研究生也能用的几样：空闲教室、考试安排。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../plugins/record_services.dart';
import '../systems/course_catalog.dart';
import '../systems/graduate/timetable.dart';
import '../systems/portal/identity.dart';
import '../systems/undergraduate/exams.dart';
import '../systems/undergraduate/free_rooms.dart';
import 'dependencies.dart';
import 'identity.dart';
import 'snapshots.dart';
import 'sources.dart';
import 'plugged.dart';

/// 查空闲教室的底子：当前学期、校历、作息。一天之内不变，见 [Sources.roomTerm]。
final roomTermProvider = FutureProvider.autoDispose<RoomTerm>((ref) => ref.source(Sources.roomTerm, () {
  ref.watch(signInEpochProvider);
  return ref.watch(undergraduateRepositoryProvider).roomTerm();
}), name: Sources.roomTerm.name);

/// 某天某个大节各楼的空闲数。键是（那一天, 第几个大节）。
final vacanciesProvider = FutureProvider.autoDispose
    .family<List<BuildingVacancy>, (DateTime, int)>((ref, key) => ref.plugged(vacanciesData, (day: key.$1, period: key.$2), ref.source(Sources.vacancies, () async {
  final repo = ref.watch(undergraduateRepositoryProvider);
  final term = await ref.watch(roomTermProvider.future);
  return repo.vacancies(term, key.$1, term.periods[key.$2]);
}, argument: key, plugs: const [vacanciesData])), name: Sources.vacancies.name);

/// 某栋楼某天某个大节空着的教室。键是（那一天, 第几个大节, 楼）。
final freeRoomsProvider = FutureProvider.autoDispose
    .family<List<FreeRoom>, (DateTime, int, BuildingVacancy)>((ref, key) async {
  final term = await ref.watch(roomTermProvider.future);
  return ref.plugged(
    freeRoomsData,
    (day: key.$1, period: key.$2, building: key.$3.name),
    ref.watch(undergraduateRepositoryProvider).freeRooms(term, key.$3, key.$1, term.periods[key.$2]),
  );
}, name: 'freeRooms');

/// 本学期各批次的考试。考前那几天会改考场：过了新鲜期，再打开时先画旧的、再重取，
/// 见 [Sources.exams]。
final examsProvider =
    FutureProvider.autoDispose<List<(ExamBatch, List<Exam>)>>((ref) => ref.plugged(examsData, null, ref.source(Sources.exams, () {
  ref.watch(signInEpochProvider);
  return ref.watch(undergraduateRepositoryProvider).exams();
},
        snapshot: examsCodec,
        // 一场考试考完，考场、座位可能跟着改：到点重取。
        expiresAt: (batches) => nextAfter([
              for (final (_, exams) in batches)
                for (final e in exams)
                  if (examSlot(e.time) case final slot?) slot.day.add(slot.to),
            ], DateTime.now()),
        plugs: const [examsData])),
    name: Sources.exams.name);

/// 此刻的空闲教室：今天还没结束的第一个大节里，全校一共空着几间，哪栋楼最多。
///
/// 今天不在教学周里、或者今天的大节都过了，就是 null——这时说「此刻」没有意义。
class FreeRoomsNow {
  const FreeRoomsNow({required this.period, required this.total, required this.best, required this.buildings});

  final RoomPeriod period;
  final int total;

  /// 空得最多的那栋楼。
  final BuildingVacancy best;

  /// 各楼此刻空几间，给只看一栋楼的磁贴用。
  final List<BuildingVacancy> buildings;
}

final freeRoomsNowProvider = FutureProvider.autoDispose<FreeRoomsNow?>((ref) async {
  final term = await ref.watch(roomTermProvider.future);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (term.slotOf(today) == null) return null;
  final sinceMidnight = now.difference(today);
  final index = term.periods.indexWhere((p) => p.to > sinceMidnight);
  if (index < 0) return null;
  final buildings = await ref.watch(vacanciesProvider((today, index)).future);
  if (buildings.isEmpty) {
    throw StateError('${term.code} 学期查到的教学楼一栋都没有');
  }
  return FreeRoomsNow(
    period: term.periods[index],
    total: buildings.fold(0, (sum, b) => sum + b.free),
    best: buildings.reduce((a, b) => b.free > a.free ? b : a),
    buildings: buildings,
  );
}, name: 'freeRoomsNow');

/// 这学期有哪些教学楼：按今天第一个大节查一次。给「看哪栋楼」的选项用，所以不论
/// 现在几点都要查得到；学期外的日子没有可查的。
final teachingBuildingsProvider = FutureProvider.autoDispose<List<BuildingVacancy>>((ref) async {
  final term = await ref.watch(roomTermProvider.future);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (term.slotOf(today) == null) throw StateError('今天不在 ${term.code} 学期里，查不到教学楼');
  return ref.watch(vacanciesProvider((today, 0)).future);
}, name: 'teachingBuildings');

/// 全校课程查询的来源：本科身份是本科教务，其余是研究生系统，与课表一致。
final courseCatalogProvider = FutureProvider.autoDispose<CourseCatalog>((ref) async {
  final level = (await ref.watch(accountProvider.future)).current.level;
  return level == StudyLevel.undergraduate
      ? ref.watch(undergraduateRepositoryProvider)
      : ref.watch(graduateRepositoryProvider);
}, name: 'courseCatalog');

/// 全校课程查询的学期清单与默认学期。
final courseTermsProvider = FutureProvider.autoDispose<({List<Term> terms, Term initial})>((ref) async {
  ref.watch(signInEpochProvider);
  final catalog = await ref.watch(courseCatalogProvider.future);
  final terms = await catalog.courseTerms();
  return (terms: terms, initial: catalog.defaultCourseTerm(terms));
}, name: 'courseTerms');

/// 某学期、某关键字的一页课程，从第 1 页起。
final courseSearchProvider = FutureProvider.autoDispose.family<CoursePage, (Term, String, int)>((ref, key) async {
  ref.watch(signInEpochProvider);
  final catalog = await ref.watch(courseCatalogProvider.future);
  final (term, keyword, page) = key;
  return ref.plugged(
    courseSearchData,
    (term: term, keyword: keyword, page: page),
    catalog.searchCourses(term, keyword, page: page),
  );
}, name: 'courseSearch');
