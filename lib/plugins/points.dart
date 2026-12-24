/// App 里开放给插件包的界面组件（包装点）。每个点定好交给插件的数据长什么样，带版本；
/// 改了字段要升版本，旧版本按需保留。
library;

import 'package:flutter/foundation.dart' show ValueListenable, VoidCallback;

import '../capabilities/campus/common.dart' show ymd;
import '../design/tokens.dart' show CoursePalette;
import 'blocks.dart';
import 'details.dart';
import 'homework.dart';
import 'ui.dart';

/// 日程页的一节课。
class LessonProps {
  const LessonProps({
    required this.name,
    required this.room,
    required this.teachers,
    required this.weekday,
    required this.fromPeriod,
    required this.toPeriod,
    this.course,
    this.code,
    this.date,
    this.week,
    this.tint,
  });

  final String name;
  final String room;
  final String teachers;

  /// 1 是星期一。
  final int weekday;
  final int fromPeriod;
  final int toPeriod;

  /// 课表里那门课的编号，与 data.timetable@1 里的 id 一样；门户有、课表里没有的课为 null。
  final String? course;
  final String? code;

  /// 哪一天的、第几周；推不出日期的课表没有。
  final DateTime? date;
  final int? week;

  /// 这门课用色板里的第几个。
  final int? tint;
}

Object? _lessonJson(LessonProps p) => {
  'name': p.name,
  'room': p.room,
  'teachers': p.teachers,
  'weekday': p.weekday,
  'fromPeriod': p.fromPeriod,
  'toPeriod': p.toPeriod,
  'course': ?p.course,
  'code': ?p.code,
  'date': ?_ymd(p.date),
  'week': ?p.week,
  if (p.tint case final tint?) 'color': 'course$tint',
};

String? _ymd(DateTime? d) => d == null ? null : ymd(d);

Object? _none(void _) => null;

/// [LessonProps] 交给插件的样子。
final lessonShape = {
  'name': {'string': '课程名'},
  'room': {'string': '教室，没有时是空的'},
  'teachers': {'string': '老师，几位之间用顿号隔开'},
  'weekday': {'number': '星期几，1 是星期一'},
  'fromPeriod': {'number': '从第几节'},
  'toPeriod': {'number': '到第几节'},
  'course': {'optional': {'string': '是哪门课，同 timetable() 与 data.timetable@1 里课的 id，每周都一样；课表里没有这门课时没有'}},
  'code': {'optional': {'string': '课程代码'}},
  'date': {'optional': {'string': '哪一天的课，YYYY-MM-DD；认一节课用 course + date + fromPeriod'}},
  'week': {'optional': {'number': '第几周'}},
  'color': {
    'optional': {
      'oneOf': [for (var i = 0; i < CoursePalette.count; i++) 'course$i'],
    },
  },
};

const _lesson = {'ref': 'Lesson'};

/// 日程页的一节课：三栏里的一块、展开当天后的一条都是它。
const agendaLesson = ItemPoint<LessonProps>(
  'agenda.lesson@1',
  toJson: _lessonJson,
  type: _lesson,
  describe: '日程页的一节课，三栏里的一块、展开当天后的一条都是它。三栏里的一块约三分之一屏宽，加的东西要短。',
  edits: ['name', 'room', 'teachers', 'color'],
  corner: true,
);

/// Remi 设置里一个空插槽：插件往里放自己的设置分组。
const remiSettings = SlotPoint<void>('remi.settings@1', toJson: _none, describe: 'Remi 设置里的一个空位：放这个应用自己的一组设置。');

