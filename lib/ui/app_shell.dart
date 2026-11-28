import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'card/card_page.dart';
import 'services/services_page.dart';
import 'timetable/timetable_page.dart';
import 'today/tiles/tile_specs.dart';
import 'today/today_page.dart';

/// 四个标签页：今天 / 课表 / 校园卡 / 服务。
///
/// 前三个各回答一个问题：今天要做什么、这学期每周什么样、我的卡和钱怎么样。服务是
/// 兜底，按惯例放最后。今天与服务的分界线是**有无时间属性**，不是部门归属：「我
/// 预约了明天 15:00 的研讨室」属于今天，「我要订研讨室」属于服务。
///
/// 校园卡单占一个标签，是因为它是一整块能原生做的内容（余额、流水、账单、用水、
/// 电费），而且用得最勤。付款码本身不是标签页，是从这里弹出、用完就关的一页。
///
/// 标签页只给本应用自己原生渲染的界面。预约、办事这类学校已经做过移动端适配的
/// 系统不单独占一个标签页——那等于给 WebView 套了个标签页的壳，正是原门户「快捷
/// 导航」的错误。
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return Scaffold(
      // 用 IndexedStack 而非按下标重建：切回来时滚动位置与已取到的数据都还在，
      // 否则每次切页都要重新请求一遍各系统。
      body: IndexedStack(
        index: _index,
        children: [
          TodayPage(
            nav: TodayNav(
              openTimetable: () => setState(() => _index = 1),
              openCard: () => setState(() => _index = 2),
            ),
          ),
          const TimetablePage(),
          CardPage(active: _index == 2),
          const ServicesPage(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.today_outlined),
            selectedIcon: const Icon(Icons.today),
            label: l10n.tabToday,
          ),
          NavigationDestination(
            icon: const Icon(Icons.calendar_view_week_outlined),
            selectedIcon: const Icon(Icons.calendar_view_week),
            label: l10n.tabTimetable,
          ),
          NavigationDestination(
            icon: const Icon(Icons.credit_card_outlined),
            selectedIcon: const Icon(Icons.credit_card),
            label: l10n.tabCard,
          ),
          NavigationDestination(
            icon: const Icon(Icons.apps_outlined),
            selectedIcon: const Icon(Icons.apps),
            label: l10n.tabServices,
          ),
        ],
      ),
    );
  }
}
