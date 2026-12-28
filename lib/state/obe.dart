/// 课程平台 OBE：账号，各门课的作业与课件，以及它们在待办里的样子。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' show log;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderException;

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
import 'snapshots.dart';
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
    final String? number;
    try {
      number = await ref.watch(obeAccountProvider.selectAsync((a) => a?.number));
    } on ProviderException catch (e, stack) {
      // selectAsync 把原来的错误包了一层，界面就认不出是没登录、没网。
      Error.throwWithStackTrace(e.exception, stack);
    }
    if (number == null) return const [];
    final client = ref.watch(obeClientProvider);
    final store = ref.read(snapshotStoreProvider);
    final now = ref.read(sourceClockProvider)();
    // 教学班号以开课那年打头。往期的课只多不少，不必逐门去取。
    final year = DateTime(now.year, now.month - 8).year;
    final courses = [
      for (final course in await client.courses())
        if ((int.tryParse(course.id.substring(0, course.id.length.clamp(0, 4))) ?? year) >= year) course,
    ];
    final kept = store == null ? null : await readSnapshot(store, _outlinesKey, _outlinesCodec);
    final outlines = {...?kept?.value};
    final turns = _Turns(_atOnce);
    final contents = await Future.wait([
      for (final course in courses) _content(client, course, turns, outlines, now),
    ]);
    if (store != null) {
      final current = {for (final c in courses) c.id: ?outlines[c.id]};
      await writeSnapshot(store, _outlinesKey, _outlinesCodec, current, now);
    }
    return contents;
  }),
  name: Sources.obe.name,
  // 要重新登录、被拒，自己重试没有用。
  retry: (_, _) => null,
);

/// 同时最多向平台发几个请求。
const _atOnce = 4;

/// 排队：同时只跑 [_free] 个。有一个失败了，还没轮到的就不再发，这一遍反正要重来。
class _Turns {
  _Turns(this._free);

  int _free;
  final _waiting = Queue<Completer<void>>();
  Object? _failure;

  Future<T> run<T>(Future<T> Function() job) async {
    if (_free > 0) {
      _free--;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future;
    }
    try {
      if (_failure case final failure?) throw failure;
      return await job();
    } on Object catch (error) {
      _failure ??= error;
      rethrow;
    } finally {
      _waiting.isEmpty ? _free++ : _waiting.removeFirst().complete();
    }
  }
}

/// 存着的各门课的大纲，教学班号对大纲与取到的时候。大纲一学期基本不变，隔几天再取；
/// 老师还没填的，隔一天再看。
typedef _KeptOutline = ({ObeOutline outline, DateTime at});

const _outlinesKey = 'obeOutlines';

final _outlinesCodec = SnapshotCodec<Map<String, _KeptOutline>>(
  encode: (all) => {
    for (final MapEntry(:key, value: (:outline, :at)) in all.entries)
      key: {'course': outline.course, 'teacher': outline.teacher, 'at': at.toIso8601String()},
  },
  decode: (json) => {
    for (final MapEntry(:key, :value) in (json as Map<String, dynamic>).entries)
      key: (
        outline: (course: (value as Map)['course'] as String, teacher: value['teacher'] as String),
        at: DateTime.parse(value['at'] as String),
      ),
  },
);

Duration _outlineAge(ObeOutline outline) =>
    outline.course.isEmpty && outline.teacher.isEmpty ? const Duration(days: 1) : const Duration(days: 7);

Future<ObeCourseContent> _content(
  ObeClient client,
  ObeCourse course,
  _Turns turns,
  Map<String, _KeptOutline> outlines,
  DateTime now,
) async {
  final homeworks = turns.run(() => client.homeworks(course.id));
  final documents = turns.run(() => client.documents(course.id));
  // 大纲只用来对课表，取不到时用存着的，没有就按名字对，不连累作业与课件。
  Future<ObeOutline> freshOutline() async {
    final kept = outlines[course.id];
    if (kept != null && now.difference(kept.at) < _outlineAge(kept.outline)) return kept.outline;
    return turns.run(() async {
      try {
        final outline = await client.outline(course.id);
        outlines[course.id] = (outline: outline, at: now);
        return outline;
      } on Object catch (error, stack) {
        log('${course.name}的大纲没取到', name: 'obe', error: error, stackTrace: stack);
        return kept?.outline ?? (course: '', teacher: '');
      }
    });
  }

  final outline = freshOutline()..ignore();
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
  name: (l10n) => l10n.agendaNameHomework,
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
