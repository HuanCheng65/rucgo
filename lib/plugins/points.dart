/// App 里开放给插件包的界面组件（包装点）。每个点定好交给插件的数据长什么样，带版本；
/// 改了字段要升版本，旧版本按需保留。
library;

import 'ui.dart';

/// 一节课：课表周网格上的一块、按天看的一行用同一份数据。
class LessonProps {
  const LessonProps({
    required this.name,
    required this.room,
    required this.teachers,
    required this.weekday,
    required this.fromPeriod,
    required this.toPeriod,
  });

  final String name;
  final String room;
  final String teachers;

  /// 1 是星期一。
  final int weekday;
  final int fromPeriod;
  final int toPeriod;
}

Object? _lessonJson(LessonProps p) => {
  'name': p.name,
  'room': p.room,
  'teachers': p.teachers,
  'weekday': p.weekday,
  'fromPeriod': p.fromPeriod,
  'toPeriod': p.toPeriod,
};

Object? _none(void _) => null;

/// 课表周网格上的一块课。地方小，插件加东西要放得下。
const timetableBlock = WrapPoint<LessonProps>('timetable.block@1', toJson: _lessonJson);

/// 按天看时的一节课。
const timetableLesson = WrapPoint<LessonProps>('timetable.lesson@1', toJson: _lessonJson);

/// Remi 设置里一个空插槽：插件往里放自己的设置分组。
const remiSettings = WrapPoint<void>('remi.settings@1', toJson: _none);

/// 开放给迷你应用包的界面组件（SDK 里的 WrapPoints 要与它一致）。
const miniAppWrapPoints = {'timetable.block@1', 'timetable.lesson@1', 'remi.settings@1'};

/// 开放给迷你应用 after / before 的服务（SDK 里的 Services 要与它一致）。
const miniAppHookServices = {'agent.prompt.session@1', 'agent.prompt.turn@1'};

/// 检查模式（rucgo check）试画 wrap 用的样例数据：每个包装点几份。
const wrapSamples = <String, List<Object?>>{
  'timetable.block@1': [_earlyLesson, _lateLesson],
  'timetable.lesson@1': [_earlyLesson, _lateLesson],
  'remi.settings@1': [null],
};

const _earlyLesson = {
  'name': '机器学习',
  'room': '公共教学一楼1201',
  'teachers': '王老师',
  'weekday': 1,
  'fromPeriod': 1,
  'toPeriod': 2,
};

const _lateLesson = {
  'name': '数据库系统概论',
  'room': '',
  'teachers': '李老师、张老师',
  'weekday': 3,
  'fromPeriod': 7,
  'toPeriod': 9,
};
