/// 添加应用时列的「对 RUCGo 的改动」：开放的每一处都说得出，不漏。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/builder/app_look.dart';
import 'package:rucgo/miniapp/permissions.dart' show changeReadOf, changeReads;
import 'package:rucgo/plugins/action_services.dart';
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/points.dart';

void main() {
  test('开放的每一处都有名字，名单里没有多的', () {
    final open = {for (final p in openWrapPoints) slotOwner(p.name), ...miniAppHookServices, ...miniAppActionNames};
    expect(changeNames.keys.toSet(), open);
  });

  test('整页、数据、办理前后各说各的，同名的只说一次', () {
    final lines = changeLines({
      'wraps': ['page.today@1', 'timetable.block@1', 'timetable.lesson.below-info@1'],
      'hooks': [
        {'kind': 'after', 'name': 'data.grades@1'},
        {'kind': 'before', 'name': 'action.space.book@1'},
        {'kind': 'after', 'name': 'action.space.book@1'},
      ],
    });
    expect([for (final (_, text) in lines) text], [
      '接管整个页面，原内容可能不再显示：今天',
      '改动部分界面：课表',
      '改动数据的内容：成绩',
      '办理前检查，可阻止办理：预约空间',
      '办理后获取结果：预约空间',
    ]);
  });

  test('列表项里的空位带着的数据和那一条一样，要同一项权限', () {
    for (final name in ['timetable.lesson.below-info@1', 'grades.course.after-title@1', 'card.trade.below-info@1']) {
      expect(changeReadOf(name), isNotNull);
      expect(changeReadOf(name), changeReads[slotOwner(name)]);
    }
  });

  test('什么都不改时不列；不认识的照原名列出', () {
    expect(changeLines(const {}), isEmpty);
    expect(changeLines(const {'wraps': ['new.thing@1']}).single.$2, contains('new.thing@1'));
  });
}
