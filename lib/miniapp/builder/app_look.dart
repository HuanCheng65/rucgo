/// 用户做的应用的样子：方底图标的颜色、权限单上每项怎么说。
library;

import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../agent/places/saved_places.dart' show placeHueCount;
import '../../ui/settings/saved_place_page.dart' show placeHue;
import '../../plugins/points.dart' show isPagePoint;
import '../../plugins/replaceable.dart';
import '../apps.dart' show hasAlwaysActions, remiCardsOf, skillsOf;
import '../../capabilities/permissions.dart' show AppPermission;
import '../permissions.dart' show changeReadOf, everyText;
import '../render.dart' show miniIcon;

/// 方底图标：底色按应用编号固定取一种，图标是 app.json 里的。
class MiniAppIcon extends StatelessWidget {
  const MiniAppIcon({super.key, required this.id, this.icon, this.size = 44});

  final String id;
  final String? icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    // 最后一种是灰，不用。
    final hue = id.codeUnits.fold(0, (a, b) => (a * 31 + b) & 0xffff) % (placeHueCount - 1);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: ShapeDecoration(color: placeHue(context, hue), shape: rucShape(size * 0.3)),
      child: Icon(miniIcon(icon) ?? Icons.widgets_outlined, size: size * 0.5, color: SettingsHues.glyph, fill: 1),
    );
  }
}

/// 添加时列的、不用另外问的：匿名访问哪些网站、办理哪些事。用到时才问的那些见 [appNeeds]。
List<(IconData, String)> scopeLines(Iterable<String> scopes) {
  final sorted = scopes.toList()..sort();
  final net = [for (final s in sorted) if (s.startsWith('net:')) s.substring(4)];
  return [
    if (net.isNotEmpty) (Icons.public, '访问网站：${net.map((h) => h.startsWith('*.') ? '${h.substring(2)} 的子网站' : h).join('、')}'),
    for (final s in sorted) ?scopeLine(s),
  ];
}

/// 一个 scope 在添加时怎么说。存储、磁贴、公开信息、用到时才问的都不列，返回空。
(IconData, String)? scopeLine(String scope) => switch (scope) {
  'card:loss' => (Icons.credit_card_off_outlined, '挂失与解挂校园卡，每次由你确认'),
  'spaces:book' => (Icons.event_available_outlined, '预约与取消空间，每次由你确认'),
  'activities:join' => (Icons.how_to_reg_outlined, '报名与取消活动，每次由你确认'),
  'hall:revoke' => (Icons.undo_rounded, '撤回办事大厅申请，每次由你确认'),
  'repair:submit' => (Icons.build_outlined, '提交报修，每次由你确认'),
  'evaluation:submit' => (Icons.rate_review_outlined, '保存与提交评教，每次由你确认'),
  'visitor:book' => (Icons.badge_outlined, '预约与取消访客入校，每次由你确认'),
  _ => null,
};

/// 不在界面上时什么时候跑。
List<(IconData, String)> backgroundLines(Map<String, Object?> manifest) {
  final every = manifest['every'];
  final minutes = every is num && every.isFinite ? every.round() : null;
  final events = {...(manifest['events'] as List<Object?>? ?? const []).whereType<String>()};
  return [
    if ((manifest['sms'] as List<Object?>? ?? const []).isNotEmpty) (Icons.schedule, '收到新短信时运行'),
    for (final e in events) (Icons.schedule, '${_eventTimes[e] ?? '有新内容时'}运行'),
    if (minutes != null)
      (Icons.schedule, '${everyText(minutes)}运行'),
  ];
}

const _eventTimes = {
  'card.trade': '有新的校园卡流水时',
  'notice': '有新的学校通知时',
  'grade': '有新成绩时',
  'booking': '预约状态变化时',
  'application': '办事大厅申请状态变化时',
  'repair': '报修状态变化时',
  'todo': '添加的待办完成或移除时',
  'mail': '收到新邮件时',
  'homework': '课程平台有新作业时',
  'courseware': '课程平台有新课件时',
};

