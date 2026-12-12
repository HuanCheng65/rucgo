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
