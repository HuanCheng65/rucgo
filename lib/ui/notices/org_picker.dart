import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/portal/notice.dart';

/// 选择结果。
///
/// 需要这层包装是因为「选了全部」和「直接关掉弹层」都对应一个空部门，而两者该做
/// 的事不同：前者要清掉筛选并重新取列表，后者什么都不该动。直接返回
/// `NoticeOrg?` 分不开这两种情况。
class OrgChoice {
  const OrgChoice(this.org);

  /// 为空表示不限部门。
  final NoticeOrg? org;
}

/// 选发文部门。一百四十多个，铺开来找不到，所以带搜索。
///
/// 返回 null 表示用户没有做选择（划走或点了弹层外面）。
Future<OrgChoice?> pickOrg(
  BuildContext context, {
  required List<NoticeOrg> orgs,
  required NoticeOrg? selected,
}) {
  return showModalBottomSheet<OrgChoice>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.colors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(Radii.card)),
    ),
    builder: (_) => _OrgPicker(orgs: orgs, selected: selected),
  );
}

class _OrgPicker extends StatefulWidget {
  const _OrgPicker({required this.orgs, required this.selected});

  final List<NoticeOrg> orgs;
  final NoticeOrg? selected;

  @override
  State<_OrgPicker> createState() => _OrgPickerState();
}

class _OrgPickerState extends State<_OrgPicker> {
  final _keyword = TextEditingController();
  String _filter = '';

  @override
  void initState() {
    super.initState();
    // 部门清单已经在本地，逐字过滤不发请求，所以监听每次变化而不是等提交。
    _keyword.addListener(() => setState(() => _filter = _keyword.text.trim()));
  }

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final matches = _filter.isEmpty
        ? widget.orgs
        : [for (final o in widget.orgs) if (o.name.contains(_filter)) o];

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.s),
              child: Text(l10n.filterOrgTitle, style: context.type.cardTitle),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
              child: RucSearchField(
                controller: _keyword,
                hint: l10n.filterOrgSearchHint,
                onSubmitted: (_) {},
              ),
            ),
            Divider(color: c.border, height: 0.5, thickness: 0.5),
            Expanded(
              child: ListView.builder(
                itemCount: matches.length + 1,
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return _row(context, l10n.filterAll,
                        widget.selected == null, const OrgChoice(null));
                  }
                  final org = matches[index - 1];
                  return _row(context, org.name, org.id == widget.selected?.id,
                      OrgChoice(org));
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(
      BuildContext context, String label, bool selected, OrgChoice choice) {
    final c = context.colors;
    return InkWell(
      onTap: () => Navigator.of(context).pop(choice),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  style: context.type.rowTitle
                      .copyWith(color: selected ? c.brand : c.textPrimary)),
            ),
            if (selected) Icon(Icons.check, size: 18, color: c.brand),
          ],
        ),
      ),
    );
  }
}
