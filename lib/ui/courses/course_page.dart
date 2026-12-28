import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../courses/my_course.dart';
import '../../courses/obe_match.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../handin/handin.dart';
import '../../l10n/l10n.dart';
import '../../plugins/details.dart';
import '../../plugins/homework.dart';
import '../../plugins/ui.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mail_desk.dart' show MailFound;
import '../../state/agenda.dart';
import '../../state/handin.dart';
import '../../state/my_courses.dart';
import '../../state/obe.dart';
import '../../state/obe_news.dart' show obeSeenProvider;
import '../agenda/agenda_format.dart';
import '../agenda/todo_sheet.dart';
import '../failure.dart';
import '../format.dart';
import '../handin/handin_page.dart';
import '../intake/add_sheet.dart';
import '../mail/mail_labels.dart';
import '../mail/mail_page.dart';
import 'course_rows.dart';
import 'my_courses_page.dart' show lateWorks, openHandins, openWorks;
import 'obe_pages.dart';

/// 交了的一项。[at] 用来排次序。
typedef _Done = ({DateTime at, bool past, Widget row});

/// 一门课：作业、待办、课件、邮件。除了作业，没有的那几组不出现。
class CoursePage extends ConsumerStatefulWidget {
  const CoursePage({super.key, required this.course});

  final MyCourse course;

  static Future<void> open(BuildContext context, MyCourse course) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CoursePage(course: course)));

  @override
  ConsumerState<CoursePage> createState() => _CoursePageState();
}

class _CoursePageState extends ConsumerState<CoursePage> {
  /// 邮件先列几封，其余的点开再列。
  static const _mailsShown = 5;
  bool _allMails = false;

  /// 课件同样。
  bool _allDocs = false;

  /// 截止了也交了的作业收着，点开再列。
  bool _allDone = false;

  MyCourse get _course => widget.course;

