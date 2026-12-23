/// OBE 上有什么是新的：与用户已经知道的（`ObeBook.told`）比。
library;

import 'dart:async';
import 'dart:developer' show log;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../courses/my_course.dart';
import '../courses/obe_match.dart';
import '../systems/obe/obe.dart';
import 'obe.dart';
import 'obe_book.dart';

String _workKey(ObeHomework h) => 'h${h.id}';
String _fileKey(ObeFile f) => 'd${f.id}';

/// 各门课现在的样子，存进 `ObeBook.told`。作业记着截止，改了比得出来。
Map<String, Map<String, String>> obeSnapshot(List<ObeMatched> matched) => {
      for (final (course: _, :content) in matched)
        content.course.id: {
          for (final h in content.homeworks) _workKey(h): h.due?.toIso8601String() ?? '',
          for (final f in content.documents) _fileKey(f): '',
        },
    };

/// 新布置的作业、截止改了的作业、新课件。交了的、已经截止的不用说；第一次见的课没有可比的，
/// 不算新。
({List<ObeWork> homeworks, List<ObeWork> moved, List<({MyCourse course, ObeFile file})> files}) obeNews(
    List<ObeMatched> matched, List<ObeWork> works, Map<String, Map<String, String>> told, DateTime now) {
  final open = [for (final w in works) if (w.open(now) && told.containsKey(w.obeCourse)) w];
  String? known(ObeWork w) => told[w.obeCourse]![_workKey(w.homework)];
  return (
    homeworks: [for (final w in open) if (known(w) == null) w],
    moved: [
      for (final w in open)
        if (known(w) case final before? when before != (w.homework.due?.toIso8601String() ?? '')) w,
    ],
    files: [
      for (final (:course, :content) in matched)
        if (told[content.course.id] case final before?)
          for (final f in content.documents)
            if (!before.containsKey(_fileKey(f))) (course: course, file: f),
    ],
  );
}

/// 看着它的页面把取到的都算作用户知道了，后台不再为它们发通知。
final obeSeenProvider = Provider.autoDispose<void>((ref) {
  ref.listen(obeMatchedProvider, fireImmediately: true, (_, matched) {
    if (matched case AsyncData(:final value, isLoading: false) when value.isNotEmpty) {
      scheduleMicrotask(() {
        if (!ref.mounted) return;
        unawaited(ref
            .read(obeBookProvider.notifier)
            .edit((book) => book.tell(obeSnapshot(value)))
            .onError((error, stack) => log('看过的作业没记下来', name: 'obe', error: error, stackTrace: stack)));
      });
    }
  });
}, name: 'obeSeen');
