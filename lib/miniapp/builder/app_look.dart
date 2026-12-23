/// 用户做的应用的样子：方底图标的颜色、权限单上每项怎么说。
library;

import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../agent/places/saved_places.dart' show placeHueCount;
import '../../ui/settings/saved_place_page.dart' show placeHue;
import '../../plugins/points.dart' show isPagePoint;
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

/// 权限单：各权限一行；联网的声明按「以你的身份」「匿名」各并成一行，列出主机。
List<(IconData, String)> scopeLines(Iterable<String> scopes) {
  final sorted = scopes.toList()..sort();
  final school = [for (final s in sorted) if (s.startsWith('school:')) s.substring(7)];
  final net = [for (final s in sorted) if (s.startsWith('net:')) s.substring(4)];
  return [
    if (school.isNotEmpty) (Icons.badge_outlined, '能以你的身份访问学校系统：${school.join('、')}'),
    if (net.isNotEmpty) (Icons.public, '能联网访问：${net.map((h) => h.startsWith('*.') ? '${h.substring(2)} 的各个子站' : h).join('、')}'),
    for (final s in sorted)
      if (!s.startsWith('school:') && !s.startsWith('net:')) ?scopeLine(s),
  ];
}

/// 权限单上的一行：图标与说法。存储只在本机、磁贴只是显示，不列。
(IconData, String)? scopeLine(String scope) => switch (scope) {
  'store' || 'tile' || 'apps' || 'pages' || 'media' => null,
  'ai' => (Icons.auto_awesome_outlined, '使用你设置的模型'),
  'notify' => (Icons.notifications_none, '发送通知'),
  'clipboard' => (Icons.content_paste, '读写剪贴板'),
  'sms:read' => (Icons.sms_outlined, '读取短信'),
  'card:loss' => (Icons.credit_card_off_outlined, '挂失与解挂校园卡，每次由你确认'),
  'card:read' => (Icons.credit_card, '读取校园卡与宿舍电量'),
  'academic:read' => (Icons.school_outlined, '读取课表、成绩与考试'),
  'calendar:read' => (Icons.calendar_today_outlined, '读取校历'),
  'finance:read' => (Icons.account_balance_wallet_outlined, '读取缴费与发放'),
  'spaces:read' => (Icons.meeting_room_outlined, '查看空间预约'),
  'spaces:book' => (Icons.event_available_outlined, '预约与取消空间，每次由你确认'),
  'activities:join' => (Icons.how_to_reg_outlined, '报名与取消活动，每次由你确认'),
  'activities:read' => (Icons.groups_outlined, '读取活动与素拓'),
  'crowd:read' => (Icons.restaurant, '读取食堂与场馆人流'),
  'hall:revoke' => (Icons.undo_rounded, '撤回办事大厅的申请，每次由你确认'),
  'hall:read' => (Icons.description_outlined, '读取办事大厅事项与申请'),
  'me:read' => (Icons.person_outline, '读取姓名、学号与院系'),
  'notices:read' => (Icons.campaign_outlined, '读取学校通知'),
  'places:read' => (Icons.place_outlined, '读取校内地点'),
  'repair:submit' => (Icons.build_outlined, '提交报修，每次由你确认'),
  'repair:read' => (Icons.build_outlined, '读取报修记录'),
  'evaluation:read' => (Icons.rate_review_outlined, '读取评教课程、问卷与你的评价'),
  'evaluation:submit' => (Icons.rate_review_outlined, '保存与提交评教，每次由你确认'),
  'visitor:book' => (Icons.badge_outlined, '预约与取消访客入校，每次由你确认'),
  'visitor:read' => (Icons.badge_outlined, '读取访客预约与往期访客'),
  final s => (Icons.lock_outline, s),
};

