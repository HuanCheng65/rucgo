import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/dialogs.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/portal/notice.dart';
import '../format.dart';
import '../settings/settings_widgets.dart';
import 'org_picker.dart';

/// 顶栏筛选入口打开的面板：部门、时间范围、只看未读。
///
/// 分类不在这里——它在列表页上就是一排胶囊，点一下即生效，是最常用的一档，
/// 收进面板反而变慢。这里放的是不常改、改一次要多想一下的几项。
///
/// 面板里的改动不立刻生效，点「完成」才回传。筛选是一组条件，边选边刷会让下面
/// 那份列表反复重取，而用户还没选完。
Future<NoticeQuery?> editNoticeFilters(
  BuildContext context, {
  required NoticeFilters filters,
  required NoticeQuery query,
}) {
  return showRucSheet<NoticeQuery>(
    context: context,
    builder: (_) => _FilterSheet(filters: filters, query: query),
  );
}

class _FilterSheet extends StatefulWidget {
  const _FilterSheet({required this.filters, required this.query});

  final NoticeFilters filters;
  final NoticeQuery query;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late NoticeQuery _draft = widget.query;

  Future<void> _pickOrg() async {
    final choice = await pickOrg(context,
        orgs: widget.filters.orgs, selected: _draft.org);
    if (choice == null || !mounted) return;
    setState(() => _draft = _draft.withOrg(choice.org));
  }

  Future<void> _pickDate({required bool start}) async {
    final now = DateTime.now();
    final l10n = L10n.of(context);
    // 起止互相卡住：选不出起始晚于截止、什么都筛不到的一段。
    // 门户上最早的通知远早于十年前，但再往前翻没有意义；下界给得宽一点即可。
    final first = start ? DateTime(now.year - 10) : _draft.from ?? DateTime(now.year - 10);
    final last = start ? _draft.to ?? now : now;
    final initial = (start ? _draft.from : _draft.to) ?? last;
    final picked = await showRucDatePicker(
      context,
      initialDate: initial.isBefore(first) ? first : (initial.isAfter(last) ? last : initial),
      firstDate: first,
      lastDate: last,
      confirm: l10n.actionDone,
      dismiss: l10n.actionCancel,
    );
    if (picked == null || !mounted) return;
    setState(() => _draft = start
        ? _draft.withRange(from: picked, to: _draft.to)
        : _draft.withRange(from: _draft.from, to: picked));
  }

  /// 一头的日期。选了的能单独清掉，不必整张重置。
  Widget _date(String label, DateTime? date, {required bool start, required VoidCallback onClear}) {
    final l10n = L10n.of(context);
    return RucSheetOption(
      label: label,
      value: date == null ? l10n.filterAny : formatDate(l10n, date),
      chevron: date == null,
      onTap: () => _pickDate(start: start),
      trailing: date == null
          ? null
          : IconButton(
              tooltip: l10n.filterClearDate,
              onPressed: () => setState(onClear),
              icon: Icon(Icons.close_rounded, size: 20, color: context.colors.textTertiary),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    return RucSheetFrame(
      title: l10n.filterTitle,
      trailing: _draft.hasSheetFilters
          ? (
              label: l10n.filterReset,
              onTap: () => setState(() =>
                  _draft = _draft.withOrg(null).withRange().withUnreadOnly(false)),
            )
          : null,
      action: RucButton(
        label: l10n.actionDone,
        primary: true,
        onPressed: () => Navigator.of(context).pop(_draft),
      ),
      children: [
        RucSheetGroup(children: [
          RucSheetOption(
            label: l10n.filterOrg,
            value: _draft.org?.name ?? l10n.filterAll,
            chevron: true,
            onTap: _pickOrg,
          ),
          _date(l10n.filterFrom, _draft.from,
              start: true, onClear: () => _draft = _draft.withRange(to: _draft.to)),
          _date(l10n.filterTo, _draft.to,
              start: false, onClear: () => _draft = _draft.withRange(from: _draft.from)),
        ]),
        RucSheetGroup(children: [
          RucSheetOption(
            label: l10n.filterUnreadOnly,
            onTap: () => setState(() => _draft = _draft.withUnreadOnly(!_draft.unreadOnly)),
            trailing: RucSwitch(
              value: _draft.unreadOnly,
              onChanged: (value) => setState(() => _draft = _draft.withUnreadOnly(value)),
            ),
          ),
        ]),
      ],
    );
  }
}
