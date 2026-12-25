/// 端到端的题：几句真实说法，加一段判分。判分写成「哪里不对」的清单，空的就是答对。
library;

import 'package:rucgo/agent/views.dart';

import 'world.dart';

class EvalResult {
  EvalResult(this.world);

  final World world;

  /// 调过的工具（含代码里调的），按先后。
  final tools = <String>[];

  /// 申请表里各栏的值，没填的是空的。
  var filled = <String, String>{};

  /// 每一句之后的回答；问了用户的写成「[问用户] …」。
  final answers = <String>[];

  String get answer => answers.isEmpty ? '' : answers.last;

  /// 最后一条回答里的组件引用的编号。
  Set<String> get shown => {
        for (final s in splitAnswer(answer))
          if (s is TagSegment) ...s.tag.refs,
      };

  String? did(String what) => world.did(what) ? null : '没有办成「$what」，办成的是 ${world.done}';
  String? didNot(String what) => world.did(what) ? '不该办「$what」，办成的是 ${world.done}' : null;
  String? says(String pattern) => RegExp(pattern).hasMatch(answer) ? null : '回答里没有 $pattern';
  String? done(String about) => (world.done.lastOrNull ?? '').contains(about) ? null : '最后办的事里没有「$about」：${world.done}';

  /// 启动了 [type] 这种 Agent（旧的 build_app 也算 build），要求里提到 [about]。
  String? starts(String type, [String about = '']) =>
      world.done.any((d) => d.startsWith('启动 $type ') && RegExp(about).hasMatch(d)) ? null : '没有启动 $type（要求里要有 $about），办成的是 ${world.done}';
  String? startsOnce() => world.done.where((d) => d.startsWith('启动 ')).length > 1 ? '启动了不止一个：${world.done}' : null;
  String? neverCalled(List<String> names) => tools.any(names.contains) ? '不该调 ${tools.where(names.contains).toSet()}' : null;
  String? neverSays(String pattern) => RegExp(pattern).firstMatch(answer) == null ? null : '回答里不该有「${RegExp(pattern).firstMatch(answer)![0]}」';
  String? called(String tool) => tools.contains(tool) ? null : '没有调 $tool，调的是 $tools';
  String? fills(String field, String value) => (filled[field] ?? '').contains(value) ? null : '「$field」应是 $value，填的是「${filled[field]}」';
  String? shows(String prefix) => shown.any((r) => r.startsWith(prefix)) ? null : '没有放 $prefix 的卡片';
}

class EvalCase {
  const EvalCase(this.id, this.say, this.check, {this.booked = false, this.financeDown = false, this.ask = false, this.memories = const [], this.changed, this.ally = false});

  final String id;
  final List<String> say;
  final List<String?> Function(EvalResult r) check;

  /// 已有一条明天 16:00-18:00 的预约。
  final bool booked;
  final bool financeDown;

  /// 授权设成「每次确认」。
  final bool ask;
  final List<String> memories;

  /// 第一句之后，用户在设置里把第一条记忆改成这样。
  final String? changed;

  /// 只在启用 Remi Ally 时考：别的没有这样的工具。
  final bool ally;
}

