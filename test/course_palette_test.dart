import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/design/tokens.dart';
import 'package:rucgo/systems/graduate/course_tints.dart';

/// WCAG 的相对亮度。
double _luminance(Color c) {
  double channel(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
}

double _contrast(Color a, Color b) {
  final x = _luminance(a), y = _luminance(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

/// CIELAB。两个颜色是不是真的分得开要在这里量，量 RGB 的距离量不出来。
({double l, double a, double b}) _lab(Color c) {
  double f(double v) =>
      v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  final r = f(c.r), g = f(c.g), bl = f(c.b);
  final x = (r * 0.4124 + g * 0.3576 + bl * 0.1805) / 0.95047;
  final y = r * 0.2126 + g * 0.7152 + bl * 0.0722;
  final z = (r * 0.0193 + g * 0.1192 + bl * 0.9505) / 1.08883;
  double h(double t) =>
      t > 0.008856 ? math.pow(t, 1 / 3).toDouble() : 7.787 * t + 16 / 116;
  final fx = h(x), fy = h(y), fz = h(z);
  return (l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz));
}

double _deltaE(Color x, Color y) {
  final a = _lab(x), b = _lab(y);
  return math.sqrt(math.pow(a.l - b.l, 2) +
      math.pow(a.a - b.a, 2) +
      math.pow(a.b - b.b, 2));
}

CourseTints _assign(List<String> codes, {CourseTints? from}) =>
    (from ?? const CourseTints.empty())
        .reconcile(codes, slotCount: CoursePalette.count);

void main() {
  group('分色', () {
    test('一学期之内绝不重复', () {
      // 本科一学期十几门课很常见。同一张表上两门课同色，扫一眼会当成同一门。
      final codes = [for (var i = 0; i < 15; i++) 'BJ-$i'];
      final tints = _assign(codes);

      expect(
          {for (final code in codes) tints.of(code)}, hasLength(codes.length));
    });

    test('重算一次，结果一模一样', () {
      final codes = ['B', 'A', 'C'];

      expect(_assign(codes).slots, _assign(codes).slots);
    });

    test('课程的先后次序不影响分色', () {
      // 服务端不保证每次返回的顺序一致。跟着顺序走的话，换个顺序整张表就换一遍色。
      expect(_assign(['A', 'B', 'C']).slots, _assign(['C', 'A', 'B']).slots);
    });

    test('新选一门课，原有的课颜色不动', () {
      final before = _assign(['A', 'B', 'C']);
      final after = _assign(['A', 'B', 'C', 'D'], from: before);

      for (final code in ['A', 'B', 'C']) {
        expect(after.of(code), before.of(code), reason: code);
      }
      expect(before.slots.values, isNot(contains(after.of('D'))));
    });

    test('退掉一门课，其余的颜色不动', () {
      // 这正是不按位次分配的理由：开学头两周增删课是常事，整张表跟着变一遍色，比
      // 撞色更让人无所适从。
      final before = _assign(['A', 'B', 'C', 'D']);
      final after = _assign(['A', 'C', 'D'], from: before);

      for (final code in ['A', 'C', 'D']) {
        expect(after.of(code), before.of(code), reason: code);
      }
    });

    test('退掉的课不再占着档位', () {
      final before = _assign(['A', 'B', 'C']);
      final after = _assign(['A', 'C', 'D'], from: before);

      expect(after.slots.containsKey('B'), isFalse, reason: '退掉的课不该留在盘上');
      expect(after.of('D'), isNot(anyOf(after.of('A'), after.of('C'))));
    });

    test('新课挑离已有颜色最远的那一档，不挨着号发', () {
      // 色板按色相等距排开，相邻两档正是最接近的一对。依次发号的话，七门课拿到
      // 0 到 6 号，屏幕上就是七个挨在一起的色相——明明有二十档，看着像只有三四种。
      final tints = _assign(['A', 'B', 'C']);
      final slots = [tints.of('A'), tints.of('B'), tints.of('C')]..sort();

      int gap(int i, int j) {
        final straight = (slots[i] - slots[j]).abs();
        return math.min(straight, CoursePalette.count - straight);
      }

      // 三门课铺在二十档上，两两至少隔开五档。
      expect(math.min(gap(0, 1), math.min(gap(1, 2), gap(0, 2))),
          greaterThanOrEqualTo(5));
    });

    test('课比色板还多时才谈得上重复', () {
      final codes = [for (var i = 0; i < CoursePalette.count + 2; i++) 'BJ-$i'];
      final tints = _assign(codes);

      expect({for (final code in codes) tints.of(code)},
          hasLength(CoursePalette.count));
    });

    test('存下来的那份读得回来，坏掉的条目跳过而不是整页报错', () {
      // 分色是装饰。为一条读不出来的记录让整张课表打不开，代价不对等——被跳过的那
      // 门下一次会被当成新课重新补上。
      final tints = _assign(['A', 'B']);

      expect(CourseTints.fromJson(tints.toJson()).slots, tints.slots);
      expect(CourseTints.fromJson({'A': 3, 'B': '不是数字'}).slots, {'A': 3});
      expect(CourseTints.fromJson('不是对象').slots, isEmpty);
    });

    test('没分过的课也给得出一个颜色，不抛', () {
      // 取色发生在画的过程中，那里抛异常只会得到一块灰方格。
      expect(const CourseTints.empty().of('查无此班'), 0);
    });
  });

  group('色板', () {
    test('深浅两套一样长，且放得下一学期的课', () {
      expect(CoursePalette.light, hasLength(CoursePalette.count));
      expect(CoursePalette.dark, hasLength(CoursePalette.count));
      expect(CoursePalette.count, greaterThanOrEqualTo(20));
    });

    test('每一档的字压在自己那块底色上都读得出来', () {
      // 表上的字只有十一像素，WCAG AA 的 4.5 在这个尺寸上不够用，取 7。
      for (final palette in [CoursePalette.light, CoursePalette.dark]) {
        for (final tint in palette) {
          expect(_contrast(tint.surface, tint.text), greaterThan(7.0),
              reason: '${tint.surface} / ${tint.text}');
        }
      }
    });

    test('每一块与页面底色的明度差都一致', () {
      // 不齐的话，同一张表上绿的那门淡到看不出是一块，蓝的那门却像被框了起来——
      // 绿色对相对亮度的贡献是蓝色的十倍。表画在页面上，量的就是对页面底色的比。
      for (final (palette, ground) in [
        (CoursePalette.light, RucColors.light.background),
        (CoursePalette.dark, RucColors.dark.background),
      ]) {
        final ratios = [
          for (final tint in palette) _contrast(tint.surface, ground)
        ];
        expect(ratios.reduce(math.max) - ratios.reduce(math.min), lessThan(0.05),
            reason: '$ratios');
        expect(ratios.reduce(math.min), greaterThan(1.2),
            reason: '太接近底色就看不出是一块：$ratios');
      }
    });

    test('任意两档都分得开', () {
      // 人眼刚能分辨的色差约是 2.3。二十档里只要有一对低于这个数，那两门课在表上
      // 就是同一个颜色——「一学期不重复」也就白说了。
      for (final palette in [CoursePalette.light, CoursePalette.dark]) {
        var worst = double.infinity;
        for (var i = 0; i < palette.length; i++) {
          for (var j = i + 1; j < palette.length; j++) {
            worst =
                math.min(worst, _deltaE(palette[i].surface, palette[j].surface));
          }
        }
        expect(worst, greaterThan(3.0), reason: '最接近的一对色差只有 $worst');
      }
    });
  });
}
