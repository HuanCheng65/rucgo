// 示例应用（miniapps/examples/）：不进 App，只给测试用。编译好的在 test/fixtures/miniapps/，
// 由 miniapps 下 npm run build 生成。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rucgo/capabilities/permissions.dart';
import 'package:rucgo/miniapp/apps.dart';
import 'package:rucgo/miniapp/permissions.dart';

/// 取快递：读取件短信，取件码放在通知栏，快到期时提醒。
const parcelsApp = MiniAppManifest(
  id: 'parcels',
  name: '取快递',
  icon: Icons.inventory_2_outlined,
  activeIcon: Icons.inventory_2,
  scopes: {'store', 'clipboard', 'tile', 'can:sms', 'can:notify', 'api:2'},
  api: 2,
  purposes: {AppPermission.sms: (use: '整理取件码，按驿站分组', background: '有新快递时提醒'), AppPermission.notify: (use: '新到快递、截止提醒', background: null)},
  bundlePath: 'test/fixtures/miniapps/parcels.js',
  manifestPath: 'test/fixtures/miniapps/parcels.manifest.json',
);

/// 研讨间：盯成长空间某个时段，空出来就通知，点通知确认就约。
const studyRoomsApp = MiniAppManifest(
  id: 'studyrooms',
  name: '研讨间',
  icon: Icons.meeting_room_outlined,
  activeIcon: Icons.meeting_room,
  scopes: {'store', 'tile', 'spaces:read', 'spaces:book', 'can:records', 'can:notify', 'api:2'},
  api: 2,
  purposes: {AppPermission.records: (use: '显示已约的研讨间', background: null), AppPermission.notify: (use: '有空位时提醒', background: null)},
  every: Duration(minutes: 15),
  bundlePath: 'test/fixtures/miniapps/studyrooms.js',
  manifestPath: 'test/fixtures/miniapps/studyrooms.manifest.json',
);

/// 周课表：一周的课画在 Canvas 上，点课程看详情。
const weekApp = MiniAppManifest(
  id: 'week',
  name: '周课表',
  icon: Icons.calendar_today_outlined,
  activeIcon: Icons.calendar_today,
  scopes: {'can:schedule', 'api:2'},
  api: 2,
  purposes: {AppPermission.schedule: (use: '显示一周的课', background: null)},
  bundlePath: 'test/fixtures/miniapps/week.js',
  manifestPath: 'test/fixtures/miniapps/week.manifest.json',
);

/// 排版：渲染器的回归样例，各组件放在页面上、卡片里、积木里。
const layoutApp = MiniAppManifest(
  id: 'layout',
  name: '排版',
  icon: Icons.info_outline,
  activeIcon: Icons.info,
  scopes: {'api:2'},
  api: 2,
  bundlePath: 'test/fixtures/miniapps/layout.js',
  manifestPath: 'test/fixtures/miniapps/layout.manifest.json',
);

/// 单词卡：拖动、翻面、画布上的水波，动效都在这里试。
const flashcardsApp = MiniAppManifest(
  id: 'flashcards',
  name: '单词卡',
  icon: Icons.menu_book_outlined,
  scopes: {'store', 'api:2'},
  api: 2,
  bundlePath: 'test/fixtures/miniapps/flashcards.js',
  manifestPath: 'test/fixtures/miniapps/flashcards.manifest.json',
);

/// 调课：after 改课表，全 App 的课跟着变。试改 App 的数据用。
const rescheduleApp = MiniAppManifest(
  id: 'reschedule',
  name: '调课',
  icon: Icons.event_repeat,
  scopes: {'store', 'can:schedule', 'api:2'},
  api: 2,
  purposes: {AppPermission.schedule: (use: '选择要调整的课', background: null)},
  bundlePath: 'test/fixtures/miniapps/reschedule.js',
  manifestPath: 'test/fixtures/miniapps/reschedule.manifest.json',
  changesApp: true,
);

/// 借还登记：把自己的事列进待办、日程，往待办里添加并知道用户勾选了没有，公开有结果的动作。
const loansApp = MiniAppManifest(
  id: 'loans',
  name: '借还登记',
  icon: Icons.swap_horiz,
  scopes: {'store', 'can:todos', 'api:2'},
  api: 2,
  purposes: {AppPermission.todos: (use: '添加归还前要做的准备，查看是否已完成', background: '勾选待办时更新记录')},
  bundlePath: 'test/fixtures/miniapps/loans.js',
  manifestPath: 'test/fixtures/miniapps/loans.manifest.json',
  events: {'todo'},
  changesApp: true,
);

/// 订阅归档：按发件人归档、删除订阅邮件，选中的发件人来信后在后台归档。
const newslettersApp = MiniAppManifest(
  id: 'newsletters',
  name: '订阅归档',
  icon: Icons.mark_email_read_outlined,
  scopes: {'store', 'can:mail', 'can:mailManage', 'api:2'},
  api: 2,
  purposes: {
    AppPermission.mail: (use: '按发件人列出订阅邮件', background: '认出要归档的订阅邮件'),
    AppPermission.mailManage: (use: '归档和删除订阅邮件', background: '归档选中发件人的邮件'),
  },
  bundlePath: 'test/fixtures/miniapps/newsletters.js',
  manifestPath: 'test/fixtures/miniapps/newsletters.manifest.json',
  events: {'mail'},
);

