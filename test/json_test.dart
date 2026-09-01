import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/systems/json.dart';

void main() {
  group('结构描述', () {
    test('只报形状，不报取值', () {
      // 这是这个函数存在的全部理由：调试页对成功响应只显示 80 个字符，因为响应体
      // 里带着姓名、学号、手机号。形状可以整段打印，正因为它一个取值都不含。
      final shape = describeJsonShape({
        'name': '张三',
        'studentId': '2023000000',
        'phone': 13800000000,
      });

      expect(shape, '{name: str(2), studentId: str(10), phone: int}');
      for (final secret in ['张三', '2023000000', '13800000000']) {
        expect(shape, isNot(contains(secret)));
      }
    });

    test('区分 int 与 double', () {
      // 同一字段两种 JSON 类型是这批系统反复出现的毛病，形状恰好能照出来。
      expect(describeJsonShape({'a': 1, 'b': 1.5}), '{a: int, b: double}');
    });

    test('数组只展开第一项，但报出长度', () {
      // 一份 46 条的清单逐项展开会打成一屏噪声，而长度本身是要看的。
      expect(describeJsonShape([1, 2, 3]), '[3 × int]');
      expect(describeJsonShape([]), '[]');
    });

    test('空对象与 null 分得开', () {
      expect(describeJsonShape({}), '{}');
      expect(describeJsonShape(null), 'null');
    });

    test('嵌套到一定深度就停', () {
      // 不设上限的话，一份深层嵌套的响应能把日志刷满。
      final deep = {
        'a': {
          'b': {
            'c': {'d': 1}
          }
        }
      };

      expect(describeJsonShape(deep, maxDepth: 2), '{a: {b: {c: …}}}');
    });

    test('按真实响应描述', () {
      // 智慧场馆未授权时的样子，42 字节。
      expect(
        describeJsonShape({'code': 401, 'message': 'Unauthorized', 'data': ''}),
        '{code: int, message: str(12), data: str(0)}',
      );
    });
  });
}