  /// 关联到这门课或它的考试的待办。作业在上面单列，这里不重复。
  List<AgendaTodo> _todos() {
    final ahead = ref.watch(agendaAheadProvider).value ?? const <AgendaEvent>[];
    final open = [for (final t in ref.watch(agendaTodosProvider).open) if (t.source != AgendaSource.handin && t.source != AgendaSource.obe) t];
    final about = {for (final id in _course.ids) for (final t in todosAbout(id, open, ahead)) t.id};
    return [for (final t in open) if (about.contains(t.id)) t];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = DateTime.now();
    final book = ref.watch(handinBookProvider);
    ref.watch(obeSeenProvider);
    final handins = [for (final h in book.value?.handins.values ?? const <Handin>[]) if (_course.owns(h.course)) h];
    final open = openHandins(handins);
    final sent = [for (final h in handins) if (h.done) h]
      ..sort((a, b) => b.records.last.at.compareTo(a.records.last.at));
    final obe = [for (final w in ref.watch(obeWorksProvider).value ?? const <ObeWork>[]) if (_same(w.course)) w];
    final late = lateWorks(obe, now);
    // 交了的，截止之前留在外面，截止以后（没有截止的，交了就是）收成一行。
    final done = <_Done>[
      for (final h in sent)
        (
          at: h.due?.deadline ?? h.records.last.at,
          past: h.due == null || !h.due!.deadline.isAfter(now),
          row: HomeworkRow(
            key: ValueKey(h.id),
            data: HomeworkProps.handin(h),
            rowInset: CourseFileRow.inset,
            onOpen: () => unawaited(HandinPage.open(context, h.id)),
            builder: (item) => CourseFileRow(
              item: item,
              file: h.records.last.files.firstOrNull?.name ?? '',
              title: item.text('title', h.title),
              meta: _time(l10n, h.records.last.at, now),
              onTap: () => unawaited(HandinPage.open(context, h.id)),
            ),
          ),
        ),
      for (final w in obe)
        if (w.done)
          (
            at: w.homework.due ?? w.markedAt ?? w.homework.at ?? now,
            past: w.homework.due == null || w.past(now),
            row: HomeworkRow(
              key: ValueKey(w.id),
              data: HomeworkProps.obe(w),
              onOpen: () => unawaited(ObeHomeworkPage.open(context, w.id)),
              builder: (item) => CourseRow(
                item: item,
                title: item.text('title', w.homework.title),
                meta: w.homework.due == null ? null : l10n.obeDueAt(_time(l10n, w.homework.due!, now)),
                value: w.finished ? l10n.obeFinished : l10n.obeMarked,
                onTap: () => unawaited(ObeHomeworkPage.open(context, w.id)),
              ),
            ),
          ),
    ]..sort((a, b) => b.at.compareTo(a.at));
    final past = [for (final d in done) if (d.past) d.row];
    final docs = [
      for (final m in ref.watch(obeMatchedProvider).value ?? const <ObeMatched>[])
        if (_same(m.course))
          for (final f in m.content.documents) (course: m.course, obeCourse: m.content.course.id, file: f),
    ];
    final works = openWorks(open, obe, now);
    final todos = _todos();
    final found = ref.watch(courseMailsProvider);
    final mailsFailed = found.hasError && !found.isLoading;
    final mails = mailsAbout(_course, found.value?.mails ?? const [], ref.watch(myCoursesProvider).value ?? [_course]);
    final slots = slotsWithRooms(l10n, _course.slots);

    return Scaffold(
      body: RucPage(
        title: _course.name,
        header: slots.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.only(top: Gap.xs),
                child: Text(slots, style: context.type.label.copyWith(height: 1.5)),
              ),
        actions: [
          RucBarAction(
            icon: Icons.add_rounded,
            tooltip: l10n.courseAdd,
            onPressed: () => unawaited(showAddSheet(context, course: _course.link)),
          ),
        ],
        children: [
          RucSectionLabel(text: l10n.courseWorks, first: true),
          RucSwitcher(
            resize: true,
            child: book.hasError
                ? RucFailure(error: book.error!, onRetry: () => ref.invalidate(handinBookProvider))
                : works.isEmpty && late.isEmpty && done.isEmpty
                    ? CourseNone(book.hasValue ? l10n.courseWorksEmpty : '')
                    : CourseGroup(
                        rest: past,
                        more: _allDone || past.isEmpty
                            ? null
                            : _all(l10n.courseDone(past.length), () => setState(() => _allDone = true)),
                        children: [
                          for (final w in works)
                            HomeworkRow(
                              key: ValueKey(w.id),
                              data: w.data,
                              onOpen: () => unawaited(w.open(context)),
                              builder: (item) => CourseDueRow(
                                item: item,
                                title: item.text('title', w.title),
                                due: w.due,
                                onTap: () => unawaited(w.open(context)),
                              ),
                            ),
                          for (final w in late) ObeLateRow(key: ValueKey(w.id), work: w),
                          for (final d in done)
                            if (!d.past) d.row,
                        ],
                      ),
          ),
          RucMaybe(
            child: todos.isEmpty
                ? null
                : _section(
                    l10n.todosTitle,
                    CourseGroup(children: [
                      for (final t in todos)
                        PluginWrap.item(
                          key: ValueKey(t.id),
                          point: todoItem,
                          rowInset: Gap.l,
                          data: t,
                          onOpen: () => unawaited(TodoSheet.open(context, t)),
                          builder: (context, item) => CourseDueRow(
                            item: item,
                            title: item.text('title', t.title),
                            due: t.due,
                            onTap: () => unawaited(TodoSheet.open(context, t)),
                          ),
                        ),
                    ]),
                  ),
          ),
          RucMaybe(
            child: docs.isEmpty
                ? null
                : _section(
                    l10n.courseDocs,
                    CourseGroup(
                      rest: [for (final d in docs.skip(_mailsShown)) _doc(d)],
                      more: _allDocs || docs.length <= _mailsShown
                          ? null
                          : _all(l10n.courseShowAllDocs(docs.length), () => setState(() => _allDocs = true)),
                      children: [for (final d in docs.take(_mailsShown)) _doc(d)],
                    ),
                  ),
          ),
          // 邮件要联网，晚到时展开，不把上面的挤一下。
          RucMaybe(
            child: mails.isNotEmpty || mailsFailed || (found.value?.failed.isNotEmpty ?? false)
                ? _mails(l10n, now, found, mails)
                : null,
          ),
          const SizedBox(height: Gap.xl),
        ],
      ),
    );
  }

  /// 课表里的课与平台上的课合成的一门，见 [obeMatchedProvider]。
  bool _same(MyCourse other) => other.ids.any(_course.ids.contains);

  static String _time(L10n l10n, DateTime at, DateTime now) =>
      l10n.agendaDayTime(formatDate(l10n, at, now: now), clockText(at));

  static Widget _all(String text, VoidCallback onTap) => CourseMoreRow(text: text, onTap: onTap);

  static Widget _section(String label, Widget group) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [RucSectionLabel(text: label), group],
      );

  static Widget _doc(CoursewareProps d) =>
      ObeFileRow(key: ValueKey('${d.file.path}-${d.file.id}'), file: d.file, courseware: d);

  Widget _mails(L10n l10n, DateTime now, AsyncValue<MailFound> found, List<MailSummary> mails) {
    void retry() => ref.invalidate(courseMailsProvider);
    Widget row(MailSummary m) => CourseRow(
          key: ValueKey(m.key),
          title: m.subject.isEmpty ? l10n.mailNoSubject : m.subject,
          meta: l10n.courseMailMeta(m.from.label, formatDate(l10n, m.date, now: now)),
          onTap: () => unawaited(MailPage.open(context, m)),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RucSectionLabel(text: l10n.courseMails),
        if (found.hasError && !found.isLoading)
          RucFailure(error: found.error!, onRetry: retry)
        else
          for (final account in found.value?.failed.keys ?? const <MailAccount>[])
            Padding(
              padding: const EdgeInsets.only(left: pageInset + Gap.xs, right: pageInset - Gap.s),
              child: Row(
                children: [
                  Expanded(
                    child: Text(l10n.courseMailsFailed(mailAccountName(l10n, account)), style: context.type.rowMeta),
                  ),
                  RucTextButton(label: l10n.actionRetry, onPressed: retry),
                ],
              ),
            ),
        if (mails.isNotEmpty)
          CourseGroup(
            rest: [for (final m in mails.skip(_mailsShown)) row(m)],
            more: _allMails || mails.length <= _mailsShown
                ? null
                : _all(l10n.courseShowAll(mails.length), () => setState(() => _allMails = true)),
            children: [for (final m in mails.take(_mailsShown)) row(m)],
          ),
      ],
    );
  }
}