/// 缺勤记录：往课程详情的空位里加一行，点开是应用自己的页面；课表的格子上标出缺过几次。
const absencesApp = MiniAppManifest(
  id: 'absences',
  name: '缺勤记录',
  icon: Icons.event_busy,
  scopes: {'store', 'api:2'},
  api: 2,
  bundlePath: 'test/fixtures/miniapps/absences.js',
  manifestPath: 'test/fixtures/miniapps/absences.manifest.json',
  changesApp: true,
);

/// 早八：包课表（标出早八、课程详情里加一个开关），after 给 Remi 补一句。试改 App 用。
const earlyApp = MiniAppManifest(
  id: 'early',
  name: '早八',
  icon: Icons.alarm,
  scopes: {'store', 'api:2'},
  api: 2,
  bundlePath: 'test/fixtures/miniapps/early.js',
  manifestPath: 'test/fixtures/miniapps/early.manifest.json',
  changesApp: true,
);

/// 餐费预算：整页换掉校园卡页。试接管 App 的整页用。
const cardHomeApp = MiniAppManifest(
  id: 'cardhome',
  name: '餐费预算',
  icon: Icons.restaurant,
  scopes: {'store', 'pages', 'can:card', 'can:payments', 'api:2'},
  api: 2,
  purposes: {AppPermission.card: (use: '统计本月餐费', background: null), AppPermission.payments: (use: '统计本月餐费', background: null)},
  bundlePath: 'test/fixtures/miniapps/cardhome.js',
  manifestPath: 'test/fixtures/miniapps/cardhome.manifest.json',
  changesApp: true,
);

/// 预约冲突提醒：约空间前核对日程。试拦办理类操作用。
const bookGuardApp = MiniAppManifest(
  id: 'bookguard',
  name: '预约冲突提醒',
  icon: Icons.event_busy,
  scopes: {'store', 'can:schedule', 'api:2'},
  api: 2,
  purposes: {AppPermission.schedule: (use: '预约前检查时间是否冲突', background: null)},
  bundlePath: 'test/fixtures/miniapps/bookguard.js',
  manifestPath: 'test/fixtures/miniapps/bookguard.manifest.json',
  changesApp: true,
);

/// 主题记忆：整个代替 Remi 自带的记忆，换成按主题写的文档。
const notebookApp = MiniAppManifest(
  id: 'notebook',
  name: '主题记忆',
  icon: Icons.menu_book,
  scopes: {'store', 'can:conversations', 'api:2'},
  api: 2,
  purposes: {AppPermission.conversations: (use: '查找以前聊过的内容', background: 'Remi 回答时查找以前的对话')},
  bundlePath: 'test/fixtures/miniapps/notebook.js',
  manifestPath: 'test/fixtures/miniapps/notebook.manifest.json',
  changesApp: true,
);

/// 常去的地方：代替 Remi 保存常用地点的那件工具，给 Remi 一份做法说明，在回答里显示自己的卡片。
const hauntsApp = MiniAppManifest(
  id: 'haunts',
  name: '常去的地方',
  icon: Icons.place,
  scopes: {'store', 'api:2'},
  api: 2,
  bundlePath: 'test/fixtures/miniapps/haunts.js',
  manifestPath: 'test/fixtures/miniapps/haunts.manifest.json',
  changesApp: true,
);

/// 我的考试：自己记考试，把 App 里和考试有关的几处整个换成自己的。
const myExamsApp = MiniAppManifest(
  id: 'myexams',
  name: '我的考试',
  icon: Icons.edit_note,
  scopes: {'store', 'tile', 'can:notify', 'api:2'},
  api: 2,
  purposes: {AppPermission.notify: (use: '考试前提醒', background: null)},
  bundlePath: 'test/fixtures/miniapps/myexams.js',
  manifestPath: 'test/fixtures/miniapps/myexams.manifest.json',
  changesApp: true,
  replaces: {'services.exams', 'today.tiles.exams', 'agenda.sources.exams', 'today.now.exams', 'reminders.exams'},
);

/// 用户都允许了（包括在后台时）。测应用本身的用例用；测授权的自己设。
Future<void> allowExamples() async {
  final dir = Directory.systemTemp.createTempSync('permissions');
  addTearDown(() => dir.deleteSync(recursive: true));
  AppPermissions.useRoot(dir);
  for (final app in [parcelsApp, studyRoomsApp, weekApp, rescheduleApp, cardHomeApp, bookGuardApp, loansApp, notebookApp, hauntsApp, myExamsApp]) {
    for (final p in app.purposes.keys) {
      await AppPermissions.set(app.caller, p.id, PermissionLevel.always);
    }
  }
}
