/// 开放给迷你应用的包装点与服务写成 TypeScript（miniapps/sdk/points.ts），SDK 从那里引。
///
/// 唯一的来源是 Dart 这边：points.dart 的 [openWrapPoints]、agent_services.dart 的 [openServices]
/// 与下面的 [pluginNamedTypes]。改了以后重新生成：
///   UPDATE_TYPES=1 flutter test test/plugins/plugin_types_test.dart
/// 测试会对照生成的文件，忘了生成 CI 就不过。
///
/// 形状用 capabilities/general/schema.dart 的写法，另认 `{ref: 类型名}`（下面具名的类型）和
/// `{map: 值的形状}`（键是文字的表）。
library;

import 'dart:convert' show jsonEncode;

import 'action_services.dart';
import 'agenda_services.dart';
import 'agent_services.dart';
import 'data_services.dart';
import 'details.dart';
import 'homework.dart' show coursewareShape, homeworkShape;
import 'points.dart';
import 'record_services.dart';
import 'calendar_services.dart' show calendarEventShape;
import 'theme_services.dart' show appColorsShape;
import 'now_services.dart' show givenNowCardShape, nowCardShape;
import 'reminder_services.dart' show reminderItemShape;
import 'replaceable.dart';
import 'ui.dart';

/// 具名的类型：名字 → (说明, 形状)。
final pluginNamedTypes = <String, (String, Object?)>{
  'Lesson': ('日程页的一节课。color 是这门课的颜色，用在 <Box bg={lesson.color}>，里面的字自动用配套的字色。', lessonShape),
  'PromptInput': ('Remi 组提示时的输入。features 是开着的功能（名字对说明）。', promptInputShape),
  'OpeningBlock': (
    '对话开头的一段资料。facts 是里面的各项（编号对内容），写了的，变了只告诉 Remi 变的那几项；不写，整段重发一遍。',
    openingBlockShape,
  ),
  'PromptSection': ('Remi 提示里的一段。', promptSectionShape),
  'CourseMeeting': ('一门课每周的一次上课。', timetableMeetingShape),
  'TimetableCourse': ('课表里的一门课。', timetableCourseShape),
  'TimetableData': ('一个学期的课表。', timetableDataShape),
  'ScheduleItem': ('一条日程。', scheduleItemShape),
  'CardAccountData': ('校园卡余额与状态。', cardAccountShape),
  'TradeItem': ('一笔校园卡流水。', tradeItemShape),
  'DormData': ('宿舍与剩余电量。', dormShape),
  'GradeItem': ('一门课的成绩。', gradeItemShape),
  'ExamItem': ('一场考试。', examItemShape),
  'OpenActivity': ('一个还没结束的活动。', openActivityShape),
  'CanteenPlace': ('一个食堂，或食堂的一层。', canteenPlaceShape),
  'VenueCrowd': ('一处体育场地的人数。', venueCrowdShape),
  'BuildingVacancy': ('一栋教学楼的空教室数。', vacancyShape),
  'FreeRoom': ('一间空着的教室。', freeRoomShape),
  'FeeItem': ('一项缴费。', feeItemShape),
  'EvaluationItem': ('评教的一个批次。', evaluationItemShape),
  'CreditProgress': ('学分进度。', creditsShape),
  'NewsArticle': ('一篇新闻。', newsItemShape),
  'NewsItem': ('资讯订阅里的一条。', newsRowShape),
  'FreeBuilding': ('空闲教室里的一栋楼，某天某个大节的。', freeBuildingShape),
  'FreeRoomItem': ('空闲教室里展开一栋楼后的一间。', freeRoomItemShape),
  'CanteenItem': ('食堂页里的一处：一个食堂，或展开后的一层。', canteenItemShape),
  'ActivityPage': ('一个活动的详情。', activityDetailShape),
  'ActivityScore': ('一条活动积分记录。', activityScoreShape),
  'NoticePage': ('一条学校通知的正文。', noticeDetailShape),
  'OfferedCourse': ('全校开课里的一门课。', offeredCourseShape),
  'CardBill': ('校园卡一个月的账单。', cardBillShape),
  'HallMatter': ('办事大厅的一个事项。', hallMatterShape),
  'TermCalendar': ('这学期的校历。', termCalendarShape),
  'AgendaTodo': ('一件没做完的待办。', agendaTodoShape),
  'AgendaEvent': ('一条日程。', agendaEventShape),
  'GivenTodo': ('应用列进待办的一件事。', givenTodoShape),
  'GivenEvent': ('应用列进日程的一件事。', givenEventShape),
  'CourseDetail': ('点开的一门课；从某一节课点开的带着那一节。', courseDetailShape),
  'ListedNotice': ('一条学校通知。', noticeItemShape),
  'ActivityItem': ('一个校园活动。', activityItemShape),
  'BookingItem': ('图书馆、教室等的一条预约，同 bookings.list。', bookingItemShape),
  'CommunityBooking': ('成长空间的一条预约，同 spaces.mine。', communityBookingShape),
  'ApplicationItem': ('办事大厅的一条申请，同 hall.applications。', applicationItemShape),
  'RepairItem': ('一单报修，同 repair.list。', repairItemShape),
  'MailItem': ('收件箱里的一封邮件，同 mail.list 列出的。', mailItemShape),
  'Homework': ('一项作业。source 是 handin（用户自己添加的要交的材料，用邮件交）或 obe（课程平台上布置的）。', homeworkShape),
  'Courseware': ('课程平台上的一个课件。', coursewareShape),
  'VisitorItem': ('一条访客预约，不含访客电话。', visitorItemShape),
  'CalendarEvent': ('写进系统日历的一条。', calendarEventShape),
  'AppColors': ('全 App 的颜色。', appColorsShape),
  'NowCard': ('「此刻」里的一张卡。', nowCardShape),
  'GivenNowCard': ('应用放进「此刻」的一张卡。', givenNowCardShape),
  'ReminderItem': ('要发的一条提醒。', reminderItemShape),
  'SpaceAction': ('约的或取消的是哪一处空间、哪几段时间。', spaceActionShape),
};

