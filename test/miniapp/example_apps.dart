// 示例应用（miniapps/examples/）：不进 App，只给测试用。编译好的在 test/fixtures/miniapps/，
// 由 miniapps 下 npm run build 生成。
import 'package:flutter/material.dart';
import 'package:rucgo/miniapp/apps.dart';

/// 取快递：读取件短信，取件码放在通知栏，快到期时提醒。
const parcelsApp = MiniAppManifest(
  id: 'parcels',
  name: '取快递',
  icon: Icons.inventory_2_outlined,
  activeIcon: Icons.inventory_2,
  scopes: {'store', 'notify', 'sms:read', 'clipboard', 'tile'},
  bundlePath: 'test/fixtures/miniapps/parcels.js',
  manifestPath: 'test/fixtures/miniapps/parcels.manifest.json',
);

/// 研讨间：盯成长空间某个时段，空出来就通知，点通知确认就约。
const studyRoomsApp = MiniAppManifest(
  id: 'studyrooms',
  name: '研讨间',
  icon: Icons.meeting_room_outlined,
  activeIcon: Icons.meeting_room,
  scopes: {'store', 'notify', 'tile', 'spaces:read', 'spaces:book'},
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
  scopes: {'academic:read'},
  bundlePath: 'test/fixtures/miniapps/week.js',
  manifestPath: 'test/fixtures/miniapps/week.manifest.json',
);

/// 排版：渲染器的回归样例，各组件放在页面上、卡片里、积木里。
const layoutApp = MiniAppManifest(
  id: 'layout',
  name: '排版',
  icon: Icons.info_outline,
  activeIcon: Icons.info,
  scopes: {},
  bundlePath: 'test/fixtures/miniapps/layout.js',
  manifestPath: 'test/fixtures/miniapps/layout.manifest.json',
);

/// 调课：after 改课表，全 App 的课跟着变。试改 App 的数据用。
const rescheduleApp = MiniAppManifest(
  id: 'reschedule',
  name: '调课',
  icon: Icons.event_repeat,
  scopes: {'store', 'academic:read'},
  bundlePath: 'test/fixtures/miniapps/reschedule.js',
  manifestPath: 'test/fixtures/miniapps/reschedule.manifest.json',
  changesApp: true,
);

/// 早八：包课表（标出早八、按天看时加一行提醒），after 给 Remi 补一句。试改 App 用。
const earlyApp = MiniAppManifest(
  id: 'early',
  name: '早八',
  icon: Icons.alarm,
  scopes: {'store'},
  bundlePath: 'test/fixtures/miniapps/early.js',
  manifestPath: 'test/fixtures/miniapps/early.manifest.json',
);

/// 餐费预算：整页换掉校园卡页。试接管 App 的整页用。
const cardHomeApp = MiniAppManifest(
  id: 'cardhome',
  name: '餐费预算',
  icon: Icons.restaurant,
  scopes: {'store', 'card:read', 'pages'},
  bundlePath: 'test/fixtures/miniapps/cardhome.js',
  manifestPath: 'test/fixtures/miniapps/cardhome.manifest.json',
  changesApp: true,
);

/// 预约冲突提醒：约空间前核对日程。试拦办理类操作用。
const bookGuardApp = MiniAppManifest(
  id: 'bookguard',
  name: '预约冲突提醒',
  icon: Icons.event_busy,
  scopes: {'store', 'calendar:read'},
  bundlePath: 'test/fixtures/miniapps/bookguard.js',
  manifestPath: 'test/fixtures/miniapps/bookguard.manifest.json',
  changesApp: true,
);