/// App 的各个整页。编号与服务页的功能（ui/services/features.dart）、`page.open` 的一致，只有日程页在
/// 那两处仍叫 timetable（已发布的应用在用）。
/// 打开页面都要经它们的 [PagePoint.of]，test/plugins/pages_test.dart 查有没有漏的。
///
/// 付款码不在里面：付款对谁都不开放。
/// 设置页不在里面：插件把别的页面换坏了，用户总要有一处原样的地方能停用它。
abstract final class AppPages {
  static const today = PlainPage('page.today@1', describe: '今天页。');
  static const services = PlainPage('page.services@1', describe: '服务页。');
  static const agenda = PlainPage('page.agenda@1', describe: '日程页：课程、考试、预约与自己添加的日程。');
  static const todos = PlainPage('page.todos@1', describe: '待办页。');
  static const myCourses = PlainPage('page.myCourses@1', describe: '我的课程页。');
  static const mail = PlainPage('page.mail@1', describe: '邮件页（收件箱）。');
  static const grades = PlainPage('page.grades@1', describe: '成绩页。');
  static const exams = PlainPage('page.exams@1', describe: '考试安排页。');
  static const evaluation = PlainPage('page.evaluation@1', describe: '评教页。');
  static const courseSearch = PlainPage('page.courseSearch@1', describe: '全校开课查询页。');
  static const freeRooms = PlainPage('page.freeRooms@1', describe: '空教室页。');
  static const creditProgress = PlainPage('page.creditProgress@1', describe: '学分进度页。');
  static const card = PlainPage('page.card@1', describe: '校园卡页。');
  static const trades = PlainPage('page.trades@1', describe: '校园卡流水页。');
  static const bill = PlainPage('page.bill@1', describe: '校园卡账单页。');
  static const power = PlainPage('page.power@1', describe: '宿舍电费页。');
  static const repair = PlainPage('page.repair@1', describe: '报修页。');
  static const canteen = PlainPage('page.canteen@1', describe: '食堂人流页。');
  static const booking = PlainPage('page.booking@1', describe: '空间预约页。');
  static const sports = PlainPage('page.sports@1', describe: '体育场馆页。');
  static const reservations = PlainPage('page.reservations@1', describe: '我的预约页。');
  static const notices = PlainPage('page.notices@1', describe: '学校通知页。');
  static const news = PlainPage('page.news@1', describe: '新闻页。');
  static const activities = PlainPage('page.activities@1', describe: '活动页。');
  static const hall = PlainPage('page.hall@1', describe: '办事大厅页。');
  static const applications = PlainPage('page.applications@1', describe: '我的申请页。');
  static const visitor = PlainPage('page.visitor@1', describe: '访客预约页。');
  static const library = PlainPage('page.library@1', describe: '图书馆页：在借的书、续借与检索。');
  static const hospital = PlainPage('page.hospital@1', describe: '校医院页：挂号与就诊记录。');
  static const fees = PlainPage('page.fees@1', describe: '缴费页。');
  static const income = PlainPage('page.income@1', describe: '收入发放页。');
  static const reserveHall = PagePoint<int>(
    'page.spaces.hall@1',
    toJson: _hallJson,
    type: {'hall': {'number': '大厅编号，成长空间是 3'}},
    describe: '办事大厅里一处预约大厅的房间列表（成长空间等）。',
  );
  static const reserveRoom = PagePoint<int>(
    'page.spaces.room@1',
    toJson: _roomJson,
    type: {'room': {'number': '房间编号'}},
    describe: '预约大厅里一间房的预约页。',
  );
  static const hallApply = PagePoint<int>(
    'page.hall.apply@1',
    toJson: _matterJson,
    type: {'matter': {'number': '事项编号，同 hall.matters.search 的 id'}},
    describe: '办事大厅一个事项的申请表。',
  );

  /// 作业的两种页面。原来的内容读出来才知道是哪一项，所以由页面自己包，不在打开它的地方包。
  static const handin = PagePoint<HomeworkProps>(
    'page.handin@1',
    toJson: homeworkPageJson,
    type: homeworkType,
    describe: '一项要交的材料：选文件、核对邮件、发送。只加内容用 courses.homework.detail@1。',
  );
  static const homework = PagePoint<HomeworkProps>(
    'page.homework@1',
    toJson: homeworkPageJson,
    type: homeworkType,
    describe: '课程平台上的一项作业：要求、附件、交没交。只加内容用 courses.homework.detail@1。',
  );

  /// Remi 的对话页。
  static const remi = PagePoint<RemiPageProps>(
    'page.remi@1',
    toJson: _remiJson,
    type: {'active': {'boolean': '用户正看着这一页'}, 'task': {'optional': {'string': '自动任务的编号；主对话没有'}}},
    describe: 'Remi 的对话页。',
  );

