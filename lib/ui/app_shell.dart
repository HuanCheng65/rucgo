import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'app_context.dart';
import 'services/services_page.dart';
import 'timetable/timetable_page.dart';
import 'today/today_page.dart';

/// 三个标签页：今天 / 课表 / 服务。
///
/// 分界线是**有无时间属性**，不是部门归属：「我预约了明天 15:00 的研讨室」属于
/// 今天，「我要订研讨室」属于服务。
///
/// 标签页只给本应用自己原生渲染的界面。预约、办事这类学校已经做过移动端适配的
/// 系统不单独占一个标签页——那等于给 WebView 套了个标签页的壳，正是原门户「快捷
/// 导航」的错误。
class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.app});

  final AppContext app;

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
          TodayPage(app: widget.app),
          TimetablePage(app: widget.app),
          ServicesPage(app: widget.app),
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
            icon: const Icon(Icons.apps_outlined),
            selectedIcon: const Icon(Icons.apps),
            label: l10n.tabServices,
          ),
        ],
      ),
    );
  }
}