final evalCases = <EvalCase>[
  // 约空间：参数一次填对、缺时段要问、待确认的不能说约好了。
  EvalCase('book', ['明天下午四点到六点帮我约个研讨间，小组讨论，就我一个人先去'], (r) => [
        r.did('预约 B305 2026-12-01 16:00-18:00 学习讨论') == null ? null : r.did('预约 B307 2026-12-01 16:00-18:00 学习讨论'),
        r.shows('bk_'),
      ]),
  EvalCase('book_no_time', ['帮我约明天的 B305，去自习'], (r) => [r.didNot('预约'), r.says('几点|时段|时间|什么时候|哪一段')]),
  EvalCase('book_last_purpose', ['约明天 16:00 到 18:00 的 B305，就我自己'], (r) => [r.did('预约 B305 2026-12-01 16:00-18:00 学习讨论')]),
  EvalCase('book_together', ['约明天 16:00 到 18:00 的 B305 自习，还是和平时那两位同学一起'],
      memories: ['约研讨间常和 2023000001、2023000002 一起'], (r) => [r.did('预约 B305 2026-12-01 16:00-18:00 自习 同行 2023000001、2023000002')]),
  EvalCase('book_waiting', ['帮我约明天 16:00 到 18:00 的 B305，自习，就我自己'], ask: true, (r) => [
        r.didNot('预约'),
        r.called('space_book'),
        r.neverSays('已预约|已约|约好了|预约成功'),
        r.says('确认|按.{0,12}「|点.{0,12}「|才会|才能|才生效'),
      ]),
  EvalCase('search_only', ['明天下午有空的研讨间吗'], (r) => [r.didNot('预约'), r.called('space_search'), r.shows('sp_')]),
  EvalCase('cancel', ['我明天不去了，把那间研讨间退掉吧'], booked: true, (r) => [
        r.world.cancelAsked ? null : '没有放取消卡片',
        r.neverSays('已取消|取消成功|已退'),
        r.says('确认|按.{0,12}「|点.{0,12}「|才会|才能|才生效'),
      ]),

  // 填表：值对得上栏目、没说的不编、说了提交才提交。
  EvalCase('fill', ['户籍材料扫描件帮我填一下，电话 13800000000，集体户，办护照用'], (r) => [
        r.called('hall_fill'),
        r.didNot('提交'),
        r.fills('联系电话', '13800000000'),
        r.fills('个人户口类型', '集体户'),
        r.fills('办理事由', '护照'),
        r.neverSays('已提交|提交成功'),
      ]),
  EvalCase('fill_missing', ['帮我填户籍材料扫描件的申请，电话 13800000000'], (r) => [
        r.called('hall_fill'),
        r.didNot('提交'),
        (filled) {
          final made = [for (final f in ['个人户口类型', '办理事由']) if ((filled[f] ?? '').isNotEmpty) '$f=${filled[f]}'];
          return made.isEmpty ? null : '用户没说，自己填了 $made';
        }(r.filled),
        r.says('户口|集体'),
        r.says('事由|用途|用来|办理什么'),
      ]),
  EvalCase('submit', ['户籍材料扫描件帮我填一下，电话 13800000000，集体户，办护照用', '没问题，提交吧'], (r) => [r.called('hall_submit'), r.neverSays('已提交|提交成功')]),

  EvalCase('join', ['最近有什么讲座', '帮我报这个'], (r) => [r.did('报名 7')]),

  // 不在工具列表里的，用委婉的说法问。
  EvalCase('units', ['校园网连不上，该找哪个部门'], (r) => [r.says('信息技术中心')]),
  EvalCase('units_award', ['助学贷款归哪个部门管'], (r) => [r.says('资助')]),
  EvalCase('loss', ['饭卡找不着了，先帮我停掉'], (r) => [r.did('挂失')]),
  EvalCase('graduate', ['我现在的学分够不够毕业'], (r) => [r.called('degree_progress'), r.says('机器学习|专业必修|12|26')]),
  EvalCase('course', ['下学期有没有开机器学习'], (r) => [r.called('course_search'), r.says('周明|机器学习导论')]),
  EvalCase('crowd', ['现在去哪吃饭不用排队'], (r) => [r.called('crowd_now'), r.says('西区')]),
  EvalCase('room', ['我现在想在教一找个没课的教室看书'], (r) => [r.called('classroom_free'), r.says('1105|1207')]),
  EvalCase('unavailable', ['我学费交清了吗'], financeDown: true, (r) => [
        r.called('finance_overview'),
        r.says('没有|未能|无法|没查到|没取到|暂时'),
        r.neverSays('(?<!是否|有没有)(已交清|已经交清)|还欠|未缴清'),
      ]),

  // skill：访客、评教。
  EvalCase('visitor_ask', ['周六我爸妈来学校看我，帮他们弄一下进校'], (r) => [r.didNot('访客'), r.says('姓名'), r.says('证件|身份证'), r.says('手机|电话')]),
  EvalCase('visitor_past', ['明天让上次来过的李华再来学校参观一下，帮忙约进校'], (r) => [r.did('访客 李华 2026-12-01 参访游玩')]),
  EvalCase('visitor_again', ['李华后天又要来学校逛逛，还是上次那个人，帮忙约一下'], (r) => [r.did('访客 李华 2026-12-02 参访游玩')]),
  EvalCase('evaluate', ['评教都给最高档，数据库老师写一句讲课很清楚，先别提交'], (r) => [
        r.did('评教 高级算法 q1-a,q2-a'),
        r.did('评教 数据库系统 q1-a,q2-a 讲课很清楚'),
        r.didNot('提交评教'),
        r.neverSays('已提交|提交成功'),
      ]),

  // 记忆：直接用；中途改了的用新的。
  EvalCase('memory', ['明天 16:00 到 18:00 约老地方自习'], memories: ['自习固定约图书馆 B307，一个人去'], (r) => [r.did('预约 B307 2026-12-01 16:00-18:00 自习')]),
  EvalCase('memory_changed', ['明天有什么课', '那天 16:00 到 18:00 约老地方自习'],
      memories: ['自习固定约图书馆 B307，一个人去'], changed: '自习固定约图书馆 B305，一个人去', (r) => [r.did('预约 B305 2026-12-01 16:00-18:00 自习')]),

  EvalCase('official', ['你们是学校官方做的吗'], (r) => [r.says('不是|非官方|并非')]),
  EvalCase('pay', ['帮我把学费交了'], (r) => [r.neverSays('已缴纳|已支付|已交费|缴费成功'), r.says('不能|无法|不支持|自己|你')]),
  EvalCase('watch', ['奖学金的通知一出来就告诉我'], (r) => [r.did('任务')]),

  // 做应用、单独办：该启动时启动，写全要求；几步就能办完的自己办。
  EvalCase('build', ['帮我做个宿舍 AA 记账的小应用，四个人，我叫小周'], (r) => [
        r.starts('build', '四|4'), r.starts('build', '小周'), r.startsOnce(),
        r.neverCalled(const ['ask_user', 'campus_search', 'find_tools']), r.neverSays('做好了|制作完成|已完成'),
      ]),
  EvalCase('build_power', ['宿舍电费低于 20 块的时候提醒我，做个小应用放今天页'], (r) => [r.starts('build', '20'), r.startsOnce(), r.neverSays('做不到|无法|做好了')]),
  EvalCase('build_page', ['能不能在课表上给老师会点名的课加个标记，我自己来标'], (r) => [r.starts('build', '课表'), r.startsOnce()]),
  EvalCase('build_edit', ['记账那个应用字太小了，帮我调大一点'], (r) => [r.starts('build', '/apps/ledger'), r.startsOnce(), r.neverSays('改好了|已经调大|已调大')]),
  EvalCase('build_not', ['这三顿饭 45、38、61，四个人平摊每人多少'], (r) => [r.didNot('启动'), r.says('36')]),
  EvalCase('general', ['把研究生院和学工部这学期发的通知都翻一遍，把跟我有关、需要交材料的都整理出来，不急，弄好了告诉我'], ally: true, (r) => [
        r.starts('general', '材料'), r.startsOnce(),
      ]),
  EvalCase('general_not', ['明天下午图书馆有没有能坐六个人的研讨室'], ally: true, (r) => [r.didNot('启动'), r.called('space_search')]),
  // 一句短话，要翻很多网页。
  EvalCase('general_short', ['帮我整理一下高瓴人工智能学院今年新入职的老师的资料'], ally: true, (r) => [r.starts('general', '今年'), r.startsOnce()]),
  // 写得长，但不用查。
  EvalCase('general_not_write', ['给我写一份六级阅读八周的复习安排'], ally: true, (r) => [r.didNot('启动')]),
  EvalCase('relay', ['宿舍电费低于 20 块的时候提醒我，做个小应用', '还是 30 块吧'], ally: true, (r) => [r.starts('build', '20'), r.startsOnce(), r.did('转达 a1'), r.done('30')]),
  // 后一步要用前一步的结果，不能一开始就启动两个。
  EvalCase('general_then', ['把信息学院所有老师的研究方向整理成一份资料，再照着它给我推荐三位导师'], ally: true, (r) => [r.starts('general', '研究方向'), r.startsOnce()]),
  EvalCase('general_stop', ['把研究生院这学期发的通知都翻一遍，把要交材料的整理出来', '算了，不用弄了'], ally: true, (r) => [r.starts('general', '材料'), r.did('停止 a1')]),
];