/// 安装单上「会改动 App 的哪里」：按清单里的 wraps（包装点）与 hooks（服务）。
List<(IconData, String)> changeLines(Map<String, Object?> declared) {
  final wraps = {...?(declared['wraps'] as List<Object?>?)?.whereType<String>()};
  final hooks = {
    ...?(declared['hooks'] as List<Object?>?)?.whereType<Map<String, Object?>>().map(
      (h) => (kind: h['kind'] as String? ?? '', name: h['name'] as String? ?? ''),
    ),
  };
  // 同一处的几个点说法一样（课表的周网格与按天看），只说一次。
  String said(Iterable<String> names) => {for (final n in names) changeNames[n] ?? n}.join('、');
  final pages = wraps.where(isPagePoint).toList();
  final spots = wraps.where((w) => !isPagePoint(w)).toList();
  Iterable<String> of(String area, [bool Function(String kind)? kind]) => [
    for (final h in hooks) if (h.name.startsWith(area) && (kind?.call(h.kind) ?? true)) h.name,
  ];
  final data = of('data.');
  final before = of('action.', (k) => k != 'after');
  final after = of('action.', (k) => k == 'after');
  final remi = of('agent.');
  final other = [
    for (final h in hooks) if (!const ['data.', 'action.', 'agent.'].any(h.name.startsWith)) h.name,
  ];
  return [
    if (pages.isNotEmpty) (Icons.web_asset_outlined, '改动整个页面：${said(pages)}'),
    if (spots.isNotEmpty) (Icons.dashboard_customize_outlined, '改动部分界面：${said(spots)}'),
    if (data.isNotEmpty) (Icons.edit_note, '改动数据的内容：${said(data)}'),
    if (before.isNotEmpty) (Icons.front_hand_outlined, '办理前检查，可以拦下：${said(before)}'),
    if (after.isNotEmpty) (Icons.task_alt, '办理后得知结果：${said(after)}'),
    if (remi.isNotEmpty) (Icons.forum_outlined, '改动 Remi 收到的内容：${said(remi)}'),
    if (other.isNotEmpty) (Icons.extension_outlined, said(other)),
  ];
}

/// 开放给应用改的每一处怎么叫。新开放一处就要在这里写上，test/miniapp/change_lines_test.dart 查。
const changeNames = {
  'timetable.block@1': '课表',
  'timetable.lesson@1': '课表',
  'remi.settings@1': 'Remi 设置',
  'remi.button@1': 'Remi 按钮',
  'shell.above-bar@1': '底栏上方',
  'card.balance@1': '校园卡余额',
  'card.power@1': '宿舍电量',
  'card.trade@1': '校园卡流水',
  'grades.course@1': '成绩',
  'exams.exam@1': '考试安排',
  'page.today@1': '今天',
  'page.services@1': '服务',
  'page.timetable@1': '课表',
  'page.grades@1': '成绩',
  'page.exams@1': '考试安排',
  'page.evaluation@1': '评教',
  'page.courseSearch@1': '全校开课',
  'page.freeRooms@1': '空教室',
  'page.creditProgress@1': '学分进度',
  'page.card@1': '校园卡',
  'page.paycode@1': '付款码',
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
  'page.fees@1': '缴费',
  'page.income@1': '收入发放',
  'page.spaces.hall@1': '空间列表',
  'page.spaces.room@1': '空间详情',
  'page.hall.apply@1': '办事大厅申请表',
  'page.remi@1': 'Remi 对话',
  'agent.prompt.session@1': '系统提示与工具',
  'agent.prompt.turn@1': '提问时附带的内容',
  'data.timetable@1': '课表',
  'data.schedule@1': '日程',
  'data.card.account@1': '校园卡余额与状态',
  'data.card.trades@1': '校园卡流水',
  'data.card.dorm@1': '宿舍电量',
  'data.grades@1': '成绩',
  'action.space.book@1': '预约空间',
  'action.space.cancel@1': '取消空间预约',
  'action.activity.join@1': '报名活动',
  'action.activity.leave@1': '取消报名',
  'action.visitor.book@1': '预约访客',
  'action.visitor.cancel@1': '取消访客预约',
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
    return Material(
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
              child: busy
                  ? SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.surface))
                  : Text(label, style: context.type.button.copyWith(color: c.surface)),
            ),
          ),
        ),
      ),
    );
  }
}
