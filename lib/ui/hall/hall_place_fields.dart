import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/hall.dart';
import '../../systems/hall/form.dart';
import '../async_view.dart';
import '../booking/change_parts.dart';

/// 点开选择的一栏：显示已选的文字，没选时显示提示。
class _PickRow extends StatelessWidget {
  const _PickRow({required this.text, required this.hint, required this.onTap});

  final String? text;
  final String hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Row(
        children: [
          Expanded(
            child: PickedText(text: text, hint: hint),
          ),
          Icon(Icons.expand_more_rounded, size: 20, color: c.textTertiary),
        ],
      ),
    );
  }
}

/// 选项面板的外框：标题、可滚动的内容，需要时底下一个整宽的「完成」。
class _Sheet extends StatelessWidget {
  const _Sheet({required this.title, required this.child, this.action, this.header});

  final String title;
  final Widget? action;
  final Widget? header;
  final Widget child;

  @override
  Widget build(BuildContext context) => RucSheetFrame(
        title: title,
        action: action,
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [?header, Flexible(child: child)],
        ),
      );
}

/// 选项清单：成块，按需建行。点一项先给一下轻触感。
Widget _options<T>(
  List<T> items, {
  required String Function(T) label,
  required bool Function(T) checked,
  bool Function(T)? more,
  required void Function(T) onTap,
}) =>
    ListView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.m),
      itemCount: items.length,
      itemBuilder: (context, i) {
        final item = items[i];
        return RucSheetGroupItem(
          first: i == 0,
          last: i == items.length - 1,
          child: RucSheetOption(
            label: label(item),
            selected: checked(item),
            chevron: more?.call(item) ?? false,
            onTap: () {
              HapticFeedback.selectionClick();
              onTap(item);
            },
          ),
        );
      },
    );

/// 地区栏：按省、市、区县一级一级选，选到设置要的那一级；要详细地址的最后再填。
class HallRegionEditor extends ConsumerWidget {
  const HallRegionEditor({super.key, required this.field, required this.value, required this.onChanged});

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    String? text;
    try {
      text = formValueText(field, value);
    } on FormatException {
      text = null;
    }
    return _PickRow(
      text: text,
      hint: field.placeholder ?? l10n.hallChoose,
      onTap: () async {
        final picked = await showRucSheet<Map<String, Object?>>(
          context: context,
          builder: (_) => _RegionSheet(field: field),
        );
        if (picked != null) onChanged(picked);
      },
    );
  }
}

class _RegionSheet extends ConsumerStatefulWidget {
  const _RegionSheet({required this.field});

  final HallFormField field;

  @override
  ConsumerState<_RegionSheet> createState() => _RegionSheetState();
}

class _RegionSheetState extends ConsumerState<_RegionSheet> {
  RegionNode? _province;
  RegionNode? _city;
  RegionNode? _area;
  final _details = TextEditingController();

  /// 正在选哪一级：1 省，2 市，3 区县，4 详细地址。
  int _step = 1;

  RegionPick get _pick => widget.field.region!;

  @override
  void dispose() {
    _details.dispose();
    super.dispose();
  }

  void _finish() {
    Navigator.of(context).pop(regionValue(
      widget.field.initial,
      province: _province,
      city: _city,
      area: _area,
      details: _details.text.trim(),
    ));
  }

