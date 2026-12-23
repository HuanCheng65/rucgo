// OBE 的账号存取与作业怎么进待办页。
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agenda/book.dart';
import 'package:rucgo/courses/obe_book.dart';
import 'package:rucgo/courses/obe_match.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/assistant_config.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/my_courses.dart';
import 'package:rucgo/state/obe.dart';
import 'package:rucgo/state/obe_book.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/obe/obe.dart';
import 'package:rucgo/systems/portal/identity.dart';

import '../voice/fake_voice.dart' show MemorySecrets;

class _Client implements ObeClient {
  ObeSignIn answer = ObeSignIn.done;

  @override
  Future<ObeSignIn> signIn(String number, String password) async => answer;
  @override
  Future<void> forget() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late MemorySecrets secrets;
  late _Client client;

  ProviderContainer open(String code) => ProviderContainer.test(retry: (_, _) => null, overrides: [
        secretStoreProvider.overrideWithValue(secrets),
        obeClientProvider.overrideWithValue(client),
        accountProvider.overrideWith((ref) async => Account(identities: const [], currentCode: code)),
        obeContentProvider.overrideWith((ref) async => const []),
      ]);

  setUp(() {
    secrets = MemorySecrets();
    client = _Client();
  });

  test('账号按身份分开存；没登录成功不存；不记住密码就不存密码', () async {
    final one = open('2026000001');
    final notifier = one.read(obeAccountProvider.notifier);
    client.answer = ObeSignIn.rejected;
    await notifier.signIn('a', 'wrong', remember: true);
    expect(secrets.values[obeAccountsKey], isNull);
    client.answer = ObeSignIn.done;
    await notifier.signIn('a', 'right', remember: true);

    final two = open('2026000002');
    expect(await two.read(obeAccountProvider.future), isNull);
    await two.read(obeAccountProvider.notifier).signIn('b', 'secret', remember: false);
    expect(jsonDecode(secrets.values[obeAccountsKey]!), {
      '2026000001': {'number': 'a', 'password': 'right'},
      '2026000002': {'number': 'b'},
    });

    await notifier.expire((await one.read(obeAccountProvider.future))!);
    expect((await open('2026000001').read(obeAccountProvider.future))!.expired, isTrue);
    await notifier.signOut();
    expect(await open('2026000001').read(obeAccountProvider.future), isNull);
    expect((await open('2026000002').read(obeAccountProvider.future))!.number, 'b');
    await forgetObeAccounts(secrets);
    expect(await open('2026000002').read(obeAccountProvider.future), isNull);
  });

  group('待办', () {
    final now = DateTime.now();
    ObeHomework work(String id, int days, {bool finished = false}) =>
        ObeHomework(id: id, title: id, text: '', due: now.add(Duration(days: days)), finished: finished);
    late MemoryObeStore store;

    Future<ProviderContainer> show(List<ObeHomework> works, {ObeBook book = const ObeBook()}) async {
      store = MemoryObeStore(book);
      final container = ProviderContainer.test(overrides: [
        obeStoreProvider.overrideWithValue(store),
        todoSourcesProvider.overrideWithValue([obeTodoSource]),
        myCoursesProvider.overrideWith((ref) async => const []),
        storedTermProvider.overrideWith((ref) async => null),
        accountProvider.overrideWith((ref) => throw StateError('没网')),
        obeContentProvider.overrideWith(
            (ref) async => [ObeCourseContent(course: const ObeCourse(id: 'x', name: 'DBMS'), homeworks: works)]),
      ]);
      container.listen(_source(container).todos, (_, _) {});
      await container.read(obeContentProvider.future);
      await pumpEventQueue();
      return container;
    }

    List<AgendaTodo> todos(ProviderContainer c) => c.read(_source(c).todos).requireValue;
    List<String> stored(ProviderContainer c) => [for (final t in c.read(_source(c).stored!).requireValue) t.title];

    test('没交的进待办，点开是那项作业；第一次取到之前就截止的不进', () async {
      final c = await show([work('要交', 2), work('交了', 2, finished: true), work('过了', -2)]);
      final todo = todos(c).single;
      expect((todo.id, todo.open, todo.openId, todo.about.single.title), ('obe:x-要交', 'obe', 'x-要交', 'DBMS'));
      expect(todo.can, {AgendaCan.complete, AgendaCan.hide});
      expect(todo.lapsed, isFalse);
      // 存了一份给提醒用。
      expect(stored(c), ['要交']);
      expect(ObeBook.fromJson(jsonDecode(jsonEncode(store.book.toJson()))).toJson(), store.book.toJson());
    });

    test('接上以后才截止的留着，排在最后', () async {
      final c = await show([work('过了', -2), work('更早', -9), work('要交', 2)],
          book: ObeBook(since: {'x': now.subtract(const Duration(days: 5))}));
      expect([for (final t in todos(c)) (t.title, t.lapsed)], [('过了', true), ('要交', false)]);
      c.listen(agendaTodosProvider, (_, _) {});
      await pumpEventQueue();
      expect([for (final t in c.read(agendaTodosProvider).open) t.title], ['要交', '过了']);
    });

    test('标为已交：归到已完成，不再提醒，能撤销', () async {
      final c = await show([work('要交', 2)]);
      final change = c.read(agendaChangeProvider);
      final result = await change([const CompleteTodo('obe:x-要交')]);
      await pumpEventQueue();
      expect(todos(c).single.done, isTrue);
      expect(stored(c), isEmpty);
      expect(store.book.marked.keys, ['x-要交']);
      await change(result.undo);
      await pumpEventQueue();
      expect(todos(c).single.done, isFalse);
      expect(stored(c), ['要交']);
    });

    test('标过的，平台后来也标了已提交，以平台为准', () async {
      final c = await show([work('要交', 2, finished: true)], book: ObeBook(marked: {'x-要交': now}));
      expect(todos(c), isEmpty);
    });
  });
}

TodoSource _source(ProviderContainer c) => c.read(todoSourcesProvider).firstWhere((s) => s.id == AgendaSource.obe);
