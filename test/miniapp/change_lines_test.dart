/// 添加应用时列的「对 RUCGo 的改动」：开放的每一处都说得出，不漏。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/miniapp/builder/app_look.dart';
import 'package:rucgo/plugins/action_services.dart';
import 'package:rucgo/plugins/agent_services.dart';
import 'package:rucgo/plugins/points.dart';

void main() {
  test('开放的每一处都有名字，名单里没有多的', () {
    final open = {for (final p in openWrapPoints) p.name, ...miniAppHookServices, ...miniAppActionNames};
    expect(changeNames.keys.toSet(), open);
  });

  test('整页、数据、办理前后各说各的，同名的只说一次', () {
    final lines = changeLines({
      'wraps': ['page.today@1', 'agenda.lesson@1', 'agenda.event@1'],
      'hooks': [
        {'kind': 'after', 'name': 'data.grades@1'},
        {'kind': 'before', 'name': 'action.space.book@1'},
        {'kind': 'after', 'name': 'action.space.book@1'},
      ],
    });
    expect([for (final (_, text) in lines) text], [
      '接管整个页面，原内容可能不再显示：今天',
      '改动部分界面：日程',
      '改动数据的内容：成绩',
      '办理前检查，可阻止办理：预约空间',
      '办理后获取结果：预约空间',
    ]);
  });

  test('代替自带的一项、给 Remi 的常驻工具都列出', () {
    final lines = changeLines({
      'replaces': ['remi.memory'],
      'exports': {
        'read': {'kind': 'action', 'describe': '读一篇主题文档的全文', 'always': true},
        'other': {'kind': 'action', 'describe': '平时要先找'},
      },
    });
    expect([for (final (_, text) in lines) text], ['代替：Remi 的记忆', '给 Remi 的常驻工具：读一篇主题文档的全文']);
  });

  test('什么都不改时不列；不认识的照原名列出', () {
    expect(changeLines(const {}), isEmpty);
    expect(changeLines(const {'wraps': ['new.thing@1']}).single.$2, contains('new.thing@1'));
  });
}