/// 把 `{ref: …}` 换成具名类型的形状（拿来按形状查值）。
Object? resolveShape(Object? shape) => switch (shape) {
  {'ref': final String name} when (shape as Map).length == 1 => resolveShape(pluginNamedTypes[name]!.$2),
  final List<Object?> l => [for (final x in l) resolveShape(x)],
  final Map<String, Object?> m => {for (final e in m.entries) e.key: resolveShape(e.value)},
  _ => shape,
};

const _leaves = {'string', 'number', 'boolean', 'date'};

/// (形状, 可选, 说明)。
(Object?, bool, String?) _field(Object? shape) {
  var optional = false;
  if (shape case final String s when s.endsWith('?')) {
    shape = s.substring(0, s.length - 1);
    optional = true;
  }
  if (shape case {'optional': final inner} when (shape as Map).length == 1) {
    shape = inner;
    optional = true;
  }
  if (shape case final Map<String, Object?> m
      when m.length == 1 && _leaves.contains(m.keys.single) && m.values.single is String) {
    return (m.keys.single, optional, m.values.single! as String);
  }
  return (shape, optional, null);
}

String _ts(Object? shape, String indent) {
  final (s, _, _) = _field(shape);
  return switch (s) {
    null => 'null',
    final String kind => kind == 'date' ? 'string' : kind,
    {'ref': final String name} => name,
    {'list': final item} => switch (_ts(item, indent)) {
      final t when t.contains('|') => '($t)[]',
      final t => '$t[]',
    },
    {'map': final value} => 'Record<string, ${_ts(value, indent)}>',
    {'oneOf': final List<Object?> c} => c.map(jsonEncode).join(' | '),
    final Map<String, Object?> fields => _object(fields, indent),
    _ => 'unknown',
  };
}

String _object(Map<String, Object?> fields, String indent) {
  final b = StringBuffer('{\n');
  for (final MapEntry(:key, :value) in fields.entries) {
    final (_, optional, describe) = _field(value);
    if (describe != null) b.writeln('$indent  /** $describe */');
    b.writeln('$indent  ${_key(key)}${optional ? '?' : ''}: ${_ts(value, '$indent  ')};');
  }
  b.write('$indent}');
  return b.toString();
}

