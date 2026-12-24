/// 课程平台 OBE：账号，各门课的作业与课件，以及它们在待办里的样子。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' show log;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agenda/agenda.dart';
import '../courses/my_course.dart';
import '../courses/obe_match.dart';
import '../systems/obe/obe.dart';
import 'agenda.dart' show TodoSource;
import 'assistant_config.dart' show SecretStore, secretStoreProvider;
import 'dependencies.dart';
import 'identity.dart' show accountProvider;
import 'my_courses.dart';
import 'obe_book.dart';
import 'portal.dart' show storedTermProvider;
import 'sources.dart';

/// 安全存储里的键。值是 JSON：学号对账号。同一个人的本科、研究生身份各有各的 OBE 账号，
/// 换身份时各用各的。
const obeAccountsKey = 'obe.accounts';

/// 现在这个身份的 OBE 账号，没登录过是 null。
final obeAccountProvider = AsyncNotifierProvider<ObeAccountNotifier, ObeAccount?>(ObeAccountNotifier.new, name: 'obeAccount');

class ObeAccountNotifier extends AsyncNotifier<ObeAccount?> {
  late String _identity;

  @override
  Future<ObeAccount?> build() async {
    _identity = (await ref.watch(accountProvider.future)).currentCode;
    return switch ((await _read())[_identity]) {
      final Map<String, dynamic> json => ObeAccount.fromJson(json),
      _ => null,
    };
  }

  Future<Map<String, dynamic>> _read() async {
    final text = await ref.read(secretStoreProvider).read(obeAccountsKey);
    return text == null || text.isEmpty ? {} : jsonDecode(text) as Map<String, dynamic>;
  }

  Future<void> _save(ObeAccount? account) async {
    final all = await _read();
    account == null ? all.remove(_identity) : all[_identity] = account.toJson();
    await ref.read(secretStoreProvider).write(obeAccountsKey, all.isEmpty ? null : jsonEncode(all));
    state = AsyncData(account);
  }

  /// 登录一次。成功才存下来；[remember] 为假时不存密码。
  Future<ObeSignIn> signIn(String number, String password, {required bool remember}) async {
    await future;
    final result = await ref.read(obeClientProvider).signIn(number, password);
    if (result == ObeSignIn.done) {
      await _save(ObeAccount(number: number, password: remember ? password : null));
      ref.read(_signInsProvider.notifier).bump();
    }
    return result;
  }

  Future<void> expire(ObeAccount account) async {
    if (state.value?.number == account.number) await _save(account.expire());
  }

  Future<void> signOut() async {
    await ref.read(obeClientProvider).forget();
    await _save(null);
    // 不再替这个账号提醒。标过的留着，再登录还认。
    await ref
        .read(obeBookProvider.notifier)
        .edit((book) => book.seen(const [], const [], DateTime.now()))
        .onError((error, stack) => log('没清掉排提醒的作业', name: 'obe', error: error, stackTrace: stack));
    ref.read(_signInsProvider.notifier).bump();
  }
}

/// 登录、退出 OBE 几次了。同一个学号重新登录以后，内容靠它重取：账号不能反过来去作废依赖它的内容。
final _signInsProvider = NotifierProvider<_SignIns, int>(_SignIns.new, name: 'obeSignIns');

class _SignIns extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state++;
}

/// 退出 RUCGo 时删掉各个身份的账号。
Future<void> forgetObeAccounts(SecretStore secrets) => secrets.write(obeAccountsKey, null);

final obeClientProvider = Provider<ObeClient>(
  (ref) => ObeClient(
    ref.watch(sessionManagerProvider).http,
    account: () => ref.read(obeAccountProvider.future),
    onExpired: (account) => ref.read(obeAccountProvider.notifier).expire(account),
  ),
  name: 'obeClient',
);

/// 平台上各门课的内容。没登录是空的；要重新登录时抛 [ObeSignInRequired]。
final obeContentProvider = FutureProvider.autoDispose<List<ObeCourseContent>>(
  (ref) => ref.source(Sources.obe, () async {
    ref.watch(signInEpochProvider);
    ref.watch(_signInsProvider);
    final number = await ref.watch(obeAccountProvider.selectAsync((a) => a?.number));
    if (number == null) return const [];
    final client = ref.watch(obeClientProvider);
    final now = ref.read(sourceClockProvider)();
    // 教学班号以开课那年打头。往期的课只多不少，不必逐门去取。
    final year = DateTime(now.year, now.month - 8).year;
    return Future.wait([
      for (final course in await client.courses())
        if ((int.tryParse(course.id.substring(0, course.id.length.clamp(0, 4))) ?? year) >= year) _content(client, course),
    ]);
  }),
  name: Sources.obe.name,
  // 要重新登录、被拒，自己重试没有用。
  retry: (_, _) => null,
);

Future<ObeCourseContent> _content(ObeClient client, ObeCourse course) async {
  final homeworks = client.homeworks(course.id), documents = client.documents(course.id);
  // 大纲只用来对课表，取不到时按名字对，不连累作业与课件。
  final outline = client.outline(course.id).onError((error, stack) {
    log('${course.name}的大纲没取到', name: 'obe', error: error, stackTrace: stack);
    return (course: '', teacher: '');
  });
  // 不用 `(…).wait`：它把错误包成一层，界面就认不出要登录、没网这几种。
  await Future.wait([homeworks, documents]);
  return ObeCourseContent(
      course: course, homeworks: await homeworks, documents: await documents, outline: await outline);
}

