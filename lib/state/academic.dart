/// 本科教务里研究生也能用的几样：空闲教室、考试安排。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/undergraduate/exams.dart';
import '../systems/undergraduate/free_rooms.dart';
import 'dependencies.dart';

/// 查空闲教室的底子：当前学期、校历、作息。进页面取一次，离开就丢。
final roomTermProvider = FutureProvider.autoDispose<RoomTerm>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(undergraduateRepositoryProvider).roomTerm();
}, name: 'roomTerm');

/// 某天某个大节各楼的空闲数。键是（那一天, 第几个大节）。
final vacanciesProvider = FutureProvider.autoDispose
    .family<List<BuildingVacancy>, (DateTime, int)>((ref, key) async {
  final term = await ref.watch(roomTermProvider.future);
  return ref
      .watch(undergraduateRepositoryProvider)
      .vacancies(term, key.$1, term.periods[key.$2]);
}, name: 'vacancies');

/// 某栋楼某天某个大节空着的教室。键是（那一天, 第几个大节, 楼）。
final freeRoomsProvider = FutureProvider.autoDispose
    .family<List<FreeRoom>, (DateTime, int, BuildingVacancy)>((ref, key) async {
  final term = await ref.watch(roomTermProvider.future);
  return ref
      .watch(undergraduateRepositoryProvider)
      .freeRooms(term, key.$3, key.$1, term.periods[key.$2]);
}, name: 'freeRooms');

/// 本学期各批次的考试。进页面取一次，离开就丢：考前那几天会改考场，不留旧的。
final examsProvider =
    FutureProvider.autoDispose<List<(ExamBatch, List<Exam>)>>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(undergraduateRepositoryProvider).exams();
}, name: 'exams');
