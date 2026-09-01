import 'package:flutter/material.dart';

import '../../design/tokens.dart';
import '../../l10n/l10n.dart';

/// 「课表」页。
///
/// 还没有内容：研究生课表接口本身已验证可用，但用户尚未选课，返回的课程列表是
/// 空的，课程行的字段名无从确认。等选完课再按真实返回接上，不猜字段。
class TimetablePage extends StatelessWidget {
  const TimetablePage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.xxl),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.m, 0, Gap.l),
            child: Text(l10n.tabTimetable, style: context.type.pageTitle),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.xs),
            child: Text(l10n.timetableNotReady, style: context.type.body),
          ),
        ],
      ),
    );
  }
}
