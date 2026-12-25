import '../../agenda/agenda.dart';
import '../../handin/handin.dart';
import '../../state/obe.dart' show ObeWork, obeTodoId;
import '../../systems/obe/obe.dart';
import '../assistant_data.dart';
import '../attachments.dart' show RemoteFile;
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'agenda.dart';
import 'format.dart';

/// 本学期各门课的作业与课件。与「我的课程」页同一份：课程平台 OBE 上的，加上用户自己添加的要交的材料。
class CourseWorkTool extends AgentTool {
  const CourseWorkTool();

  /// 一门课最多列几个课件，新的在前。
  static const fileCount = 30;

  /// 作业要求最多给多少字。
  static const _textLength = 1200;

  @override
  String get name => 'course_work';

  @override
  String get returns =>
      '{courses: string[], homework: {id?: string, title: string, course?: string, status: "未交"|"已截止，未交"|"已交", '
      'due?: string, requirement?: string, attachments?: {id: string, name: string}[], source: "OBE"|"用户添加"}[], '
      'files?: {id: string, name: string, uploaded?: string}[], obe?: string, unavailable?: object[]}（homework 按截止时间排；obe 是 OBE 没有接入时的说明）';

  @override
  String get description => '''
查询本学期课程的作业和课件，数据来自课程平台 OBE 和用户自己添加的作业。
- course：课程名。传入时返回这门课的全部作业、作业要求和课件；不传时返回各门课没有交的作业。
作业附件和课件只列出名称和编号（f_），需要查看时用 web_fetch 下载。
只有部分老师使用 OBE。没有查到作业时写「没有查到作业」，不写「没有作业」。
有 id 的作业，用户说已经交了，可以用 agenda_change 标为完成。作业在「我的课程」中提交，不能代交。''';

  @override
  Map<String, Object?> get parameters => const {
        'type': 'object',
        'properties': {
          'course': {'type': 'string', 'description': '课程名，可以只写一部分'},
        },
      };

