/// 作业与课件交给应用的样子：课程里的每一条、作业的那一页、新作业与新课件的事件，说的是同一套字段。
///
/// 作业有两种来处：用户自己添加的要交的材料（用邮件交），课程平台 OBE 上布置的。编号与待办里的一样。
library;

import '../agenda/agenda.dart';
import '../capabilities/campus/common.dart' show local;
import '../courses/my_course.dart';
import '../handin/handin.dart';
import '../state/handin.dart' show handinTodoId;
import '../state/obe.dart' show ObeWork, obeTodoId;
import '../systems/obe/obe.dart' show ObeFile, ObeHomework;
import 'agenda_services.dart' show dueJson;
import 'ui.dart';

class HomeworkProps {
  const HomeworkProps({
    required this.id,
    required this.title,
    required this.source,
    required this.done,
    this.course,
    this.due,
    this.text,
  });

  HomeworkProps.handin(Handin h)
    : this(
        id: handinTodoId(h.id),
        title: h.title,
        source: AgendaSource.handin,
        done: h.done,
        course: h.course,
        due: h.due,
        text: h.origin?.quote,
      );

  HomeworkProps.obe(ObeWork w)
    : this(
        id: obeTodoId(w.id),
        title: w.homework.title,
        source: AgendaSource.obe,
        done: w.done,
        course: w.course.link,
        due: w.due,
        text: w.homework.text.isEmpty ? null : w.homework.text,
      );

  final String id;
  final String title;

  /// [AgendaSource.handin] 或 [AgendaSource.obe]。
  final String source;
  final bool done;
  final AgendaLink? course;
  final TodoDue? due;

  /// 要求的原文。
  final String? text;
}

/// 平台上一门课的一个课件。
typedef CoursewareProps = ({MyCourse course, String obeCourse, ObeFile file});

/// 课表里那门课的编号，同 timetable()。只在课程平台上有的课没有。
String? timetableCourse(AgendaLink? link) {
  final prefix = courseId('');
  if (link == null || !link.to.startsWith(prefix)) return null;
  final id = link.to.substring(prefix.length);
  return id.startsWith('obe:') ? null : id;
}

Object? _homework(HomeworkProps h) => {
  'id': h.id,
  'title': h.title,
  'source': h.source,
  'course': ?h.course?.title,
  'courseId': ?timetableCourse(h.course),
  'due': dueJson(h.due),
  'done': h.done,
};

/// 作业的那一页：多了要求的原文。
Object? homeworkPageJson(HomeworkProps h) => {..._homework(h)! as Map<String, Object?>, 'text': ?h.text};

String _fileId(String obeCourse, ObeFile f) => '$obeCourse-${f.id}';

Object? _file(CoursewareProps f) => {
  'id': _fileId(f.obeCourse, f.file),
  'name': f.file.name,
  'course': f.course.name,
  'courseId': ?timetableCourse(f.course.link),
  'at': ?switch (f.file.at) { final at? => local(at), null => null },
};

/// 事件 homework 交出去的字段。
Map<String, Object?> homeworkEvent(MyCourse course, String obeCourse, ObeHomework h) => {
  'homeworkId': obeTodoId('$obeCourse-${h.id}'),
  'title': h.title,
  'course': course.name,
  'courseId': timetableCourse(course.link),
  'due': homeworkDue(h),
};

String? homeworkDue(ObeHomework h) => h.due == null ? null : local(h.due!);

/// 事件 courseware 交出去的字段。
Map<String, Object?> coursewareEvent(CoursewareProps f) => {
  'fileId': _fileId(f.obeCourse, f.file),
  'name': f.file.name,
  'course': f.course.name,
  'courseId': timetableCourse(f.course.link),
};

const _course = {'optional': {'string': '课程名；不属于哪门课时没有'}};
const _courseId = {'optional': {'string': '哪门课，同 timetable() 里课的 id；课表里没有这门课时没有'}};

const homeworkShape = {
  'id': {'string': '同 todos.list 的 id，也交给 openPage(\'homework\', { id })'},
  'title': 'string',
  'source': {
    'oneOf': ['handin', 'obe'],
  },
  'course': _course,
  'courseId': _courseId,
  'due': {'optional': {'string': '截止，YYYY-MM-DDTHH:mm:ss，或只有日期 YYYY-MM-DD；没有截止为 null'}},
  'done': {'boolean': '交了，或用户标为已交'},
  'text': {'optional': {'string': '要求的原文，只在作业的那一页给'}},
};

const coursewareShape = {
  'id': 'string',
  'name': {'string': '文件名'},
  'course': {'string': '课程名'},
  'courseId': _courseId,
  'at': {'optional': {'string': '什么时候上传的，YYYY-MM-DDTHH:mm:ss'}},
};

const homeworkType = {'ref': 'Homework'};

const homeworkItem = ItemPoint<HomeworkProps>(
  'courses.homework@1',
  toJson: _homework,
  type: homeworkType,
  describe: '「我的课程」与每门课里的一项作业：没交的、已截止的、交了的。待办页、日程页里的那条见 agenda.todo@1。',
  edits: ['title'],
);

const coursewareItem = ItemPoint<CoursewareProps>(
  'courses.file@1',
  toJson: _file,
  type: {'ref': 'Courseware'},
  describe: '一门课里的一个课件（课程平台上的）。',
  edits: ['name'],
);

const homeworkDetail = SlotPoint<HomeworkProps>(
  'courses.homework.detail@1',
  place: SlotPlace.page,
  toJson: homeworkPageJson,
  type: homeworkType,
  describe: '一项作业的页面：自己添加的要交的材料、课程平台上的作业都是它，加在页面最后。',
);

const homeworkSamples = [
  {
    'id': 'obe:2025aaaa-31', 'title': '大作业', 'source': 'obe', 'course': '并行计算', 'courseId': '2025PC01',
    'due': '2026-01-10T23:59:00', 'done': false, 'text': '实现三类算子，提交实验报告和源代码。',
  },
  {'id': 'handin:hd_1', 'title': '创新项目报名', 'source': 'handin', 'due': null, 'done': true},
];

const coursewareSamples = [
  {
    'id': '2025aaaa-7', 'name': '第 7 讲 调度.pdf', 'course': '并行计算', 'courseId': '2025PC01',
    'at': '2026-01-05T21:00:00',
  },
];
