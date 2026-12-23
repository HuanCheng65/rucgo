// 后台查 OBE：什么算新的、怎么通知、查不了时不打扰。
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:rucgo/auth/topology.dart' show webvpnSystem;
import 'package:rucgo/background/refresh.dart';
import 'package:rucgo/courses/obe_book.dart';
import 'package:rucgo/courses/obe_match.dart';
import 'package:rucgo/events/event_log.dart';
import 'package:rucgo/events/event_observer.dart';
import 'package:rucgo/net/http_client.dart' show SecondFactorRequired;
import 'package:rucgo/net/webvpn.dart';
import 'package:rucgo/reminders/reminder_plan.dart';
import 'package:rucgo/reminders/reminder_scheduler.dart';
import 'package:rucgo/reminders/reminder_settings.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/my_courses.dart';
import 'package:rucgo/state/obe.dart';
import 'package:rucgo/state/obe_book.dart';
import 'package:rucgo/state/obe_news.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/obe/obe.dart';

import '../support/reminders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeDateFormatting);

  final today = DateTime.now();
  DateTime due(int days) => DateTime(today.year, today.month, today.day + days, 22);
  ObeHomework work(String id, int days, {bool finished = false}) =>
      ObeHomework(id: id, title: '实验$id', text: '', due: due(days), finished: finished);
  ObeFile file(String id) => ObeFile(id: id, name: '$id.pdf', path: '/d');

  late FakeNotifications port;
  late MemoryPrefs prefs;
  late MemoryObeStore store;
  late List<ObeHomework> works;
  late List<ObeFile> files;
  late int fetched;
  Object? failure;
  ObeAccount? account;

  setUp(() {
    port = FakeNotifications();
    prefs = MemoryPrefs();
    store = MemoryObeStore();
    works = [work('1', 5), work('2', -5)];
    files = [file('a')];
    fetched = 0;
    failure = null;
    account = const ObeAccount(number: '1', password: 'x');
  });

  /// 每一遍后台都是新的容器。
  ProviderContainer open({List<ProviderObserver> observers = const []}) =>
      ProviderContainer.test(retry: (_, _) => null, observers: observers, overrides: [
        preferencesProvider.overrideWithValue(prefs),
        reminderSchedulerProvider.overrideWithValue(
            ReminderScheduler(port: port, settings: ReminderSettings(prefs), locale: () => const Locale('zh'))),
        obeStoreProvider.overrideWithValue(store),
        obeAccountProvider.overrideWithBuild((ref, _) async => account),
        myCoursesProvider.overrideWith((ref) async => const []),
        storedTermProvider.overrideWith((ref) async => null),
        obeContentProvider.overrideWith((ref) async {
          fetched++;
          if (failure case final failure?) throw failure;
          return [
            ObeCourseContent(course: const ObeCourse(id: 'x', name: '网络与通信'), homeworks: works, documents: files),
          ];
        }),
      ]);
  Future<void> run() => watchObe(open());

  test('第一次只记下现在的样子；以后有新的才通知，只通知一次，点开是那项作业', () async {
    await run();
    expect(port.shown, isEmpty);
    works = [...works, work('3', 9), work('4', -1), work('5', 3, finished: true)];
    await run();
    final shown = port.shown.single;
    expect(shown.title, '网络与通信有新作业');
    expect(shown.body, allOf(startsWith('实验3，'), endsWith(' 22:00 截止')));
    expect((ReminderTarget.decode(shown.target.encode()) as OpenCourses).homework, 'x-3');
    // 提醒要用的那份也更新了。
    expect([for (final u in store.book.upcoming) u.title], containsAll(['实验1', '实验3']));
    await run();
    expect(port.shown, hasLength(1));
  });

  test('新作业、改了的截止、新课件记成事件；第一次见到这门课只当起点', () async {
    final tmp = Directory.systemTemp.createTempSync('events');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final log = EventLog(() async => tmp);
    final arrived = <String>[];
    Future<void> pass() async {
      final writing = <Future<void>>[];
      await watchObe(open(observers: [
        EventObserver(log, arrived: (_, kinds) async => arrived.addAll(kinds), track: writing.add),
      ]));
      await Future.wait(writing);
    }

    await pass();
    expect(arrived, isEmpty);
    works = [work('1', 8), work('2', -5), work('3', 9)];
    files = [...files, file('b')];
    await pass();
    await pass();
    expect(arrived, ['homework', 'courseware']);
    String at(int days) => due(days).toIso8601String().split('.').first;
    expect([
      for (final e in (await log.after(EventKinds.homework, 0)).events) e.data,
    ], [
      {'homeworkId': 'obe:x-1', 'title': '实验1', 'course': '网络与通信', 'courseId': null, 'due': at(8), 'was': at(5)},
      {'homeworkId': 'obe:x-3', 'title': '实验3', 'course': '网络与通信', 'courseId': null, 'due': at(9), 'was': null},
    ]);
    expect((await log.after(EventKinds.courseware, 0)).events.single.data,
        {'fileId': 'x-b', 'name': 'b.pdf', 'course': '网络与通信', 'courseId': null});
  });

  test('截止改了说一声；标为已交的不说', () async {
    works = [work('1', 5), work('6', 6)];
    await run();
    await store.write(store.book.mark('x-6', today));
    works = [work('1', 8), work('6', 9)];
    await run();
    expect(port.shown.single.title, '网络与通信的作业改了截止时间');
    expect(port.shown.single.body, startsWith('实验1，'));
  });

  test('新课件默认不通知，关着时也不攒着；开了以后只说后来的', () async {
    await run();
    files = [file('b'), ...files];
    await run();
    expect(port.shown, isEmpty);
    await prefs.setBool(ReminderKeys.on(ReminderKind.courseware), true);
    await run();
    expect(port.shown, isEmpty);
    files = [file('d'), file('c'), ...files];
    await run();
    expect((port.shown.single.title, port.shown.single.body), ('网络与通信有新课件', 'd.pdf、c.pdf'));
  });

  test('没有通知权限时不算说过，有了权限再说', () async {
    await run();
    works = [...works, work('3', 9)];
    port.allowed = false;
    await run();
    expect(port.shown, isEmpty);
    port.allowed = true;
    await run();
    expect(port.shown, hasLength(1));
  });

  test('没登录、要重新登录的不去取；要二次验证、取不到时不打扰，原来的都留着', () async {
    await run();
    final before = jsonEncode(store.book.toJson());
    for (final a in [null, account!.expire()]) {
      account = a;
      await run();
    }
    expect(fetched, 1);
    account = const ObeAccount(number: '1', password: 'x');
    for (final f in [
      SecondFactorRequired(webvpnSystem, WebVpn.signIn, WebVpn.signIn),
      const ObeSignInRequired(),
      const FormatException('页面变了'),
    ]) {
      failure = f;
      await run();
    }
    expect(port.shown, isEmpty);
    expect(jsonEncode(store.book.toJson()), before);
  });

  test('在 App 里看到过的，后台不再通知', () async {
    await run();
    works = [...works, work('3', 9)];
    final app = open();
    app.listen(obeSeenProvider, (_, _) {});
    await app.read(obeContentProvider.future);
    await pumpEventQueue();
    await run();
    expect(port.shown, isEmpty);
  });

  test('早先存的没有「知道了的」，照样读得出', () {
    final json = const ObeBook().toJson()..remove('told');
    expect(ObeBook.fromJson(jsonDecode(jsonEncode(json))).told, isEmpty);
  });
}
