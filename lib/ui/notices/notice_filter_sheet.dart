import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/portal/notice.dart';
import '../format.dart';
import 'org_picker.dart';

/// 顶栏筛选入口打开的面板：部门、时间范围、只看未读。
///
/// 分类不在这里——它在列表页上就是一排胶囊，点一下即生效，是最常用的一档，
/// 收进面板反而变慢。这里放的是不常改、改一次要多想一下的几项。
///
/// 面板里的改动不立刻生效，点「确定」才回传。筛选是一组条件，边选边刷会让下面
/// 那份列表反复重取，而用户还没选完。
Future<NoticeQuery?> editNoticeFilters(
  BuildContext context, {
  required NoticeFilters filters,
  required NoticeQuery query,
}) {
  return showModalBottomSheet<NoticeQuery>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.colors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
    ),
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
    final picked = await showDatePicker(
      context: context,
      initialDate: (start ? _draft.from : _draft.to) ?? now,
      // 门户上最早的通知远早于此，但再往前翻没有意义；下界给得宽一点即可。
      firstDate: DateTime(now.year - 10),
      lastDate: now,
    );
    if (picked == null || !mounted) return;
    setState(() => _draft = start
        ? _draft.withRange(from: picked, to: _draft.to)
        : _draft.withRange(from: _draft.from, to: picked));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                    child: Text(l10n.filterTitle, style: context.type.cardTitle)),
                if (_draft.hasSheetFilters)
                  RucTextButton(
                    label: l10n.filterReset,
                    onPressed: () => setState(() => _draft = _draft
                        .withOrg(null)
                        .withRange()
                        .withUnreadOnly(false)),
                  ),
              ],
            ),
            const SizedBox(height: Gap.s),
            _row(
              label: l10n.filterOrg,
              value: _draft.org?.name ?? l10n.filterAll,
              chosen: _draft.org != null,
              onTap: _pickOrg,
            ),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            _row(
              label: l10n.filterFrom,
              value: _draft.from == null
                  ? l10n.filterAny
                  : formatMoment(l10n, _draft.from!),
              chosen: _draft.from != null,
              onTap: () => _pickDate(start: true),
            ),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            _row(
              label: l10n.filterTo,
              value: _draft.to == null
                  ? l10n.filterAny
                  : formatMoment(l10n, _draft.to!),
              chosen: _draft.to != null,
              onTap: () => _pickDate(start: false),
            ),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            // 不用 SwitchListTile：它自带一套内边距与最小高度，和上面几行对不齐。
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Gap.s),
              child: Row(
                children: [
                  Expanded(
                    child: Text(l10n.filterUnreadOnly,
                        style: context.type.rowTitle),
                  ),
                  Switch.adaptive(
                    value: _draft.unreadOnly,
                    activeThumbColor: c.brand,
                    onChanged: (value) =>
                        setState(() => _draft = _draft.withUnreadOnly(value)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: Gap.s),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(_draft),
              style: FilledButton.styleFrom(
                backgroundColor: c.brand,
                minimumSize: const Size.fromHeight(46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(Radii.pill),
                ),
              ),
              child: Text(l10n.filterApply, style: context.type.rowTitle
                  .copyWith(color: c.surface, fontWeight: FontWeight.w500)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row({
    required String label,
    required String value,
    required bool chosen,
    required VoidCallback onTap,
  }) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Gap.m),
        child: Row(
          children: [
            Text(label, style: context.type.rowTitle),
            // 值那一段用 Expanded 独占剩余宽度并右对齐。先前是 Spacer 加
            // Flexible，两者分走剩余空间，箭头因此停在半路而不是行尾。
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: Gap.m, right: Gap.xs),
                child: Text(
                  value,
                  style: context.type.rowTitle
                      .copyWith(color: chosen ? c.brand : c.textTertiary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                ),
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}
