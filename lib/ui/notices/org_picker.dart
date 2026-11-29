import 'package:flutter/material.dart';

import '../../design/components.dart';
import '../../design/sheet.dart';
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
  return showRucSheet<OrgChoice>(
    context: context,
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
    final matches = _filter.isEmpty
        ? widget.orgs
        : [for (final o in widget.orgs) if (o.name.contains(_filter)) o];

    final rows = [
      (l10n.filterAll, widget.selected == null, const OrgChoice(null)),
      for (final org in matches) (org.name, org.id == widget.selected?.id, OrgChoice(org)),
    ];
    return RucSheetFrame(
      title: l10n.filterOrgTitle,
      // 高度定死：逐字过滤时面板不跟着一伸一缩。
      body: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.m),
              child: RucSearchField(
                controller: _keyword,
                hint: l10n.filterOrgSearchHint,
                onSubmitted: (_) {},
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.m),
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final (label, selected, choice) = rows[index];
                  return RucSheetGroupItem(
                    first: index == 0,
                    last: index == rows.length - 1,
                    child: RucSheetOption(
                      label: label,
                      selected: selected,
                      onTap: () => Navigator.of(context).pop(choice),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
