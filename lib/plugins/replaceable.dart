/// 应用能整个代替的自带插件（SDK 的 replace），生成 SDK 类型、检查应用、管理页都照这一份。
library;

import 'dart:ui' show Locale;

import '../l10n/l10n.dart';
import '../agenda/agenda.dart' show AgendaSource;
import '../reminders/reminder_plan.dart' show ReminderKind;
import '../state/agenda.dart' show agendaSourcePrefix;
import '../state/shell_tabs.dart' show builtinShellTabs;
import '../state/today_settings.dart' show NowKind;
import '../ui/entries.dart';
import '../ui/services/features.dart';
import '../ui/today/now_sources.dart' show nowSourcePrefix;
import '../ui/today/tiles/tile_specs.dart';
import 'calendar_services.dart' show calendarPluginPrefix;
import 'reminder_services.dart' show reminderPluginPrefix;

class ReplaceablePlugin {
  const ReplaceablePlugin(this.id, {required this.name, required this.describe, this.chat = false, this.place = false, String? label})
    : label = label ?? '「$name」';

  /// [Plugin.id]。
  final String id;

  /// 给用户看的叫法，接在「代替」后面。
  final String name;

  /// 已经说了在 App 的哪里时的叫法，也接在「代替」后面：服务页里的「考试安排」。
  final String label;

  /// 给写应用的人看的：它做什么，代替以后要自己补上什么。
  final String describe;

  /// 只在用户自己的对话里有（[Plugin.conversations]）：代替它的应用也不进自动任务。
  final bool chat;

  /// 是 App 里的一个位置（图标、磁贴、底栏的一格）：换上的是应用自己的入口，不用应用另写什么。
  final bool place;
}

const openPlugins = [
  ReplaceablePlugin(
    'remi.memory',
    name: 'Remi 的记忆',
    label: '记忆',
    chat: true,
    describe: 'Remi 的记忆：记住、查、删记忆的工具，对话开头的 <memory>，Remi 设置里「记忆」一组。'
        '代替它的应用用 action（always: true）给 Remi 工具，用 after('"'agent.prompt.opening@1'"') 放对话开头的内容，'
        '用 after('"'agent.prompt.session@1'"') 写怎么用。原来记下的内容留着，停用应用就回来。',
  ),
];

/// Remi 的工具，编号是 `remi.tools.` 加工具名（builtin/tool_plugins.dart）。
const _tools = {
  'day_overview': ('查日程', '查某几天的课、日程、考试、预约与待办'),
  'agenda_change': ('改日程与待办', '添加、修改、完成、删除日程与待办'),
  'grades_search': ('查成绩', '查成绩与绩点'),
  'campus_search': ('搜学校网站', '搜学校各网站的通知、规章、办事指南'),
  'web_search': ('搜索互联网', '搜索互联网上的网页与学术论文'),
  'web_fetch': ('读网页', '读网页，下载其中的附件和图片，campus_search 和 web_search 查到的靠它读'),
  'card_overview': ('查校园卡', '查校园卡余额、流水与宿舍电量'),
  'place_search': ('查地点', '查校内外的地点与店铺'),
  'route_plan': ('查路线', '查两地之间的路线与用时'),
  'weather': ('查天气', '查天气'),
  'space_search': ('查可预约的空间', '查研讨室、教室等空间哪些时段空着，space_book 预约时要用它查到的编号'),
  'hall_search': ('查办事事项', '查办事大厅的事项，hall_fill 填表时要用它查到的编号'),
  'hall_status': ('查申请进度', '查已提交的申请与报修的进度'),
  'booking_cancel': ('取消预约', '取消空间预约、活动报名与访客预约'),
  'task_create': ('建自动任务', '建定时或有新记录时运行的自动任务'),
  'task_update': ('修改任务', '修改任务的时间和要求'),
  'task_cancel': ('取消自动任务', '取消自动任务'),
  'build_app': ('做应用', '开始制作迷你应用'),
  'mail_search': ('搜邮件', '搜邮箱里的邮件'),
  'mail_read': ('读邮件', '读一封邮件的正文'),
  'mail_draft': ('写邮件', '起草邮件，由用户发送'),
  'space_book': ('预约空间', '预约空间'),
  'hall_fill': ('填申请表', '填办事大厅的申请表与报修单'),
  'hall_submit': ('提交申请', '提交填好的申请'),
  'activity_join': ('报名活动', '报名校园活动'),
  'course_work': ('查作业与课件', '查课程的作业、作业要求和课件'),
  'degree_progress': ('查学分进度', '查培养方案的学分进度'),
  'finance_overview': ('查缴费与发放', '查缴费、奖助学金与津贴发放'),
  'crowd_now': ('查当前人数', '查食堂与体育场馆此刻的人数'),
  'classroom_free': ('查空闲教室', '查空闲教室'),
  'course_search': ('查全校开课', '查全校开课'),
  'activity_search': ('查校园活动', '查近期活动、已报名的活动与素拓积分'),
  'place_save': ('保存常用地点', '保存用户的常用地点'),
  'visitor_book': ('预约访客', '预约访客入校'),
  'card_loss': ('校园卡挂失', '校园卡挂失与解挂'),
  'evaluation_fill': ('填评教', '填期末评教'),
  'evaluation_submit': ('提交评教', '提交期末评教'),
};

/// Remi 的工具 [tool] 给用户看的名字，如「查空闲教室」；没有登记的为空。
String? remiToolName(String tool) => _tools[tool]?.$1;

const _skills = {
  'visitor-entry': '预约访客入校',
  'course-evaluation': '期末评教',
  'task-events': '筛选新记录',
  'office-files': '制作 Word、PPT、Excel',
};