  static const all = <PagePoint<Object?>>[
    today, services, agenda, todos, myCourses, mail, grades, exams, evaluation, courseSearch, freeRooms, creditProgress, card, trades, bill, power, repair, canteen, booking, sports, reservations, notices, news, activities, hall, applications, visitor, hospital, library, fees, income,
    reserveHall, reserveRoom, hallApply, handin, homework, remi,
  ];
}

Object? _hallJson(int id) => {'hall': id};
Object? _roomJson(int id) => {'room': id};
Object? _matterJson(int id) => {'matter': id};
Object? _remiJson(RemiPageProps p) => {'active': p.active, 'task': ?p.task};

/// Remi 对话页拿到的东西。
class RemiPageProps {
  const RemiPageProps({required this.active, required this.openCard, required this.openTimetable, this.task, this.listenRequests});

  final bool active;
  final String? task;
  final VoidCallback openCard;
  final VoidCallback openTimetable;

  /// 每加一次就开始轻点录音（读屏在圆钮上选了「语音提问」）。
  final ValueListenable<int>? listenRequests;
}

bool isPagePoint(String name) => name.startsWith('page.');

/// 底栏右边 Remi 圆钮里的样子（玻璃和按压、长按录音由 App 管）。
const remiButton = WrapPoint<RemiButtonProps>(
  'remi.button@1',
  toJson: _buttonJson,
  type: {'listening': {'boolean': '正在录音'}},
  describe: '底栏右边 Remi 圆钮里的样子，38 见方。点按、长按录音由 App 管。',
);

class RemiButtonProps {
  const RemiButtonProps({required this.listening});

  final bool listening;
}

Object? _buttonJson(RemiButtonProps p) => {'listening': p.listening};

/// 底栏上方的空位，跟着底栏一起让开。
const aboveBar = SlotPoint<AboveBarProps>(
  'shell.above-bar@1',
  toJson: _aboveJson,
  type: {'tab': {'string': '当前那一格：today、services、card 等'}},
  describe: '底栏上方的一个空位（Remi 页没有），放一小条要用户看见的东西，没有就返回 null。会盖住页面内容，用完收起。',
);

class AboveBarProps {
  const AboveBarProps({required this.tab});

  final String tab;
}

Object? _aboveJson(AboveBarProps p) => {'tab': p.tab};

/// 开放给迷你应用包的界面组件。SDK 里的 WrapPoints 由它生成（plugin_types.dart）。
final openWrapPoints = <WrapPoint<Object?>>[
  agendaLesson, remiSettings, remiButton, aboveBar,
  ...dataBlocks, ...listItems, ...detailSlots, ...AppPages.all,
];

/// 开放给迷你应用包的界面组件的名字。
final miniAppWrapPoints = {for (final p in openWrapPoints) p.name};

/// 检查模式（rucgo check）试画 wrap 用的样例数据：每个包装点几份。整页只有一份，没列在 [_pageSamples] 里的不带数据。
final wrapSamples = <String, List<Object?>>{
  for (final p in AppPages.all) p.name: [_pageSamples[p.name]],
  AppPages.handin.name: homeworkSamples,
  AppPages.homework.name: homeworkSamples,
  agendaLesson.name: [_earlyLesson, _lateLesson],
  ...dataBlockSamples,
  ...detailSamples,
  'remi.settings@1': [null],
  'remi.button@1': [{'listening': false}, {'listening': true}],
  'shell.above-bar@1': [{'tab': 'today'}],
};

const _earlyLesson = {
  'name': '机器学习',
  'room': '公共教学一楼1201',
  'teachers': '王老师',
  'weekday': 1,
  'fromPeriod': 1,
  'toPeriod': 2,
  'course': '2025ML01',
  'code': 'ML101',
  'date': '2026-03-02',
  'week': 1,
  'color': 'course3',
};

const _lateLesson = {
  'name': '数据库系统概论',
  'room': '',
  'teachers': '李老师、张老师',
  'weekday': 3,
  'fromPeriod': 7,
  'toPeriod': 9,
  'color': 'course11',
};

const _pageSamples = <String, Object?>{
  'page.spaces.hall@1': {'hall': 3},
  'page.spaces.room@1': {'room': 1},
  'page.hall.apply@1': {'matter': 1},
  'page.remi@1': {'active': true},
};