/// 「对 RUCGo 的改动」：按清单里的 wraps（包装点）与 hooks（服务）。
List<(IconData, String)> changeLines(Map<String, Object?> declared) {
  final wraps = {...?(declared['wraps'] as List<Object?>?)?.whereType<String>()};
  final hooks = {
    ...?(declared['hooks'] as List<Object?>?)?.whereType<Map<String, Object?>>().map(
      (h) => (kind: h['kind'] as String? ?? '', name: h['name'] as String? ?? ''),
    ),
  };
  // 同一处的几个点说法一样（日程页的课与别的日程），只说一次。
  String said(Iterable<String> names) => {for (final n in names) changeNames[n] ?? n}.join('、');
  final pages = wraps.where(isPagePoint).toList();
  final spots = wraps.where((w) => !isPagePoint(w)).toList();
  Iterable<String> of(String area, [bool Function(String kind)? kind]) => [
    for (final h in hooks) if (h.name.startsWith(area) && (kind?.call(h.kind) ?? true)) h.name,
  ];
  final replaced = [...?(declared['replaces'] as List<Object?>?)?.whereType<String>()];
  final data = [...of('data.'), ...of('reminders.'), ...of('calendar.'), ...of('today.', (k) => k != 'provide'), ...of('agenda.', (k) => k != 'provide')];
  final listed = [...of('agenda.', (k) => k == 'provide'), ...of('today.', (k) => k == 'provide')];
  final look = of('app.');
  final before = of('action.', (k) => k != 'after');
  final after = of('action.', (k) => k == 'after');
  final remi = of('agent.');
  final other = [
    for (final h in hooks) if (!const ['data.', 'reminders.', 'calendar.', 'today.', 'agenda.', 'action.', 'agent.', 'app.'].any(h.name.startsWith)) h.name,
  ];
  return [
    if (replaced.isNotEmpty) (Icons.swap_horiz, '代替：${{for (final r in replaced) replaceablePlugins[r]?.name ?? r}.join('、')}'),
    if (pages.isNotEmpty) (Icons.web_asset_outlined, '接管整个页面，原内容可能不再显示：${said(pages)}'),
    if (spots.isNotEmpty) (Icons.dashboard_customize_outlined, '改动部分界面：${said(spots)}'),
    if (look.isNotEmpty) (Icons.palette_outlined, '改动${said(look)}'),
    if (data.isNotEmpty) (Icons.edit_note, '改动数据的内容：${said(data)}'),
    if (listed.isNotEmpty) (Icons.playlist_add, '列出这个应用的内容：${said(listed)}'),
    if (before.isNotEmpty) (Icons.front_hand_outlined, '办理前检查，可阻止办理：${said(before)}'),
    if (after.isNotEmpty) (Icons.task_alt, '办理后获取结果：${said(after)}'),
    if (remi.isNotEmpty) (Icons.forum_outlined, '改动 Remi 收到的内容：${said(remi)}'),
    if (hasAlwaysActions(declared)) (Icons.build_outlined, '给 Remi 的常驻工具：${alwaysActionLines(declared).join('、')}'),
    if (remiCardsOf(declared).isNotEmpty) (Icons.view_agenda_outlined, '在 Remi 的回答中显示卡片'),
    if (skillsOf(declared) case final skills when skills.isNotEmpty)
      (Icons.menu_book_outlined, '给 Remi 的做法说明：${skills.map((s) => s.description.split('。').first).join('、')}'),
    if (other.isNotEmpty) (Icons.extension_outlined, said(other)),
  ];
}

/// 给 Remi 的常驻工具，每个一句话。
List<String> alwaysActionLines(Map<String, Object?> manifest) => [
  for (final e in (manifest['exports'] as Map<Object?, Object?>? ?? const {}).values.whereType<Map<Object?, Object?>>())
    // 说明是写给 Remi 的，第一句是做什么。
    if (e['kind'] == 'action' && e['always'] == true) '${e['describe']}'.split('。').first,
];

