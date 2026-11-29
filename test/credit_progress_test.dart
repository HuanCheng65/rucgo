import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/graduate/grades.dart';
import 'package:rucgo/systems/graduate/study_plan.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';

/// 2026-11-29 研究生系统「我的培养方案」的真实响应，只留解析用到的字段，方案代码换成
/// 合成值。
Map<String, dynamic> _fixture() => asJsonObject(File('test/fixtures/graduate_plan.json').readAsStringSync());

StudyPlan _plan() {
  final f = _fixture();
  return parseStudyPlan(f['requirements'], f['courses'] as Map<String, dynamic>);
}

Grade _grade(String code, String name, double credits, {bool passed = true}) => Grade(
      term: const Term(code: '20261', name: '2026-2027学年 第一学期'),
      code: code,
      course: name,
      category: '',
      credits: credits,
      score: passed ? 'P' : 'F',
      scale: '通过制',
      passed: passed,
      attempt: '正常',
    );

CourseTask _task(String code) => CourseTask.fromJson({'KCDM': code, 'KCMC': '', 'BJDM': code});

void main() {
  group('解析', () {
    test('总学分、各类要求、方案课程', () {
      final plan = _plan();
      expect(plan.total, 23);
      expect(plan.courses, hasLength(63));
      expect({for (final c in plan.categories) c.name: c.minimum},
          containsPair('专业课', 7.0));
      expect(parsePlanCode(_fixture()['fadm'] as Map<String, dynamic>), 'FA0001');
    });

    test('合并组：单列为 0 的几类合起来算，账对得上', () {
      final pooled = _plan().pooled!;
      expect(pooled.minimum, 6);
      expect(pooled.codes, unorderedEquals(['2', '3', '13']));
    });

    test('合并组的账对不上就报错，不猜', () {
      final f = _fixture();
      final requirements = f['requirements'] as List;
      ((requirements.first as Map)['falxdykclbxfyqhbzResults'] as List).first['ZDXF'] = 5;
      expect(() => parseStudyPlan(requirements, f['courses'] as Map<String, dynamic>), throwsFormatException);
    });
  });

  group('进度', () {
    test('已修按课程代码对到方案类别；重修只算一次；不及格不算', () {
      final progress = creditProgress(_plan(), [
        _grade('2101200121030', '语言基础', 3),
        _grade('2101200121030', '语言基础', 3),
        _grade('2101700120137', '高级操作系统', 3, passed: false),
      ], const []);
      expect(progress.earned, 3);
      final pooled = progress.rows.firstWhere((r) => r.names.contains('第一外语课'));
      expect(pooled.names, ['政治理论课', '第一外语课']);
      expect((pooled.minimum, pooled.earned), (6.0, 3.0));
      expect(progress.rows.firstWhere((r) => r.names.contains('学科基础课')).earned, 0);
    });

    test('在修：本学期课表里、还没及格的方案课程，学分取方案的', () {
      final progress = creditProgress(_plan(), [_grade('2101200121030', '语言基础', 3)], [
        _task('2101200121030'),
        _task('2114800120060'),
        _task('9999'),
      ]);
      expect(progress.studying, 2);
      final major = progress.rows.firstWhere((r) => r.names.contains('专业课'));
      expect(major.courses.firstWhere((c) => c.code == '2114800120060').state, CourseState.studying);
    });

    test('方案外修过的课算进选修课', () {
      final progress = creditProgress(_plan(), [_grade('X1', '跨院选修', 2)], const []);
      final elective = progress.rows.firstWhere((r) => r.names.contains('选修课'));
      expect(elective.earned, 2);
      expect(elective.courses.any((c) => c.name == '跨院选修'), isTrue);
    });

    test('要求多的类别排前面', () {
      final minimums = [for (final r in creditProgress(_plan(), const [], const []).rows) r.minimum];
      expect(minimums, [...minimums]..sort((a, b) => b.compareTo(a)));
    });
  });
}
