import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agenda/agenda.dart';
import '../../intake/intake.dart';
import '../../l10n/l10n.dart';
import '../../reminders/reminder_plan.dart' show ReminderTarget;

/// 能从原文里认出来的一种东西：怎么认、核对时怎么显示与修改、怎么保存。
///
/// 加一种：继承它，在 `kinds.dart` 里登记一行。标题、课程、类别由核对面板统一处理，这里
/// 只管自己多出来的部分。
abstract class IntakeKind {
  const IntakeKind();

  IntakeSpec get spec;

  /// 类别的名字，用户可以把一件改成另一类。
  String label(L10n l10n);

  /// 添加以后点「查看」去哪。
  ReminderTarget get view;

  /// 把模型给的字段读成草稿。缺什么都要交回一份，由 [IntakeDraft.ready] 说还差不差。
  IntakeDraft read(IntakeItem item, IntakeValues values, IntakeContext context);
}

/// 每种都有的几项，用户在核对面板里可以改标题与课程。
class IntakeItem {
  const IntakeItem({required this.title, this.course, this.quote});

  final String title;

  /// 关联的课。读不出、不属于哪门课为 null。
  final AgendaLink? course;

  /// 原文里与它有关的话。
  final String? quote;
}

/// 读草稿时用得上的。
class IntakeContext {
  const IntakeContext({required this.now, this.ahead = const []});

  final DateTime now;

  /// 往后已知的日程，「下次课前」靠它算。没有一件说到课时是空的。
  final List<AgendaEvent> ahead;
}

/// 撤销一次保存。
typedef IntakeUndo = Future<void> Function();

/// 一件东西保存之前的样子，不可变。
abstract class IntakeDraft {
  const IntakeDraft();

  /// 能不能保存。缺了非有不可的（日程没有时间）时为 false，那一项勾不上，点勾选会打开编辑。
  bool get ready => true;

  /// 清单里标题下面的一行，没有为 null。
  String? summary(L10n l10n, DateTime now);

  /// 编辑面板里自己的几行，放在一个 `RucSheetGroup` 里，在「类别」「课程」之前。改了就把新的
  /// 一份交给 [onChanged]，会重新画。
  List<Widget> rows(BuildContext context, IntakeItem item, ValueChanged<IntakeDraft> onChanged);

  /// 用户换了课程。跟着课走的（下次课前）在这里重算。
  IntakeDraft onCourse(IntakeItem item, IntakeContext context) => this;

  /// 保存，交回怎么撤销。存不下去就抛，那一项留在面板里可以重试。
  ///
  /// 分享窗口里也会调到，那里没有登录与网络：只存本机，不要请求别的系统。
  Future<IntakeUndo> save(ProviderContainer container, IntakeItem item, IntakeOrigin origin);
}
