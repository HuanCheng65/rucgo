import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../systems/portal/service_app.dart';

/// 「服务」页按**能力**分，不按后端系统分。
///
/// 学生只知道「我要查成绩」，不该知道成绩在研究生系统、缴费在财务系统、预约在
/// 场地平台。系统归属是实现细节，不该出现在界面上。
///
/// 每个能力最终要落到一个原生界面。在那之前，它先指向一小撮手挑的门户条目——
/// 哪个能力的数据通了，就把它换成原生页，界面结构不用动。
///
/// **挑选的条目写死在这里，不做成按分类或关键字反查的规则。**学校自己的三十八
/// 个分类里「其他事项」一类就占了可办条目的近半，反查出来的东西不能看；而手挑
/// 只需覆盖头部几条，长尾由搜索和「全部服务」兜住。
enum CapabilityId { courses, booking, affairs, finance, life }

class Capability {
  const Capability({required this.id, required this.icon, required this.picks});

  final CapabilityId id;
  final IconData icon;

  /// 手挑的条目名，按展示顺序。与办事大厅清单里的 `name` 精确匹配；对不上的会
  /// 被静默跳过，所以有一条测试拿真实清单核对这份名单。
  final List<String> picks;

  String label(L10n l10n) => switch (id) {
        CapabilityId.courses => l10n.capabilityCourses,
        CapabilityId.booking => l10n.capabilityBooking,
        CapabilityId.affairs => l10n.capabilityAffairs,
        CapabilityId.finance => l10n.capabilityFinance,
        CapabilityId.life => l10n.capabilityLife,
      };

  String hint(L10n l10n) => switch (id) {
        CapabilityId.courses => l10n.capabilityCoursesHint,
        CapabilityId.booking => l10n.capabilityBookingHint,
        CapabilityId.affairs => l10n.capabilityAffairsHint,
        CapabilityId.finance => l10n.capabilityFinanceHint,
        CapabilityId.life => l10n.capabilityLifeHint,
      };

  /// 从完整清单里取出这个能力下、当前用户办得了的条目，按名单顺序排。
  List<ServiceApp> entriesIn(List<ServiceApp> all) {
    final byName = {
      for (final app in all)
        if (app.allowed) app.name: app,
    };
    return [for (final name in picks) ?byName[name]];
  }
}

const capabilities = [
  Capability(
    id: CapabilityId.courses,
    icon: Icons.menu_book_outlined,
    picks: [
      '研究生教育信息系统',
      '本科教学一体化信息平台',
      '全校课程表（研究生）',
      '培养方案查询（研究生）',
      '我的课程表（本科生）',
    ],
  ),
  Capability(
    id: CapabilityId.booking,
    icon: Icons.event_available_outlined,
    picks: [
      '预约平台',
      '图书馆座位预约',
      '教室借用',
      '学活世纪馆场地预约',
      '人大通（访客预约系统）',
    ],
  ),
  Capability(
    id: CapabilityId.affairs,
    icon: Icons.assignment_outlined,
    picks: [
      '综合服务中心网上办事大厅',
      '在学证明',
      '学生住宿、调宿、退宿申请',
      '学生证（无火车票学生优惠卡）补办申请',
    ],
  ),
  Capability(
    id: CapabilityId.finance,
    icon: Icons.account_balance_wallet_outlined,
    picks: ['财务综合门户', '网上报销', '科研经费预借票据'],
  ),
  Capability(
    id: CapabilityId.life,
    icon: Icons.local_cafe_outlined,
    picks: ['宿舍管理', '校园卡新开户申请', '食堂实时热度看板', '网络问题咨询与报修'],
  ),
];
