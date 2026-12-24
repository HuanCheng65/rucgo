/// 「我的课程」的数据：本学期有哪些课，各门课的邮件。作业与待办各有自己的 provider。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../courses/my_course.dart';
import '../mail/mail_account.dart';
import '../mail/mail_client.dart';
import '../mail/mail_desk.dart' show MailDesk, MailFound;
import '../systems/graduate/timetable.dart';
import '../systems/portal/identity.dart';
import 'dependencies.dart';
import 'identity.dart';
import 'mail.dart';
import 'plugged.dart';
import 'portal.dart';
import 'sources.dart';

/// 本学期的课表：本机存着就用存着的，没开过课表页就取一次。
final _termProvider = FutureProvider.autoDispose<Timetable>((ref) async {
  ref.watch(signInEpochProvider);
  final stored = await ref.watch(storedTermProvider.future);
  if (stored != null) return stored.timetable;
  final level = (await ref.watch(accountProvider.future)).current.level;
  return (await fetchCurrentTimetable(ref, undergraduate: level == StudyLevel.undergraduate)).timetable;
}, name: 'myCoursesTerm');

/// 本学期的课，按课表的次序。
final myCoursesProvider = FutureProvider.autoDispose<List<MyCourse>>(
    (ref) async => coursesOf(await ref.watch(_termProvider.future)),
    name: 'myCourses');

/// 下拉刷新：重取课表，存下来的跟着换掉。
Future<void> refreshMyCourses(ProviderContainer container) async {
  final level = (await container.read(accountProvider.future)).current.level;
  await container.read(timetablesProvider(level == StudyLevel.undergraduate)).current();
  container
    ..invalidate(storedTermProvider)
    ..invalidate(scheduleCoursesProvider)
    ..invalidate(_termProvider);
}

/// 这学期以来的邮件，各门课从里面挑自己的，见 [mailsAbout]。没接邮箱是空的。
///
/// 走 [MailDesk]，设置里不给看的文件夹、发件人与时间范围同样不出现。
final courseMailsProvider = FutureProvider.autoDispose<MailFound>((ref) => ref.source(Sources.courseMails, () async {
      final accounts = await ref.watch(mailAccountsProvider.future);
      if (accounts.isEmpty) return (mails: const <MailSummary>[], failed: const <MailAccount, MailFailure>{});
      final monday = (await ref.watch(_termProvider.future)).firstMonday;
      return ref.watch(mailDeskProvider).search(since: monday, limit: 1000);
    }), name: Sources.courseMails.name);