String _key(String k) => RegExp(r'^[A-Za-z_$][\w$]*$').hasMatch(k) ? k : "'$k'";

/// miniapps/sdk/points.ts 的全文。
String pluginTypings() {
  final b = StringBuffer()
    ..writeln('// 由 lib/plugins/plugin_types.dart 生成，不要手改。改了 Dart 那边以后重新生成：')
    ..writeln('//   UPDATE_TYPES=1 flutter test test/plugins/plugin_types_test.dart')
    ..writeln();
  for (final MapEntry(key: name, value: (describe, shape)) in pluginNamedTypes.entries) {
    b
      ..writeln('/** $describe */')
      ..writeln('export interface $name ${_ts(shape, '')}')
      ..writeln();
  }
  b
    ..writeln('/** App 里能改的组件：名字对交给你的数据。名字带版本，数据改了会升版本。 */')
    ..writeln('export interface WrapPoints {');
  void list(Iterable<WrapPoint<Object?>> points) {
    for (final p in points) {
      if (p.describe.isNotEmpty) b.writeln('  /** ${p.describe} */');
      b.writeln("  '${p.name}': ${_ts(p.type, '  ')};");
    }
  }

  list(openWrapPoints);
  b
    ..writeln('}')
    ..writeln()
    ..writeln('/** 列表里的一条、日程页的一块里，能往哪几个位置放东西：写成 <Original.AfterTitle>…</Original.AfterTitle>。 */')
    ..writeln('export interface Places {');
  for (final p in openWrapPoints.whereType<ItemPoint<Object?>>()) {
    b.writeln("  '${p.name}': ${p.places.map((x) => "'${x.label}'").join(' | ')};");
  }
  b
    ..writeln('}')
    ..writeln()
    ..writeln('/** <Original /> 上能改的字段，只改这一处显示的；没列的组件只能整个变淡。 */')
    ..writeln('export interface Edits {');
  for (final p in openWrapPoints.whereType<ItemPoint<Object?>>()) {
    final keys = p.edits.map((k) => "'$k'").join(' | ');
    b.writeln("  '${p.name}': ${keys.isEmpty ? 'never' : keys};");
  }
  b
    ..writeln('}')
    ..writeln()
    ..writeln('/** 能在前后插一手的 App 服务：名字对 [参数, 结果]。 */')
    ..writeln('export interface Services {');
  for (final s in openServices) {
    b
      ..writeln('  /** ${s.describe} */')
      ..writeln("  '${s.name}': [${_ts(s.args, '  ')}, ${_ts(s.result, '  ')}];");
  }
  b
    ..writeln('}')
    ..writeln()
    ..writeln('/** 能用 provide 往里加自己几项的列表：名字对 [参数, 一项]。 */')
    ..writeln('export interface Lists {');
  for (final s in openServices) {
    if (s.given case final given?) b.writeln("  '${s.name}': [${_ts(s.args, '  ')}, ${_ts(given, '  ')}];");
  }
  b
    ..writeln('}')
    ..writeln()
    ..writeln('/** 会改学校系统的操作：名字对 [办什么, 办完的结果]。只能看，改了不起作用。 */')
    ..writeln('export interface Actions {');
  for (final s in openActions) {
    b
      ..writeln('  /** ${s.describe} */')
      ..writeln("  '${s.name}': [${_ts(s.args, '  ')}, ${_ts(s.result, '  ')}];");
  }
  b
    ..writeln('}')
    ..writeln()
    ..writeln('/** replace 能整个代替的自带功能。代替 remi.tools.* 的用 action（always: true）给 Remi 自己的做法，代替 remi.skills.* 的用 skill 写自己的一份。services.*（图标）、today.tiles.*（磁贴）、tabs.*（底栏）是位置，换上的是应用自己的图标、tile() 与首页，不用另写。 */')
    ..writeln('export interface Replaceable {');
  for (final p in replaceablePlugins.values) {
    b
      ..writeln('  /** ${p.describe} */')
      ..writeln("  '${p.id}': true;");
  }
  b.writeln('}');
  return b.toString();
}
