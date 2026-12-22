// OBE 的账号存取与作业怎么进待办页。
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/courses/obe_match.dart';
import 'package:rucgo/state/agenda.dart';
import 'package:rucgo/state/assistant_config.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/my_courses.dart';
import 'package:rucgo/state/obe.dart';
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

  test('没交、没过截止的进待办，点开是那项作业', () async {
    final now = DateTime.now();
    final container = ProviderContainer.test(overrides: [
      myCoursesProvider.overrideWith((ref) async => const []),
      storedTermProvider.overrideWith((ref) async => null),
      obeContentProvider.overrideWith((ref) async => [
            ObeCourseContent(course: const ObeCourse(id: 'x', name: 'DBMS'), homeworks: [
              ObeHomework(id: '1', title: '要交', text: '', due: now.add(const Duration(days: 2)), finished: false),
              ObeHomework(id: '2', title: '交了', text: '', due: now.add(const Duration(days: 2)), finished: true),
              ObeHomework(id: '3', title: '过了', text: '', due: now.subtract(const Duration(days: 2)), finished: false),
            ]),
          ]),
    ]);
    final source = container.read(todoSourcesProvider).firstWhere((s) => s.id == AgendaSource.obe);
    final todos = container.listen(source.todos, (_, _) {});
    await container.read(obeContentProvider.future);
    await container.pump();
    final todo = todos.read().requireValue.single;
    expect((todo.id, todo.title, todo.open, todo.openId, todo.about.single.title), ('obe:1', '要交', 'obe', '1', 'DBMS'));
    expect(todo.can, {AgendaCan.hide});
  });
}
