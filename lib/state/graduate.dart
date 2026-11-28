import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../systems/graduate/grades.dart';
import '../systems/graduate/timetable.dart';
import '../systems/undergraduate/transcript.dart';
import 'dependencies.dart';

/// 全部成绩，按学期分组。不落盘，也不随页面丢：期末那几天会反复点进来看。
final gradesProvider = FutureProvider<List<(Term, List<Grade>)>>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(graduateRepositoryProvider).grades();
}, name: 'grades');

/// 本科教务的全部成绩。本科（含校友）身份才查它。
final undergradTranscriptProvider = FutureProvider<UndergradTranscript>((ref) {
  ref.watch(signInEpochProvider);
  return ref.watch(undergraduateRepositoryProvider).transcript();
}, name: 'undergradTranscript');
