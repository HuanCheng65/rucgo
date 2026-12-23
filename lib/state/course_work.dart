/// 各门课的作业与课件，一次取齐，给 Remi 用。「我的课程」页直接看各自的 provider。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/assistant_data.dart' show CourseWork;
import '../courses/my_course.dart';
import '../courses/obe_match.dart';
import '../handin/handin.dart';
import 'handin.dart';
import 'my_courses.dart';
import 'obe.dart';

/// 一处取不到不连累别处，记在 [CourseWork.failed] 里。
Future<CourseWork> readCourseWork(ProviderContainer container) async {
  final failed = <String, Object>{};
  Future<T> or<T>(String what, Future<T> value, T fallback) => value.onError<Object>((error, _) {
        failed[what] = error;
        return fallback;
      });

  // 三样同时取；听着，取的过程里不会被回收。
  final subs = [
    container.listen(myCoursesProvider, (_, _) {}),
    container.listen(obeMatchedProvider, (_, _) {}),
    container.listen(obeWorksProvider, (_, _) {}),
  ];
  try {
    final (courses, connected, handins, works) = await (
      or('课表', container.read(myCoursesProvider.future), const <MyCourse>[]),
      or('OBE 账号', container.read(obeAccountProvider.future).then((a) => a != null), true),
      or('用户添加的作业', container.read(handinBookProvider.future).then((b) => b.handins.values.toList()), const <Handin>[]),
      or('OBE 作业', _settled(container, obeWorksProvider), const <ObeWork>[]),
    ).wait;
    return (
      connected: connected,
      courses: courses,
      works: works,
      matched: container.read(obeMatchedProvider).value ?? const <ObeMatched>[],
      handins: handins,
      failed: failed,
    );
  } finally {
    for (final sub in subs) {
      sub.close();
    }
  }
}

/// 等到不再是加载中。
Future<T> _settled<T>(ProviderContainer container, Provider<AsyncValue<T>> provider) {
  final done = Completer<T>();
  final sub = container.listen(provider, fireImmediately: true, (_, value) {
    if (done.isCompleted || value.isLoading) return;
    switch (value) {
      case AsyncData(:final value):
        done.complete(value);
      case AsyncError(:final error, :final stackTrace):
        done.completeError(error, stackTrace);
      case _:
        break;
    }
  });
  return done.future.whenComplete(sub.close);
}