/// App 里的位置：换上的是应用自己的图标、磁贴、页面。
Iterable<ReplaceablePlugin> _places() sync* {
  final l10n = lookupL10n(const Locale('zh'));
  for (final f in builtinFeatures) {
    final name = f.label(l10n);
    yield ReplaceablePlugin('$servicePluginPrefix${f.id}', name: '服务页的「$name」', label: '「$name」', describe: '服务页的图标「$name」。', place: true);
  }
  for (final t in builtinTiles.where(tileReplaceable)) {
    final name = t.label(l10n);
    yield ReplaceablePlugin(
      '$tilePluginPrefix${t.id}',
      name: '今天页的「$name」磁贴',
      label: '「$name」磁贴',
      describe: '今天页的磁贴「$name」，最大 ${t.max.$1}×${t.max.$2}。',
      place: true,
    );
  }
  for (final t in builtinShellTabs) {
    yield ReplaceablePlugin('$tabPluginPrefix${t.id}', name: '底栏的「${t.label}」', label: '「${t.label}」', describe: '底栏的一格「${t.label}」。', place: true);
  }
}

/// 各类提醒：代替以后 App 不再发这一类，由应用自己用 notify 发。
const _reminders = {
  ReminderKind.classes: '上课',
  ReminderKind.reservations: '预约',
  ReminderKind.activities: '活动',
  ReminderKind.balance: '余额',
  ReminderKind.power: '电量',
  ReminderKind.grades: '新成绩',
  ReminderKind.applications: '申请',
  ReminderKind.exams: '考试',
  ReminderKind.events: '日程',
  ReminderKind.todos: '待办',
  ReminderKind.homework: '新作业',
  ReminderKind.courseware: '新课件',
  ReminderKind.library: '图书到期',
};

/// 日程、待办的来源，系统日历写的几类。
const _sources = {
  '$agendaSourcePrefix${AgendaSource.exams}': ('日程里的考试', "日程页里的考试。代替以后用 provide('agenda.events@1') 自己列。"),
  '$agendaSourcePrefix${AgendaSource.bookings}': ('日程里的预约', "日程页里的预约。代替以后用 provide('agenda.events@1') 自己列。"),
  '$agendaSourcePrefix${AgendaSource.evaluation}': ('待办里的评教', "待办里的评教。代替以后用 provide('agenda.todos@1') 自己列。"),
  '$agendaSourcePrefix${AgendaSource.fees}': ('待办里的缴费', "待办里的欠费。代替以后用 provide('agenda.todos@1') 自己列。"),
  '$agendaSourcePrefix${AgendaSource.repair}': ('待办里的报修', "待办里的报修。代替以后用 provide('agenda.todos@1') 自己列。"),
  '$agendaSourcePrefix${AgendaSource.handin}': ('待办里要交的材料', "待办里要交的材料。代替以后用 provide('agenda.todos@1') 自己列。"),
  '$agendaSourcePrefix${AgendaSource.obe}': ('待办里的作业', "待办里 UniCourse+ 的作业。代替以后用 provide('agenda.todos@1') 自己列。"),
  '${calendarPluginPrefix}courses': ('系统日历里的课', "写进系统日历的课。代替以后不再写，要写的用 provide('agenda.events@1') 列。"),
  '${calendarPluginPrefix}exams': ('系统日历里的考试', "写进系统日历的考试。代替以后不再写，要写的用 provide('agenda.events@1') 列。"),
};

/// 今天页「此刻」里的各类，代替以后用 provide('today.now@1') 说自己的。
const _now = {
  NowKind.classes: '下一节课',
  NowKind.reservations: '今天的预约',
  NowKind.exams: '考试',
  NowKind.evaluation: '评教',
  NowKind.applications: '申请结果',
  NowKind.money: '余额与电量不足',
  NowKind.visitors: '访客',
  NowKind.repairs: '报修进度',
  NowKind.library: '图书到期',
  NowKind.hospital: '校医院的挂号',
};

/// 应用能整个代替的全部。
final replaceablePlugins = <String, ReplaceablePlugin>{
  for (final p in [
    ...openPlugins,
    for (final MapEntry(:key, value: (name, describe)) in _tools.entries)
      ReplaceablePlugin(
        'remi.tools.$key',
        name: 'Remi 的「$name」工具',
        label: '「$name」工具',
        describe: 'Remi 的工具：$describe。',
        chat: key == 'build_app' || key.startsWith('mail_'),
      ),
    for (final MapEntry(:key, :value) in _skills.entries)
      ReplaceablePlugin('remi.skills.$key', name: 'Remi 的「$value」做法说明', label: '「$value」做法说明', describe: 'Remi 的做法说明：$value。'),
    ..._places(),
    for (final MapEntry(:key, value: (name, describe)) in _sources.entries) ReplaceablePlugin(key, name: name, label: name, describe: describe),
    for (final MapEntry(key: kind, value: name) in _now.entries)
      ReplaceablePlugin(
        '$nowSourcePrefix${kind.name}',
        name: '「此刻」里的$name',
        label: '「此刻」里的$name',
        describe: "今天页「此刻」里的$name。代替以后用 provide('today.now@1') 说自己的。",
      ),
    for (final MapEntry(key: kind, value: name) in _reminders.entries)
      ReplaceablePlugin(
        '$reminderPluginPrefix${kind.name}',
        name: '$name提醒',
        describe: '$name提醒：代替以后 App 不再发，由应用用 notify 自己发。',
      ),
  ])
    p.id: p,
};