/// 归到各门课名下以后的平台内容。课表还没取到时先按平台上的名字列，不等它。
///
/// 待办页也读它：平台上没有东西时不碰课表，免得为没有 OBE 的人多取一次。
final obeMatchedProvider = Provider.autoDispose<AsyncValue<List<ObeMatched>>>((ref) {
  final contents = ref.watch(obeContentProvider);
  if (contents.value?.isEmpty ?? true) return contents.whenData((_) => const []);
  // 本机存着课表就用存着的，没存过才去取。
  final stored = ref.watch(storedTermProvider);
  final timetable = stored.value?.timetable;
  final courses = timetable != null
      ? coursesOf(timetable)
      : stored.isLoading
          ? const <MyCourse>[]
          : ref.watch(myCoursesProvider).value ?? const <MyCourse>[];
  final now = ref.read(sourceClockProvider)();
  final monday = timetable?.firstMonday;
  // 开学前两周就可能布置东西。没有校历时往前看五个月。
  final since = monday == null ? DateTime(now.year, now.month - 5, now.day) : monday.subtract(const Duration(days: 14));
  return contents.whenData((contents) => matchObe(contents, courses, since: since));
}, name: 'obeMatched');

/// 一项作业和它属于哪门课。
class ObeWork {
  const ObeWork({required this.course, required this.obeCourse, required this.homework, this.markedAt});

  final MyCourse course;

  /// 平台的教学班号。
  final String obeCourse;
  final ObeHomework homework;

  /// 用户什么时候标为已交的，没标过是 null。
  final DateTime? markedAt;

  String get id => '$obeCourse-${homework.id}';

  /// 平台标了已提交。
  bool get finished => homework.finished ?? false;

  /// 平台没标，用户自己标了：小组作业由组员交，平台上看不出来。
  bool get marked => !finished && markedAt != null;
  bool get done => finished || marked;
  bool past(DateTime now) => homework.due != null && !homework.due!.isAfter(now);
  bool overdue(DateTime now) => !done && past(now);
  bool open(DateTime now) => !done && !past(now);
  TodoDue? get due => homework.due == null ? null : TodoDue.at(homework.due!);
}

final obeWorksProvider = Provider.autoDispose<AsyncValue<List<ObeWork>>>((ref) {
  final book = ref.watch(obeBookProvider);
  // 标过的读出来之前不列，免得标过的闪一下。读坏了照常列，标的时候会说存不下去。
  if (!book.hasValue && !book.hasError) return const AsyncLoading();
  final marked = book.value?.marked ?? const {};
  final matched = ref.watch(obeMatchedProvider);
  final works = matched.whenData((matched) => [
        for (final (:course, :content) in matched)
          for (final h in content.homeworks)
            ObeWork(
              course: course,
              obeCourse: content.course.id,
              homework: h,
              markedAt: marked['${content.course.id}-${h.id}'],
            ),
      ]);
  if (matched case AsyncData(:final value, isLoading: false) when value.isNotEmpty) {
    final now = DateTime.now();
    final courses = [for (final m in value) m.content.course.id];
    final upcoming = [
      for (final w in works.requireValue)
        if (!w.finished && w.homework.due != null && !w.past(now))
          (id: w.id, title: w.homework.title, course: w.course.link, due: w.homework.due!),
    ];
    scheduleMicrotask(() {
      if (!ref.mounted) return;
      unawaited(ref
          .read(obeBookProvider.notifier)
          .edit((book) => book.seen(courses, upcoming, now))
          .onError((error, stack) => log('取到的作业没存下来', name: 'obe', error: error, stackTrace: stack)));
    });
  }
  return works;
}, name: 'obeWorks');

/// 没交的在待办页各占一行，在平台上交了就消失，用户也可以自己标为已交。
final obeTodoSource = TodoSource(
  id: AgendaSource.obe,
  todos: _todosProvider,
  stored: _storedProvider,
  failed: (l10n) => l10n.obeTodosFailed,
  retry: (container) => container.invalidate(obeContentProvider),
  refresh: (container) async => container.invalidate(obeContentProvider),
  settle: (container, todo, {required done}) => container.read(obeBookProvider.notifier).edit(
      (book) => book.mark(todo.substring(AgendaSource.obe.length + 1), done ? DateTime.now() : null)),
);

AgendaTodo _todo(String id, String title, AgendaLink course, DateTime? due, {DateTime? doneAt, bool lapsed = false}) =>
    AgendaTodo(
      id: obeTodoId(id),
      title: title,
      source: AgendaSource.obe,
      about: [course],
      open: AgendaSource.obe,
      openId: id,
      can: const {AgendaCan.complete, AgendaCan.hide},
      due: due == null ? null : TodoDue.at(due),
      doneAt: doneAt,
      lapsed: lapsed,
    );

/// [ObeWork.id] 在待办里的编号。
String obeTodoId(String work) => '${AgendaSource.obe}:$work';

final _todosProvider = Provider.autoDispose<AsyncValue<List<AgendaTodo>>>((ref) {
  final now = DateTime.now();
  final since = ref.watch(obeBookProvider.select((b) => b.value?.since)) ?? const {};
  // 接上平台以前就截止了的只在课程页，不一下子全进来。
  bool listed(ObeWork w) =>
      !w.past(now) || (since[w.obeCourse]?.isBefore(w.homework.due!) ?? false) || w.markedAt != null;
  return ref.watch(obeWorksProvider).whenData((works) => [
        for (final w in works)
          if (!w.finished && listed(w))
            _todo(w.id, w.homework.title, w.course.link, w.homework.due, doneAt: w.markedAt, lapsed: w.overdue(now)),
      ]);
}, name: 'obeTodos');

final _storedProvider = Provider<AsyncValue<List<AgendaTodo>>>(
  (ref) => ref.watch(obeBookProvider).whenData((book) => [
        for (final u in book.upcoming)
          if (!book.marked.containsKey(u.id)) _todo(u.id, u.title, u.course, u.due),
      ]),
  name: 'obeStoredTodos',
);
