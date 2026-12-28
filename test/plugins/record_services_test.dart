// 考试、预约、申请、通知这些学校数据过插件：原样交回不丢东西，改过的照原来那项补齐，学校的记录不能凭空
// 加；取数的地方都接上了。编码的形状在 plugin_types_test 查。
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/plugins/data_services.dart';
import 'package:rucgo/plugins/js_plugin.dart' show JsCodec;
import 'package:rucgo/plugins/kernel.dart';
import 'package:rucgo/plugins/record_services.dart';
import 'package:rucgo/state/academic.dart';
import 'package:rucgo/state/dependencies.dart';
import 'package:rucgo/state/plugged.dart';
import 'package:rucgo/state/plugins.dart';
import 'package:rucgo/systems/undergraduate/exams.dart';
import 'package:rucgo/systems/undergraduate/undergraduate_repository.dart';

import '../support/records.dart' as school;

List<Map<String, Object?>> _json<A, T>(JsCodec<DataRequest<A, T>, T> codec, T value) =>
    [for (final x in codec.encodeResult(value)! as List) (x as Map).cast<String, Object?>()];

/// 换掉考试来源的插件：不等学校。
class _OwnExams extends Plugin {
  @override
  String get id => 'test.exams';
  @override
  Trust get trust => Trust.builtin;
  @override
  void setup(PluginScope scope) => scope.after(
    examsData,
    (batches, _) => [
      for (final (b, exams) in batches) (b, [for (final e in exams) if (e.course != '体育') e]),
    ],
  );
}

class _School extends Fake implements UndergraduateRepository {
  var asked = 0;
  @override
  Future<List<(ExamBatch, List<Exam>)>> exams() async {
    asked++;
    return school.exams;
  }
}

void main() {
  test('每个服务都有一份样例；原样交回，学校的那几项一个不丢', () {
    expect(school.records.keys.toSet(), recordServiceCodecs.keys.toSet());
    for (final MapEntry(:key, value: (_, value)) in school.records.entries) {
      final dynamic codec = recordServiceCodecs[key];
      final json = codec.encodeResult(value);
      expect(codec.encodeResult(codec.decodeResult(json, value)), json, reason: key);
    }
    // 没改过的用回原来那个：两个平台同号的预约各是各的。
    final back = bookingsDataJs.decodeResult(_json(bookingsDataJs, school.bookings), school.bookings);
    expect(back, [same(school.bookings[0]), same(school.bookings[1])]);
  });

  test('改过的照原来那项补齐，没交给应用的字段还在', () {
    final json = _json(applicationsDataJs, school.applications);
    final out = applicationsDataJs.decodeResult([
      json[1],
      {...json[0], 'name': '成绩单（急）'},
    ], school.applications);
    expect([for (final a in out) a.name], ['在读证明', '成绩单（急）']);
    expect(out[0], same(school.applications[1]));
    expect((out[1].viewPage, out[1].instId), (school.applications[0].viewPage, 1));
  });

  test('学校的记录不能凭空加，考试这类能加自己的', () {
    expect(
      () => activitiesDataJs.decodeResult([
        {'name': '自己的活动'},
      ], school.activities),
      throwsA(isA<FormatException>().having((e) => e.message, '说明', contains('不能新加活动'))),
    );
    final json = _json(examsDataJs, school.exams);
    final out = examsDataJs.decodeResult([
      {...json.first, 'date': '2027-01-06', 'room': '明德楼0101'},
      {'course': '驾照科目一', 'date': '2027-01-09', 'from': '09:00', 'to': '10:00'},
    ], school.exams);
    expect([for (final (b, _) in out) b.name], ['期末考试', '补考', '自己添加']);
    expect(out[0].$2.single.time, '2027-01-06 08:00-10:00');
    expect(out[0].$2.single.className, '数据库 1班');
    expect(out[2].$2.single.weekday, DateTime.saturday);
    expect(
      () => examsDataJs.decodeResult([
        {'course': '反着写', 'date': '2027-01-09', 'from': '10:00', 'to': '09:00'},
      ], school.exams),
      throwsFormatException,
    );
  });

  test('学校只给开考时刻的考试：不带结束时间，改日期、改考场都照样', () {
    final (batch, first) = (school.exams.first.$1, school.exams.first.$2.first);
    final exams = [
      (
        batch,
        [
          Exam(
            course: '数值分析',
            time: '2026-12-28 14:00',
            session: '第一周下午',
            weekday: DateTime.monday,
            room: first.room,
            seat: null,
            className: null,
            conflict: false,
          ),
        ],
      ),
    ];
    final json = _json(examsDataJs, exams).single;
    expect((json['date'], json['from'], json['to']), ('2026-12-28', '14:00', null));
    final moved = examsDataJs.decodeResult([
      {...json, 'date': '2026-12-29', 'room': '明德楼0101'},
    ], exams).single.$2.single;
    expect((moved.time, moved.slot?.endKnown), ('2026-12-29 14:00', false));
    final timed = examsDataJs.decodeResult([
      {...json, 'to': '16:00'},
    ], exams).single.$2.single;
    expect((timed.time, timed.slot?.endKnown), ('2026-12-28 14:00-16:00', true));
  });

  test('考试改了，考试页与日程一起变；停用就恢复，不重新联网', () async {
    final repo = _School();
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [undergraduateRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(c.dispose);
    final sub = c.listen(examsProvider, (_, _) {});
    addTearDown(sub.close);
    List<String> names(List<(ExamBatch, List<Exam>)> l) => [for (final (_, exams) in l) for (final e in exams) e.course];

    expect(names(await c.readSettled(examsProvider.future)), ['数据库系统', '体育']);
    final kernel = c.read(pluginKernelProvider);
    await kernel.install(_OwnExams());
    await pumpEventQueue();
    expect(names(await c.readSettled(examsProvider.future)), ['数据库系统']);
    await kernel.uninstall('test.exams');
    await pumpEventQueue();
    expect(names(await c.readSettled(examsProvider.future)), ['数据库系统', '体育']);
    expect(repo.asked, 1);
  });

  test('学校数据的 provider 都过了插件', () {
    // 查空教室的学期底子、办理用的一件件选项、待办来源（在 agenda.todos@1 里改）、统计状态的，不在此列；
    // 校医院的是病历与处方，不交给应用；在借的书还没有开放给应用。
    // 通知的部门与分类、活动的类别与校区是筛选用的名字，搜索、往期与报名按钮的状态本来就没有开放。
    const inside = {
      'serviceApps', 'roomTerm', 'obe', 'courseMails', 'feesCheck', 'evaluationRound',
      'hospitalBoard', 'hospitalBookings', 'hospitalRecords', 'libraryLoans',
      'noticeFilters', 'activityTypeNames', 'activityCampuses', 'activitySearch', 'activityHistory', 'activityRegistration',
    };
    final loose = <String>[];
    for (final f in Directory('lib/state').listSync().whereType<File>()) {
      final text = f.readAsStringSync();
      for (final m in RegExp(r'ref\.source\(\s*Sources\.(\w+)').allMatches(text)) {
        final before = text.substring(m.start < 160 ? 0 : m.start - 160, m.start);
        final statement = text.substring(m.start, text.indexOf('name:', m.start) < 0 ? null : text.indexOf('name:', m.start));
        if (!inside.contains(m[1]) && !before.contains('plugged(') && !statement.contains('plugs:')) loose.add(m[1]!);
      }
    }
    expect(loose, isEmpty);
  });
}