/// 改动了哪几处，只要名字。给了 [permission] 只要带着那项数据的。
List<String> changedPlaces(Map<String, Object?> manifest, {AppPermission? permission}) {
  final names = [
    ...(manifest['wraps'] as List<Object?>? ?? const []).whereType<String>(),
    for (final h in (manifest['hooks'] as List<Object?>? ?? const []).whereType<Map<String, Object?>>())
      if (h['name'] case final String name) name,
  ];
  return {
    for (final n in names)
      if (permission == null || changeReadOf(n)?.$1 == permission) changeNames[n] ?? n,
  }.toList();
}

/// 开放给应用改的每一处怎么叫。新开放一处就要在这里写上，test/miniapp/change_lines_test.dart 查。
const changeNames = {
  'agenda.lesson@1': '日程',
  'remi.settings@1': 'Remi 设置',
  'remi.button@1': 'Remi 按钮',
  'shell.above-bar@1': '底栏上方',
  'card.balance@1': '校园卡余额',
  'card.power@1': '宿舍电量',
  'card.trade@1': '校园卡流水',
  'grades.course@1': '成绩',
  'exams.exam@1': '考试安排',
  'agenda.event@1': '日程',
  'reminders.list@1': '提醒',
  'app.colors@1': '全 App 的颜色',
  'today.now@1': '今天页的「此刻」',
  'calendar.events@1': '系统日历',
  'agenda.todo@1': '待办',
  'notices.item@1': '学校通知',
  'activities.item@1': '活动',
  'bookings.item@1': '我的预约',
  'spaces.item@1': '成长空间预约',
  'hall.application@1': '我的申请',
  'repair.ticket@1': '报修',
  'visitor.booking@1': '访客预约',
  'mail.item@1': '邮件',
  'mail.item.detail@1': '邮件',
  'courses.homework@1': '作业',
  'courses.homework.detail@1': '作业',
  'courses.file@1': '课件',
  'news.item@1': '新闻',
  'rooms.building@1': '空闲教室',
  'rooms.free@1': '空闲教室',
  'canteen.place@1': '食堂人流',
  'sports.venue@1': '体育场馆',
  'agenda.lesson.detail@1': '课程详情',
  'agenda.event.detail@1': '日程详情',
  'agenda.todo.detail@1': '待办详情',
  'grades.course.detail@1': '成绩',
  'notices.detail@1': '学校通知',
  'activities.detail@1': '活动',
  'hall.application.detail@1': '我的申请',
  'repair.ticket.detail@1': '报修',
  'visitor.booking.detail@1': '访客预约',
  'page.today@1': '今天',
  'page.services@1': '服务',
  'page.agenda@1': '日程',
  'page.todos@1': '待办',
  'page.myCourses@1': '我的课程',
  'page.mail@1': '邮件',
  'page.grades@1': '成绩',
  'page.exams@1': '考试安排',
  'page.evaluation@1': '评教',
  'page.courseSearch@1': '全校开课',
  'page.freeRooms@1': '空教室',
  'page.creditProgress@1': '学分进度',
  'page.card@1': '校园卡',
  'page.trades@1': '校园卡流水',
  'page.bill@1': '校园卡账单',
  'page.power@1': '宿舍电费',
  'page.repair@1': '报修',
  'page.canteen@1': '食堂人流',
  'page.booking@1': '空间预约',
  'page.sports@1': '体育场馆',
  'page.reservations@1': '我的预约',
  'page.notices@1': '学校通知',
  'page.news@1': '新闻',
  'page.activities@1': '活动',
  'page.hall@1': '办事大厅',
  'page.applications@1': '我的申请',
  'page.visitor@1': '访客预约',
  'page.library@1': '图书馆',
  'page.hospital@1': '校医院',
  'page.fees@1': '缴费',
  'page.income@1': '收入发放',
  'page.spaces.hall@1': '空间列表',
  'page.spaces.room@1': '空间详情',
  'page.hall.apply@1': '办事大厅申请表',
  'page.handin@1': '提交材料',
  'page.homework@1': '课程平台的作业',
  'page.remi@1': 'Remi 对话',
  'agent.prompt.session@1': '系统提示与工具',
  'agent.prompt.opening@1': '对话开头的资料',
  'agent.prompt.turn@1': '提问时附带的内容',
  'data.timetable@1': '课表',
  'data.schedule@1': '日程',
  'agenda.todos@1': '待办',
  'agenda.events@1': '日程',
  'data.card.account@1': '校园卡余额与状态',
  'data.card.trades@1': '校园卡流水',
  'data.card.dorm@1': '宿舍电量',
  'data.grades@1': '成绩',
  'data.exams@1': '考试安排',
  'data.bookings@1': '我的预约',
  'data.spaces@1': '成长空间预约',
  'data.applications@1': '我的申请',
  'data.repairs@1': '报修',
  'data.visitors@1': '访客预约',
  'data.activities@1': '近期活动',
  'data.activities.joined@1': '参加过的活动',
  'data.notices@1': '学校通知',
  'data.canteens@1': '食堂人数',
  'data.venues@1': '场馆人数',
  'data.vacancies@1': '空闲教室',
  'data.rooms.free@1': '空闲教室',
  'data.fees@1': '缴费',
  'data.credits@1': '学分进度',
  'data.evaluations@1': '评教',
  'data.news@1': '新闻',
  'data.calendar@1': '校历',
  'data.activity.detail@1': '活动详情',
  'data.activities.scores@1': '活动积分',
  'data.notice.detail@1': '通知正文',
  'data.courses@1': '全校开课',
  'data.card.bill@1': '校园卡账单',
  'data.hall.matters@1': '办事事项',
  'action.space.book@1': '预约空间',
  'action.space.cancel@1': '取消空间预约',
  'action.activity.join@1': '报名活动',
  'action.activity.leave@1': '取消报名',
  'action.visitor.book@1': '预约访客',
  'action.visitor.cancel@1': '取消访客预约',
  'action.hospital.book@1': '校医院挂号',
  'action.hospital.cancel@1': '取消挂号',
  'action.card.loss.report@1': '挂失校园卡',
  'action.card.loss.cancel@1': '解挂校园卡',
  'action.evaluation.save@1': '保存评教',
  'action.evaluation.submit@1': '提交评教',
  'action.repair.submit@1': '提交报修',
  'action.hall.submit@1': '提交办事大厅申请',
  'action.hall.revoke@1': '撤回办事大厅申请',
};

/// 黑底小钮：制作页顶栏的「添加」「更新」、应用卡上的「打开」。
class MiniPillButton extends StatelessWidget {
  const MiniPillButton({super.key, required this.label, required this.onTap, this.busy = false, this.height = 40});

  final String label;
  final VoidCallback? onTap;
  final bool busy;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = Text(label, style: context.type.button.copyWith(color: c.surface));
    return RucPressScale(
      scale: 0.97,
      enabled: onTap != null,
      child: Material(
        color: c.textPrimary,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Gap.l + 2),
              child: Center(
                widthFactor: 1,
                // 「添加」变成「更新」：字交替，宽度跟着字走。
                child: RucResize(
                  fast: true,
                  alignment: Alignment.center,
                  child: RucSwitcher(
                    fast: true,
                    alignment: Alignment.center,
                    child: busy
                        // 转圈时字还占着宽，钮不缩。
                        ? Stack(
                            key: const ValueKey('busy'),
                            alignment: Alignment.center,
                            children: [
                              Visibility.maintain(visible: false, child: ExcludeSemantics(child: text)),
                              RucSpinner(size: 16, color: c.surface),
                            ],
                          )
                        : KeyedSubtree(key: ValueKey(label), child: text),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
