/// 应用能整个代替的自带插件（SDK 的 replace），生成 SDK 类型、检查应用、管理页都照这一份。
library;

class ReplaceablePlugin {
  const ReplaceablePlugin(this.id, {required this.name, required this.describe, this.chat = false});

  /// [Plugin.id]。
  final String id;

  /// 给用户看的叫法，接在「代替」后面。
  final String name;

  /// 给写应用的人看的：它做什么，代替以后要自己补上什么。
  final String describe;

  /// 只在用户自己的对话里有（[Plugin.conversations]）：代替它的应用也不进自动任务。
  final bool chat;
}

const openPlugins = [
  ReplaceablePlugin(
    'remi.memory',
    name: 'Remi 的记忆',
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
  'campus_read': ('读学校网页', '读学校网页与附件的正文，campus_search 查到的靠它读'),
  'card_overview': ('查校园卡', '查校园卡余额、流水与宿舍电量'),
  'place_search': ('查地点', '查校内外的地点与店铺'),
  'route_plan': ('查路线', '查两地之间的路线与用时'),
  'weather': ('查天气', '查天气'),
  'space_search': ('查可预约的空间', '查研讨室、教室等空间哪些时段空着，space_book 预约时要用它查到的编号'),
  'hall_search': ('查办事事项', '查办事大厅的事项，hall_fill 填表时要用它查到的编号'),
  'hall_status': ('查申请进度', '查已提交的申请与报修的进度'),
  'booking_cancel': ('取消预约', '取消空间预约、活动报名与访客预约'),
  'task_create': ('建自动任务', '建定时或有新记录时运行的自动任务'),
  'task_cancel': ('取消自动任务', '取消自动任务'),
  'build_app': ('做应用', '开始制作迷你应用'),
  'mail_search': ('搜邮件', '搜邮箱里的邮件'),
  'mail_read': ('读邮件', '读一封邮件的正文'),
  'mail_draft': ('写邮件', '起草邮件，由用户发送'),
  'space_book': ('预约空间', '预约空间'),
  'hall_fill': ('填申请表', '填办事大厅的申请表与报修单'),
  'hall_submit': ('提交申请', '提交填好的申请'),
  'activity_join': ('报名活动', '报名校园活动'),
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

const _skills = {
  'visitor-entry': '预约访客入校',
  'course-evaluation': '期末评教',
  'task-events': '筛选新记录',
};

/// 应用能整个代替的全部。
final replaceablePlugins = <String, ReplaceablePlugin>{
  for (final p in [
    ...openPlugins,
    for (final MapEntry(:key, value: (name, describe)) in _tools.entries)
      ReplaceablePlugin(
        'remi.tools.$key',
        name: 'Remi 的「$name」工具',
        describe: 'Remi 的工具：$describe。',
        chat: key == 'build_app' || key.startsWith('mail_'),
      ),
    for (final MapEntry(:key, :value) in _skills.entries)
      ReplaceablePlugin('remi.skills.$key', name: 'Remi 的「$value」做法说明', describe: 'Remi 的做法说明：$value。'),
  ])
    p.id: p,
};
