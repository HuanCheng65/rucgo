/// page.open：从应用里打开 RUCGo 自己的页面（课表、成绩、校园卡，约好后要交的申请表等）。
///
/// 只能在用户正看着这个应用时打开：后台跑的、开着却被别的页面盖住的都不行，免得页面
/// 凭空弹出来。打开的页面照常由用户自己操作，应用替不了用户提交。
library;

import '../capability.dart';

/// 能开的页面：编号对说明（说明里写参数）。前面的与服务页的功能同名（ui/services/features.dart），
/// 测试逐个查界面那边都认得。
const pageTargets = {
  'timetable': '日程（课表也在这里），params.week 第几周',
  'todos': '待办',
  'grades': '成绩',
  'exams': '考试安排',
  'evaluation': '评教',
  'courseSearch': '全校开课查询',
  'freeRooms': '空教室',
  'creditProgress': '学分进度',
  'myCourses': '我的课程（每门课的作业、待办和邮件）',
  'card': '校园卡',
  'power': '宿舍电费',
  'netFee': '网费',
  'waterCode': '用水码',
  'repair': '报修',
  'canteen': '食堂人流',
  'booking': '空间预约',
  'communitySpace': '成长空间',
  'sports': '体育场馆',
  'reservations': '我的预约',
  'notices': '学校通知',
  'mail': '邮件',
  'news': '新闻',
  'activities': '活动',
  'hall': '办事大厅',
  'applications': '我的申请',
  'visitor': '访客预约',
  'library': '图书馆',
  'hospital': '校医院（挂号与就诊记录）',
  'fees': '缴费',
  'income': '收入发放',
  'paycode': '付款码',
  'homework': '一项作业，params.id 是 todos.list 里 source 为 handin 或 obe 的那条的 id',
  'spaces.room': '成长空间某间房的预约页，params.room 是房间编号',
  'spaces.application': '约好后要交的申请表，params.room 房间编号、params.id 是 spaces.book 返回的 id',
  'hall.apply': '办事大厅一个事项的申请表，params.matter 是 hall.matters.search 的 id；'
      'params.values 可以按栏目名预先填上几栏（文字、数字写原文，选项写选项的名字，日期写 YYYY-MM-DD 或 YYYY-MM-DD HH:mm），'
      '认不出的栏跳过，由用户核对后自己提交',
  'mail.compose': '写邮件，params.to、params.cc（地址或地址的数组）、params.subject、params.text 预先填好，都可以不给，由用户自己发送',
};

/// App 界面那一侧：怎么开。界面没起来（后台）时没有。
abstract interface class PageOpener {
  /// 应用 [caller] 要打开 [to]。[caller] 不在最前面时抛 [CapabilityError]（denied）。
  Future<void> open(String caller, String to, Map<String, Object?> params);
}

List<Capability> pageCapabilities(PageOpener? Function() opener) => [
      Capability(
        name: 'page.open',
        version: 1,
        consequence: Consequence.read,
        scope: 'pages',
        description: '打开 RUCGo 的一个页面 {to, params}，只能在用户正看着这个应用时调（如点了按钮）。'
            '页面里的事由用户自己操作。能开的 to：${[for (final MapEntry(:key, :value) in pageTargets.entries) '$key（$value）'].join('；')}',
        run: (caller, a) async {
          final pages = opener();
          if (pages == null) {
            throw const CapabilityError(CapabilityError.notAvailable, '后台不能打开页面，要在应用界面里调');
          }
          final to = a.need<String>('to');
          if (!pageTargets.containsKey(to)) {
            throw CapabilityError(CapabilityError.invalid, '没有页面 $to，能开的：${pageTargets.keys.join('、')}');
          }
          final params = switch (a['params']) {
            final Map<String, Object?> p => p,
            null => const <String, Object?>{},
            _ => throw const CapabilityError(CapabilityError.invalid, 'params 要是对象'),
          };
          await pages.open(caller.id, to, params);
          return null;
        },
      ),
    ];