  @override
  Set<String> get sites => const {Sites.obe};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) => CourseWorkTopic(args.string('course')?.trim());

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final asked = args.string('course')?.trim() ?? '';
    final all = await context.data.courseWork();
    final names = {
      for (final c in all.courses) c.name,
      for (final m in all.matched) m.course.name,
      for (final h in all.handins) ?h.course?.title,
    };
    final wanted = asked.isEmpty ? names : {for (final n in names) if (_matches(n, asked)) n};
    if (asked.isNotEmpty && wanted.isEmpty && all.failed.isEmpty) {
      throw ToolArgumentError('没有找到课程「$asked」。本学期的课程：${names.isEmpty ? '没有查到' : names.join('、')}');
    }

    // 待办里有的交出编号，说交过了就能接着标。
    final open = await _openTodos(context.data);
    final items = <String, ViewItem>{};
    final rows = <({DateTime? due, String? id, Map<String, Object?> data})>[];
    void add(String todo, TodoDue? due, Map<String, Object?> Function(String? id) data) {
      String? id;
      if (open[todo] case final t?) {
        final d = describeTodo(t, context);
        items[id = d.id] = d.item;
      }
      rows.add((due: due?.deadline, id: id, data: data(id)));
    }

    for (final w in all.works) {
      if (!wanted.contains(w.course.name) || (asked.isEmpty && !w.open(context.now))) continue;
      add(obeTodoId(w.id), w.due, (id) => _obe(w, id, context, full: asked.isNotEmpty));
    }
    for (final h in all.handins) {
      if (asked.isEmpty ? h.done : !wanted.contains(h.course?.title)) continue;
      add('${AgendaSource.handin}:${h.id}', h.due, (id) => _handin(h, id, context.now, full: asked.isNotEmpty));
    }
    rows.sort((a, b) => switch ((a.due, b.due)) {
          (final x?, final y?) => x.compareTo(y),
          (null, null) => 0,
          (null, _) => 1,
          _ => -1,
        });

    final files = [
      if (asked.isNotEmpty)
        for (final m in all.matched)
          if (wanted.contains(m.course.name)) ...m.content.documents,
    ];
    final ids = [for (final r in rows) ?r.id];
    return ToolOutput(
      items: items,
      data: {
        if (ids.isNotEmpty) 'view': viewLine(ViewLayout.list, ids, title: '作业'),
        'courses': wanted.toList(),
        'homework': [for (final r in rows) r.data],
        if (files.isNotEmpty)
          'files': [
            for (final f in files.take(fileCount)) {..._file(f, context), if (f.at case final at?) 'uploaded': ymd(at)},
          ],
        if (files.length > fileCount) 'files_more': files.length - fileCount,
        if (!all.connected) 'obe': '用户没有登录 OBE，查不到老师在 OBE 上布置的作业。请用户在「我的课程」登录 OBE，回答里放 <open to="myCourses"/>。',
        if (all.failed.isNotEmpty)
          'unavailable': [
            for (final MapEntry(:key, :value) in all.failed.entries)
              value is ObeSignInRequired
                  ? {'what': key, 'reason': _signInAgain}
                  : failureEntry(key, value),
          ],
      },
      counts: {DataKind.homework: rows.length},
      missing: {if (all.failed.isNotEmpty) DataKind.homework},
    );
  }

  static bool _matches(String name, String asked) {
    final a = name.replaceAll(' ', '').toLowerCase(), b = asked.replaceAll(' ', '').toLowerCase();
    return a.contains(b) || b.contains(a);
  }

  static Future<Map<String, AgendaTodo>> _openTodos(AssistantData data) async {
    try {
      return {for (final t in (await data.agendaTodos()).open) t.id: t};
    } on Object {
      // 只少了编号，作业照样列。
      return const {};
    }
  }

  static String _status({required bool done, required bool past}) => done
      ? '已交'
      : past
          ? '已截止，未交'
          : '未交';

  static String _due(DateTime at, {bool time = true}) => '${ymd(at)}（${weekdayName(at)}）${time ? ' ${hm(at)}' : ''}';

  static String _text(String text) => text.length <= _textLength ? text : '${text.substring(0, _textLength)}……';

  static const _signInAgain = 'OBE 需要重新登录。请用户在「我的课程」登录，回答里放 <open to="myCourses"/>。';

  static Map<String, Object?> _file(ObeFile file, ToolContext context) => {
        'id': context.refs.put(
          'f',
          'obe:${file.path}/${file.id}',
          RemoteFile(
            name: file.name,
            save: (path) async {
              try {
                await context.data.courseFile(file, path);
              } on ObeSignInRequired {
                throw const ToolUnavailable(_signInAgain);
              }
            },
          ),
        ),
        'name': file.name,
      };

  static Map<String, Object?> _obe(ObeWork w, String? id, ToolContext context, {required bool full}) => {
        'id': ?id,
        'title': w.homework.title,
        'course': w.course.name,
        'status': _status(done: w.done, past: w.past(context.now)),
        if (w.marked) 'marked_by_user': true,
        if (w.homework.due case final due?) 'due': _due(due),
        if (full && w.homework.text.isNotEmpty) 'requirement': _text(w.homework.text),
        if (full && w.homework.files.isNotEmpty) 'attachments': [for (final f in w.homework.files) _file(f, context)],
        'source': 'OBE',
      };

  static Map<String, Object?> _handin(Handin h, String? id, DateTime now, {required bool full}) => {
        'id': ?id,
        'title': h.title,
        'course': ?h.course?.title,
        'status': _status(done: h.done, past: h.due?.deadline.isBefore(now) ?? false),
        if (h.due case final due?) 'due': _due(due.at ?? due.date, time: due.at != null),
        if (full) 'requirement': ?switch (h.origin?.quote) { final q? => _text(q), null => null },
        'source': '用户添加',
      };
}
