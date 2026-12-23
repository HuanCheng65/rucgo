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

  test('提醒、系统日历、「此刻」、颜色、位置、卡片、做法说明都列出', () {
    final lines = changeLines({
      'replaces': ['services.exams', 'reminders.exams'],
      'hooks': [
        {'kind': 'after', 'name': 'reminders.list@1'},
        {'kind': 'after', 'name': 'calendar.events@1'},
        {'kind': 'provide', 'name': 'today.now@1'},
        {'kind': 'provide', 'name': 'agenda.events@1'},
        {'kind': 'after', 'name': 'app.colors@1'},
      ],
      'exports': {
        'waiting': {'kind': 'view', 'describe': '待取的快递', 'card': 'card:waiting'},
      },
      'skills': [
        {'name': 'group-meeting', 'description': '安排组会。用户说约组会时使用。', 'body': '1. …'},
      ],
    });
    expect([for (final (_, text) in lines) text], [
      '代替：服务页的「考试安排」、考试提醒',
      '改动全 App 的颜色',
      '改动数据的内容：提醒、系统日历',
      '列出这个应用的内容：日程、今天页的「此刻」',
      '在 Remi 的回答中显示卡片',
      '给 Remi 的做法说明：安排组会',
    ]);
  });

  test('什么都不改时不列；不认识的照原名列出', () {
    expect(changeLines(const {}), isEmpty);
    expect(changeLines(const {'wraps': ['new.thing@1']}).single.$2, contains('new.thing@1'));
  });
}
