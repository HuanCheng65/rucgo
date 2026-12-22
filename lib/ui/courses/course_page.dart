import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../courses/my_course.dart';
import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/page.dart';
import '../../design/tokens.dart';
import '../../handin/handin.dart';
import '../../l10n/l10n.dart';
import '../../mail/mail_account.dart';
import '../../mail/mail_client.dart';
import '../../mail/mail_desk.dart' show MailFound;
import '../../state/agenda.dart';
import '../../state/handin.dart';
import '../../state/my_courses.dart';
import '../agenda/agenda_format.dart';
import '../agenda/todo_sheet.dart';
import '../failure.dart';
import '../format.dart';
import '../handin/handin_page.dart';
import '../intake/add_sheet.dart';
import '../mail/mail_labels.dart';
import '../mail/mail_page.dart';
import 'course_rows.dart';
import 'my_courses_page.dart' show openHandins;

/// 一门课：作业、待办、交过的、邮件。除了作业，没有的那几组不出现。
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

  MyCourse get _course => widget.course;

  /// 关联到这门课或它的考试的待办。作业在上面单列，这里不重复。
  List<AgendaTodo> _todos() {
    final ahead = ref.watch(agendaAheadProvider).value ?? const <AgendaEvent>[];
    final open = [for (final t in ref.watch(agendaTodosProvider).open) if (t.source != AgendaSource.handin) t];
    final about = {for (final id in _course.ids) for (final t in todosAbout(id, open, ahead)) t.id};
    return [for (final t in open) if (about.contains(t.id)) t];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final now = DateTime.now();
    final book = ref.watch(handinBookProvider);
    final handins = [for (final h in book.value?.handins.values ?? const <Handin>[]) if (_course.owns(h.course)) h];
    final open = openHandins(handins);
    final sent = [for (final h in handins) if (h.done) h]
      ..sort((a, b) => b.records.last.at.compareTo(a.records.last.at));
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
          if (book.hasError)
            RucFailure(error: book.error!, onRetry: () => ref.invalidate(handinBookProvider))
          else if (open.isEmpty)
            CourseNone(book.hasValue ? l10n.courseWorksEmpty : '')
          else
            CourseGroup(children: [
              for (final h in open)
                CourseDueRow(
                  key: ValueKey(h.id),
                  title: h.title,
                  due: h.due,
                  onTap: () => unawaited(HandinPage.open(context, h.id)),
                ),
            ]),
          if (todos.isNotEmpty) ...[
            RucSectionLabel(text: l10n.todosTitle),
            CourseGroup(children: [
              for (final t in todos)
                CourseDueRow(
                  key: ValueKey(t.id),
                  title: t.title,
                  due: t.due,
                  onTap: () => unawaited(TodoSheet.open(context, t)),
                ),
            ]),
          ],
          if (sent.isNotEmpty) ...[
            RucSectionLabel(text: l10n.courseSent),
            CourseGroup(children: [
              for (final h in sent)
                CourseFileRow(
                  key: ValueKey(h.id),
                  file: h.records.last.files.firstOrNull?.name ?? '',
                  title: h.title,
                  meta: l10n.agendaDayTime(
                      formatDate(l10n, h.records.last.at, now: now), clockText(h.records.last.at)),
                  onTap: () => unawaited(HandinPage.open(context, h.id)),
                ),
            ]),
          ],
          // 邮件要联网，晚到时展开，不把上面的挤一下。
          RucExpand(
            open: mails.isNotEmpty || mailsFailed || (found.value?.failed.isNotEmpty ?? false),
            builder: (_) => _mails(l10n, now, found, mails),
          ),
          const SizedBox(height: Gap.xl),
        ],
      ),
    );
  }

  Widget _mails(L10n l10n, DateTime now, AsyncValue<MailFound> found, List<MailSummary> mails) {
    void retry() => ref.invalidate(courseMailsProvider);
    final shown = _allMails ? mails : mails.take(_mailsShown);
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
          CourseGroup(children: [
            for (final m in shown)
              CourseRow(
                key: ValueKey(m.key),
                title: m.subject.isEmpty ? l10n.mailNoSubject : m.subject,
                meta: l10n.courseMailMeta(m.from.label, formatDate(l10n, m.date, now: now)),
                onTap: () => unawaited(MailPage.open(context, m)),
              ),
            if (shown.length < mails.length)
              InkWell(
                key: const ValueKey('all'),
                onTap: () => setState(() => _allMails = true),
                child: SizedBox(
                  height: 48,
                  child: Center(child: Text(l10n.courseShowAll(mails.length), style: context.type.label)),
                ),
              ),
          ]),
      ],
    );
  }
}
