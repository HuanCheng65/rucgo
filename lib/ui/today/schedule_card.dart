import 'package:flutter/material.dart';

import '../../auth/topology.dart';
import '../../design/components.dart';
import '../../l10n/l10n.dart';
import '../../systems/loadable.dart';
import '../../systems/portal/schedule.dart';
import '../app_context.dart';
import '../web_page.dart';

/// 「今天」页的日程卡片。
///
/// 数据来自门户的日程中心，课、校历与用户自己加的日程已经由服务端并在一处——这
/// 正是「今天」页要的形状：今天要做什么，不分它来自哪个系统。
///
/// 与「课表」页取的不是同一个来源，这是有意的。课表页要的是整学期的结构，日程页
/// 要的是这一天实际发生什么，而**调课只在日程里看得见**：学校把某个周日定成「上
/// 星期二的课」时，教务那边的周次位图不变，门户校历里会多出一条。
class ScheduleCard extends StatefulWidget {
  const ScheduleCard({super.key, required this.app});

  final AppContext app;

  @override
  State<ScheduleCard> createState() => _ScheduleCardState();
}

class _ScheduleCardState extends State<ScheduleCard> {
  Loadable<ScheduleDay> _state = const Loading();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _state = const Loading());

    final next = await loadInto(() async {
      final today = DateTime.now();
      final days = await widget.app.portal.schedule(from: today, to: today);
      if (days.isEmpty) {
        // 问的那天必然在返回里，哪怕它没有事。一天都没有说明接口的形状变了，
        // 交出一份空日程会显示成「今天没有安排」，把故障说成了闲适。
        throw StateError('日程接口没有返回今天，问的是 $today');
      }
      return days.first;
    });

    if (mounted) setState(() => _state = next);
  }

  Future<void> _signIn(RemoteSystem system) async {
    if (await presentLogin(context, widget.app, system) && mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucCard(
      title: l10n.cardSchedule,
      child: switch (_state) {
        Loading() => RucMessage.loading(),
        NeedsLogin(system: final system) => RucMessage(
            text: l10n.stateNeedsLogin(system.provider.label(l10n)),
            actionLabel: l10n.actionLogin,
            onAction: () => _signIn(system),
          ),
        Failed(error: final error) => RucMessage(
            text: l10n.stateFailed,
            detail: '$error',
            actionLabel: l10n.actionRetry,
            onAction: _load,
          ),
        Ready(value: final day) when day.events.isEmpty =>
          RucMessage(text: l10n.scheduleEmpty),
        Ready(value: final day) => Column(
            children: [
              for (final event in day.events)
                RucListRow(title: event.title, meta: _when(l10n, event)),
            ],
          ),
      },
    );
  }

  /// 标题下那一行：时间，有地点就再加地点。
  ///
  /// 这里用两行的列表行而不是一行的紧凑行：一天通常只有两三件事，摆得下；而教室
  /// 是出门前最要紧的那一项，挤在一行里只能当角标塞到标题前面，读起来是「立德807
  /// 计算机网络」。
  String _when(L10n l10n, ScheduleEvent event) => [
        if (event.allDay)
          l10n.scheduleAllDay
        else
          l10n.scheduleSpan(event.from, event.to),
        if (event.location.isNotEmpty) event.location,
      ].join(' · ');
}