  /// 选了第 [level] 级的 [node]。照网页 `getvalue`／`getarea`：下面没有了，而设置
  /// 要详细地址，就直接去填详细地址；设置只到这一级，或下面没有了，就选完。
  void _choose(int level, RegionNode node) {
    setState(() {
      switch (level) {
        case 1:
          _province = node;
          _city = null;
          _area = null;
        case 2:
          _city = node;
          _area = null;
        default:
          _area = node;
      }
    });
    if (_pick.levels <= level) return _finish();
    if (node.children.isEmpty) {
      if (_pick.levels > 3) return setState(() => _step = 4);
      return _finish();
    }
    setState(() => _step = level + 1);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final regions = ref.watch(hallRegionsProvider);
    final crumbs = [
      if (_province case final p?) (1, p.label),
      if (_city case final ci?) (2, ci.label),
      if (_area case final a?) (3, a.label),
    ];
    return _Sheet(
      title: widget.field.label ?? l10n.hallChoose,
      // 不要求选全的，选到哪一级都能完成，与网页的「确定」一样；填详细地址那一步也由
      // 这个按钮完成。
      action: _step == 4
          ? RucButton(
              label: l10n.actionDone,
              primary: true,
              onPressed: _pick.requireFull && _details.text.trim().isEmpty ? null : _finish,
            )
          : !_pick.requireFull && _province != null
              ? RucButton(label: l10n.actionDone, primary: true, onPressed: _finish)
              : null,
      header: RucMaybe(
        child: crumbs.isEmpty
            ? null
            : Padding(
                padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.s),
                child: WrapChanges(
                  children: [
                    for (final (level, label) in crumbs)
                      RucSwitcher(
                        key: ValueKey(level),
                        fast: true,
                        resize: true,
                        alignment: Alignment.centerLeft,
                        child: RucChip(
                          key: ValueKey(label),
                          label: label,
                          muted: true,
                          selected: false,
                          onPressed: () => setState(() => _step = level),
                        ),
                      ),
                  ],
                ),
              ),
      ),
      child: RucAsync(
        value: regions,
        onRetry: () => ref.invalidate(hallRegionsProvider),
        // 一级换到下一级淡入淡出。
        data: (all) => RucSwitcher(child: _level(l10n, all)),
      ),
    );
  }

  Widget _level(L10n l10n, List<RegionNode> all) {
    final step = _step;
    if (step == 4) {
      return Padding(
        key: const ValueKey(4),
        padding: const EdgeInsets.fromLTRB(Gap.m, Gap.s, Gap.m, Gap.m),
        child: RucTextField(
          controller: _details,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          hint: l10n.hallRegionDetails,
        ),
      );
    }
    final nodes = switch (step) {
      1 => [for (final p in all) if (!_pick.hidden.contains(p.value)) p],
      2 => _province!.children,
      _ => _city!.children,
    };
    final current = switch (step) { 1 => _province?.value, 2 => _city?.value, _ => _area?.value };
    return KeyedSubtree(
      key: ValueKey(step),
      child: _options(
        nodes,
        label: (n) => n.label,
        checked: (n) => n.value == current,
        more: (n) => step < _pick.levels && (n.children.isNotEmpty || _pick.levels > 3),
        onTap: (n) {
          // 正在淡出的上一级不再接点击。
          if (step == _step) _choose(step, n);
        },
      ),
    );
  }
}

/// 国家／地区栏：带搜索的列表，可单选或多选；存的是选中国家的原样 `{id, name}`。
class HallCountryEditor extends ConsumerWidget {
  const HallCountryEditor({super.key, required this.field, required this.value, required this.onChanged});

  final HallFormField field;
  final Object? value;
  final ValueChanged<Object?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10n.of(context);
    String? text;
    try {
      text = formValueText(field, value);
    } on FormatException {
      text = null;
    }
    final picked = {
      for (final c in value is List ? value as List : const []) if (c is Map) '${c['id']}',
    };
    return _PickRow(
      text: text,
      hint: field.placeholder ?? l10n.hallChoose,
      onTap: () async {
        final rows = await showRucSheet<List<Map<String, dynamic>>>(
          context: context,
          builder: (_) => _CountrySheet(field: field, picked: picked),
        );
        if (rows != null) onChanged(rows);
      },
    );
  }
}

class _CountrySheet extends ConsumerStatefulWidget {
  const _CountrySheet({required this.field, required this.picked});

  final HallFormField field;
  final Set<String> picked;

  @override
  ConsumerState<_CountrySheet> createState() => _CountrySheetState();
}

class _CountrySheetState extends ConsumerState<_CountrySheet> {
  late final Set<String> _picked = {...widget.picked};
  String _query = '';
  final _keyword = TextEditingController();

  @override
  void initState() {
    super.initState();
    _keyword.addListener(() => setState(() => _query = _keyword.text.trim()));
  }

  @override
  void dispose() {
    _keyword.dispose();
    super.dispose();
  }

  CountryPick get _pick => widget.field.country!;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final countries = ref.watch(hallCountriesProvider);
    return _Sheet(
      title: widget.field.label ?? l10n.hallChoose,
      action: _pick.multiple
          ? RucButton(
              label: l10n.actionDone,
              primary: true,
              onPressed: () {
                final all = countries.requireValue;
                // 照网页 `setSelectData`：按国家列表的顺序存。
                Navigator.of(context).pop([for (final row in all) if (_picked.contains('${row['id']}')) row]);
              },
            )
          : null,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.m, 0, Gap.m, Gap.s),
        // 边输边筛，回车不另做什么。
        child: RucSearchField(controller: _keyword, hint: l10n.hallCountrySearch, onSubmitted: (_) {}),
      ),
      child: RucAsync(
        value: countries,
        onRetry: () => ref.invalidate(hallCountriesProvider),
        data: (all) {
          final shown = [
            for (final row in all)
              if (!_pick.hidden.contains(row['id']) && '${row['name']}'.contains(_query)) row,
          ];
          return RucSwitcher(
            child: shown.isEmpty
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.xl, Gap.l),
                    child: Text(l10n.hallCountryNotFound, style: t.body.copyWith(color: c.textTertiary)),
                  )
                : _options(
                    shown,
                    label: (row) => '${row['name']}',
                    checked: (row) => _picked.contains('${row['id']}'),
                    onTap: (row) {
                      final id = '${row['id']}';
                      if (!_pick.multiple) return Navigator.of(context).pop([row]);
                      setState(() => _picked.contains(id) ? _picked.remove(id) : _picked.add(id));
                    },
                  ),
          );
        },
      ),
    );
  }
}
