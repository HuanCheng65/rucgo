import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/graduate/grades.dart';
import '../systems/graduate/timetable.dart';
import 'dependencies.dart';

/// 全部成绩，按学期分组。不落盘，也不随页面丢：期末那几天会反复点进来看。
final gradesProvider = FutureProvider<List<(Term, List<Grade>)>>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(graduateRepositoryProvider).grades();
}, name: 'grades');
