import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../handin/handin.dart';
import '../../l10n/l10n.dart';
import '../../state/handin.dart';
import '../../state/my_courses.dart';
import '../async_view.dart';
import '../failure.dart';
import '../handin/handin_page.dart';
import '../intake/add_sheet.dart';
import 'course_page.dart';
import 'course_rows.dart';

/// 我的课程：各门课没交的作业，下面是本学期的课。
class MyCoursesPage extends ConsumerWidget {
  const MyCoursesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final courses = ref.watch(myCoursesProvider);
    final book = ref.watch(handinBookProvider);
    final open = openHandins(book.value?.handins.values ?? const []);
    return Scaffold(
      body: RucPage(
        title: l10n.myCoursesTitle,
        actions: [
          RucBarAction(
            icon: Icons.add_rounded,
            tooltip: l10n.courseAdd,
            onPressed: () => unawaited(showAddSheet(context)),
          ),
        ],
        onRefresh: () => refreshMyCourses(ProviderScope.containerOf(context, listen: false)),
        children: [
          RucSectionLabel(text: l10n.courseWorks, first: true),
          if (book.hasError)
            RucFailure(error: book.error!, onRetry: () => ref.invalidate(handinBookProvider))
          else if (open.isEmpty)
            // 读本机的一份，一两帧的事，读出来之前不说没有。
            CourseNone(book.hasValue ? l10n.courseWorksEmpty : '')
          else
            CourseGroup(children: [
              for (final h in open)
                CourseDueRow(
                  key: ValueKey(h.id),
                  title: h.title,
                  course: h.course!.title,
                  due: h.due,
                  onTap: () => unawaited(HandinPage.open(context, h.id)),
                ),
            ]),
          RucSectionLabel(text: l10n.courseThisTerm),
          RucAsync(
            value: courses,
            onRetry: () => ref.invalidate(myCoursesProvider),
            data: (courses) => courses.isEmpty
                ? CourseNone(l10n.courseEmpty)
                : CourseGroup(children: [
                    for (final course in courses)
                      CourseRow(
                        key: ValueKey(course.ids.first),
                        title: course.name,
                        meta: slotsText(l10n, course.slots),
                        value: switch (open.where((h) => course.owns(h.course)).length) {
                          0 => null,
                          final n => l10n.courseWorkCount(n),
                        },
                        onTap: () => unawaited(CoursePage.open(context, course)),
                      ),
                  ]),
          ),
          const SizedBox(height: Gap.xl),
        ],
      ),
    );
  }
}

/// 有课程、还没交的，截止早的在前，没有截止的在后。
List<Handin> openHandins(Iterable<Handin> handins) => [
      for (final h in handins)
        if (h.course != null && !h.done) h,
    ]..sort((a, b) => switch ((a.due?.deadline, b.due?.deadline)) {
        (final x?, final y?) => x.compareTo(y),
        (null, null) => 0,
        (null, _) => 1,
        (_, null) => -1,
      });
