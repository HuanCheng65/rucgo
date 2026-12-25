// 课程的作业与课件：哪些算没交、按课程查、OBE 没登录或取不到时怎么说。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/agenda/agenda.dart';
import 'package:rucgo/agent/assistant_data.dart';
import 'package:rucgo/agent/chat.dart';
import 'package:rucgo/agent/results.dart';
import 'package:rucgo/agent/tool.dart';
import 'package:rucgo/agent/tools/course_work.dart';
import 'package:rucgo/agent/tools/web_fetch.dart';
import 'package:rucgo/agent/workspace.dart';
import 'package:rucgo/courses/my_course.dart';
import 'package:rucgo/courses/obe_match.dart';
import 'package:rucgo/handin/handin.dart';
import 'package:rucgo/state/assistant_config.dart' show secretStoreProvider;
import 'package:rucgo/state/course_work.dart';
import 'package:rucgo/state/identity.dart';
import 'package:rucgo/state/my_courses.dart';
import 'package:rucgo/state/obe.dart';
import 'package:rucgo/state/portal.dart';
import 'package:rucgo/systems/obe/obe.dart';
import 'package:rucgo/systems/portal/identity.dart';

import '../voice/fake_voice.dart' show MemorySecrets;
import 'fake_data.dart';

const _db = MyCourse(name: '数据库系统', ids: ['course:db']);
const _net = MyCourse(name: '网络与通信', ids: ['course:net']);

ObeWork _work(MyCourse course, String id, DateTime? due, {bool finished = false, String text = ''}) => ObeWork(
      course: course,
      obeCourse: 'c',
      homework: ObeHomework(id: id, title: '作业 $id', text: text, due: due, finished: finished),
    );

CourseWork _all({bool connected = true, Map<String, Object> failed = const {}}) => (
      connected: connected,
      courses: const [_db, _net],
      works: connected && failed.isEmpty
          ? [
              _work(_db, '1', DateTime(2026, 11, 20, 23, 59)),
              _work(_db, '2', DateTime(2026, 12, 6, 23, 59), text: '完成第三章习题'),
              _work(_db, '3', DateTime(2026, 12, 1, 23, 59), finished: true),
              _work(_net, '4', DateTime(2026, 12, 3, 12)),
            ]
          : const [],
      matched: [
        (
          course: _db,
          content: ObeCourseContent(
            course: const ObeCourse(id: 'c', name: 'DBMS 2026'),
            documents: [ObeFile(id: 'f', name: '第三章.pdf', path: '', at: DateTime(2026, 11, 28))],
          ),
        ),
      ],
      handins: [
        Handin(id: 'hd_1', title: '课程论文', need: const HandinNeed(), course: _net.link, due: TodoDue.day(DateTime(2026, 12, 2))),
      ],
      failed: failed,
    );

class _Files extends FakeData {
  bool expired = false;

  @override
  Future<void> courseFile(ObeFile file, String path) =>
      expired ? throw const ObeSignInRequired() : super.courseFile(file, path);
}

