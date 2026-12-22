import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../courses/my_course.dart';
import '../../courses/obe_match.dart';
import '../../design/components.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../handin/handin.dart';
import '../../l10n/l10n.dart';
import '../../state/handin.dart';
import '../../state/my_courses.dart';
import '../../state/obe.dart';
import '../../systems/obe/obe.dart';
import '../async_view.dart';
import '../failure.dart';
import '../handin/handin_page.dart';
import '../intake/add_sheet.dart';
import 'course_page.dart';
import 'course_rows.dart';
import 'obe_pages.dart';

/// 我的课程：各门课没交的作业，下面是本学期的课。
class MyCoursesPage extends ConsumerWidget {
  const MyCoursesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    final courses = ref.watch(myCoursesProvider);
    final book = ref.watch(handinBookProvider);
    final now = DateTime.now();
    final account = ref.watch(obeAccountProvider);
    final obe = ref.watch(obeContentProvider);
    final obeWorks = ref.watch(obeWorksProvider).value ?? const <ObeWork>[];
    final works = openWorks(openHandins(book.value?.handins.values ?? const []), obeWorks, now);
    // 平台上有、课表里没有的课，排在课表的课后面。
    final others = [
      for (final m in ref.watch(obeMatchedProvider).value ?? const <ObeMatched>[])
        if (!(courses.value ?? const <MyCourse>[]).any((c) => c.ids.first == m.course.ids.first)) m.course,
    ];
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
        onRefresh: () {
          final container = ProviderScope.containerOf(context, listen: false);
          container.invalidate(obeContentProvider);
          return refreshMyCourses(container);
        },
        children: [
          RucSectionLabel(text: l10n.courseWorks, first: true),
          if (book.hasError)
            RucFailure(error: book.error!, onRetry: () => ref.invalidate(handinBookProvider))
          else if (works.isEmpty)
            // 读本机的一份，一两帧的事，读出来之前不说没有。
            CourseNone(book.hasValue ? l10n.courseWorksEmpty : '')
          else
            CourseGroup(children: [
              for (final w in works)
                CourseDueRow(
                  key: ValueKey(w.id),
                  title: w.title,
                  course: w.course.title,
                  due: w.due,
                  onTap: () => unawaited(w.open(context)),
                ),
            ]),
          // 要重新登录的写在下面「课程平台」那一行。
          if (obe.hasError && !obe.isLoading && obe.error is! ObeSignInRequired)
            Padding(
              padding: const EdgeInsets.only(left: pageInset + Gap.xs, right: pageInset - Gap.s),
              child: Row(
                children: [
                  Expanded(child: Text(l10n.obeFailed, style: context.type.rowMeta)),
                  RucTextButton(label: l10n.actionRetry, onPressed: () => ref.invalidate(obeContentProvider)),
                ],
              ),
            ),
          RucSectionLabel(text: l10n.courseThisTerm),
          RucAsync(
            value: courses,
            onRetry: () => ref.invalidate(myCoursesProvider),
            data: (courses) => courses.isEmpty && others.isEmpty
                ? CourseNone(l10n.courseEmpty)
                : CourseGroup(children: [
                    for (final course in [...courses, ...others])
                      CourseRow(
                        key: ValueKey(course.ids.first),
                        title: course.name,
                        meta: slotsText(l10n, course.slots),
                        value: switch (works.where((w) => course.owns(w.course)).length) {
                          0 => null,
                          final n => l10n.courseWorkCount(n),
                        },
                        onTap: () => unawaited(CoursePage.open(context, course)),
                      ),
                  ]),
          ),
          RucSectionLabel(text: l10n.coursePlatforms),
          CourseGroup(children: [
            CourseRow(
              title: l10n.obeName,
              value: switch (account.value) {
                null => account.hasValue ? l10n.obeSignedOut : null,
                ObeAccount(expired: true) => l10n.obeExpired,
                _ => l10n.obeSignedIn,
              },
              onTap: account.hasValue ? () => unawaited(openObeAccount(context, account.value)) : null,
            ),
          ]),
          const SizedBox(height: Gap.xl),
        ],
      ),
    );
  }
}

/// 有课程、还没交的，次序不管，见 [openWorks]。
List<Handin> openHandins(Iterable<Handin> handins) => [
      for (final h in handins)
        if (h.course != null && !h.done) h,
    ];

/// 要交的一项，不管交到哪里。
typedef OpenWork = ({
  String id,
  String title,
  AgendaLink course,
  TodoDue? due,
  Future<void> Function(BuildContext context) open,
});

/// 自己加的与平台上的合成一列，截止早的在前，没有截止的在后。平台上过了截止的不在这里。
List<OpenWork> openWorks(List<Handin> handins, List<ObeWork> obe, DateTime now) => [
      for (final h in handins)
        (id: h.id, title: h.title, course: h.course!, due: h.due, open: (context) => HandinPage.open(context, h.id)),
      for (final w in obe)
        if (w.open(now))
          (
            id: 'obe-${w.homework.id}',
            title: w.homework.title,
            course: w.course.link,
            due: w.due,
            open: (context) => ObeHomeworkPage.open(context, w.homework.id),
          ),
    ]..sort((a, b) => switch ((a.due?.deadline, b.due?.deadline)) {
        (final x?, final y?) => x.compareTo(y),
        (null, null) => 0,
        (null, _) => 1,
        (_, null) => -1,
      });
