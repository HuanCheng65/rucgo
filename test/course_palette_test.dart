import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/systems/graduate/timetable.dart';
import 'package:rucgo/systems/json.dart';

Timetable _timetable() => Timetable.fromJson(
      timetableBody(
          asJsonObject(File('test/fixtures/timetable.json').readAsStringSync())),
      const Term(code: '20261', name: '第一学期'),
    );

/// WCAG 的相对亮度。
double _luminance(Color c) {
  double channel(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(c.r) +
      0.7152 * channel(c.g) +
      0.0722 * channel(c.b);
}

double _contrast(Color a, Color b) {
  final x = _luminance(a), y = _luminance(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

void main() {
  group('分色', () {
    test('同一门课在整张表上是同一个颜色', () {
      final timetable = _timetable();
      final byCourse = <String, Set<int>>{};
      for (final meeting in timetable.meetings) {
        (byCourse[meeting.classCode] ??= {}).add(timetable.tintOf(meeting.classCode));
      }

      for (final entry in byCourse.entries) {
        expect(entry.value, hasLength(1), reason: entry.key);
      }
    });

    test('各门课的颜色互不相同', () {
      // 同一张表上两门课同色，扫一眼会当成同一门。这正是不用哈希的理由——八个
      // 格子放七门课，哈希一次都不撞的概率只有百分之二。
      final timetable = _timetable();
      final tints = {
        for (final course in timetable.courses) timetable.tintOf(course.classCode)
      };

      expect(tints, hasLength(timetable.courses.length));
    });

    test('重新装配一次，结果一模一样', () {
      // 「不会因为重启或者刷新变化」就是这一条：颜色只取决于这学期选了哪几门课。
      final once = _timetable();
      final twice = _timetable();

      for (final course in once.courses) {
        expect(twice.tintOf(course.classCode), once.tintOf(course.classCode),
            reason: course.className);
      }
    });

    test('课程行的先后次序不影响分色', () {
      // 服务端不保证每次返回的顺序一致。按序号分配的话，换个顺序整张表就换一遍色。
      final body =
          timetableBody(asJsonObject(File('test/fixtures/timetable.json').readAsStringSync()));
      final shuffled = timetableBody(
          asJsonObject(File('test/fixtures/timetable.json').readAsStringSync()));
      (shuffled['rwList'] as List).setAll(0, (body['rwList'] as List).reversed);

      const term = Term(code: '20261', name: '第一学期');
      final a = Timetable.fromJson(body, term);
      final b = Timetable.fromJson(shuffled, term);

      for (final course in a.courses) {
        expect(b.tintOf(course.classCode), a.tintOf(course.classCode),
            reason: course.className);
      }
    });

    test('认不出的班级也给得出一个颜色，不抛', () {
      // 排课与教学任务对不上的情况在装配时就拦掉了，这里只是不让取色成为第二处
      // 抛异常的地方——它在画的过程中被调用，那里抛只会得到一块灰方格。
      expect(_timetable().tintOf('查无此班'), 0);
    });
  });

  group('色板', () {
    test('深浅两套一样长，且够放下一学期的课', () {
      expect(CoursePalette.light, hasLength(CoursePalette.count));
      expect(CoursePalette.dark, hasLength(CoursePalette.count));
      expect(_timetable().courses.length, lessThanOrEqualTo(CoursePalette.count));
    });

    test('每一档的字压在自己那块底色上都读得出来', () {
      // 表上的字只有十一像素，WCAG AA 的 4.5 在这里不够用，取 7。
      for (final palette in [CoursePalette.light, CoursePalette.dark]) {
        for (final tint in palette) {
          expect(_contrast(tint.surface, tint.text), greaterThan(7.0),
              reason: '${tint.surface} / ${tint.text}');
        }
      }
    });

    test('每一块与它所在的底面的明度差都一致', () {
      // 不齐的话，同一张表上绿的那门淡到看不出是一块，蓝的那门却像被框了起来——
      // 绿色对相对亮度的贡献是蓝色的十倍。判据是「彼此接近」，不是某个绝对值。
      // 量的是对**页面底色**的比：表画在页面上，不在卡片上。
      for (final (palette, ground) in [
        (CoursePalette.light, RucColors.light.background),
        (CoursePalette.dark, RucColors.dark.background),
      ]) {
        final ratios = [
          for (final tint in palette) _contrast(tint.surface, ground)
        ];
        expect(ratios.reduce(math.max) - ratios.reduce(math.min),
            lessThan(0.05), reason: '$ratios');
        expect(ratios.reduce(math.min), greaterThan(1.05),
            reason: '太接近底色就看不出是一块：$ratios');
      }
    });
  });
}