void main() {
  Future<(Map<String, dynamic>, ToolOutput)> run(FakeData data, [Map<String, Object?> raw = const {}]) async {
    final out = await const CourseWorkTool().run(args(raw), contextWith(data));
    return (jsonDecode(encodeToolResult(out.data)) as Map<String, dynamic>, out);
  }

  test('不给课程时列各门课没交、没截止的，按截止排；待办里有的带编号', () async {
    final data = FakeData()
      ..work = _all()
      ..schoolTodos = [AgendaTodo(id: obeTodoId('c-4'), title: '作业 4', source: AgendaSource.obe)];
    final (r, out) = await run(data);
    expect([for (final h in r['homework'] as List) h['title']], ['课程论文', '作业 4', '作业 2']);
    final four = (r['homework'] as List)[1] as Map;
    expect(four['status'], '未交');
    expect(four['due'], '2026-12-03（周四） 12:00');
    expect(four['id'], isNotNull);
    expect(r['view'], '<list title="作业" refs="${four['id']}"/>');
    expect(out.items.keys, [four['id']]);
    expect(out.counts[DataKind.homework], 3);
    expect(r['files'], isNull);
  });

  test('课件按编号下载到 /files，同一个只下载一次；OBE 掉线时请用户登录', () async {
    final folder = Directory.systemTemp.createTempSync('course-files-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final data = _Files()..work = _all();
    final context = ToolContext(
      data: data,
      refs: RefTable(),
      now: DateTime(2026, 12, 1, 10),
      workspace: ChatWorkspace(shell: () async => '', filesDir: folder.path),
    );
    await const CourseWorkTool().run(args({'course': '数据库'}), context);
    final fetch = WebFetchTool(directory: testDirectory);
    data.expired = true;
    await expectLater(
      fetch.run(args({'target': 'f_1'}), context),
      throwsA(isA<ToolUnavailable>().having((e) => '$e', 'message', contains('重新登录'))),
    );
    expect(folder.listSync(), isEmpty);
    data.expired = false;
    for (var i = 0; i < 2; i++) {
      final out = (await fetch.run(args({'target': 'f_1'}), context)).data! as Map;
      expect((out['id'], out['title'], out['path']), ('f_1', '第三章.pdf', '/files/第三章.pdf'));
    }
    expect(folder.listSync(), hasLength(1));
    expect(File('${folder.path}/第三章.pdf').readAsStringSync(), '课件 f');
    final topic = fetch.topic(args({'target': 'f_1'}), context) as CampusReadTopic;
    expect((topic.title, topic.download), ('第三章.pdf', true));
  });

  test('给课程时连已交、已截止的一起列，带要求与课件；课名可以只写一部分', () async {
    final (r, _) = await run(FakeData()..work = _all(), {'course': '数据库'});
    expect(r['courses'], ['数据库系统']);
    expect({for (final h in r['homework'] as List) h['title']: h['status']}, {'作业 1': '已截止，未交', '作业 3': '已交', '作业 2': '未交'});
    expect((r['homework'] as List).last['requirement'], '完成第三章习题');
    expect(r['files'], [
      {'id': 'f_1', 'name': '第三章.pdf', 'uploaded': '2026-11-28'},
    ]);
    await expectLater(run(FakeData()..work = _all(), {'course': '高等代数'}), throwsA(isA<ToolArgumentError>()));
  });

  test('没登录 OBE、要重新登录时说清楚去哪里登录，自己添加的照样列', () async {
    final (off, _) = await run(FakeData()..work = _all(connected: false));
    expect(off['obe'], contains('<open to="myCourses"/>'));
    expect((off['homework'] as List).single['source'], '用户添加');
    final (expired, out) = await run(FakeData()..work = _all(failed: {'OBE 作业': const ObeSignInRequired()}));
    expect((expired['unavailable'] as List).single['reason'], contains('重新登录'));
    expect(out.missing, {DataKind.homework});
  });

  group('一次取齐', () {
    ProviderContainer open(Future<List<ObeCourseContent>> Function() content) =>
        ProviderContainer.test(retry: (_, _) => null, overrides: [
          secretStoreProvider.overrideWithValue(MemorySecrets()),
          accountProvider.overrideWith((ref) async => const Account(identities: [], currentCode: '1')),
          storedTermProvider.overrideWith((ref) async => null),
          myCoursesProvider.overrideWith((ref) async => const [_db]),
          obeContentProvider.overrideWith((ref) => content()),
        ]);

    test('作业归到课表的课', () async {
      final all = await readCourseWork(open(() async => [
            ObeCourseContent(course: const ObeCourse(id: 'x', name: '数据库系统'), homeworks: [
              ObeHomework(id: '9', title: '大作业', text: '', due: DateTime.now().add(const Duration(days: 3))),
            ]),
          ]));
      expect(all.failed, isEmpty);
      expect(all.works.single.course.name, '数据库系统');
      expect(all.matched, hasLength(1));
      expect(all.connected, isFalse);
    });

    test('OBE 取不到时记下原因，课程照样有', () async {
      final all = await readCourseWork(open(() async => throw const ObeSignInRequired()));
      expect(all.failed.values.single, isA<ObeSignInRequired>());
      expect(all.courses.single.name, '数据库系统');
    });
  });
}
