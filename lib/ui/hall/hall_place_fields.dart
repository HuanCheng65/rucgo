import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../state/hall.dart';
import '../../systems/hall/form.dart';
import '../async_view.dart';

/// 点开选择的一栏：显示已选的文字，没选时显示提示。
class _PickRow extends StatelessWidget {
  const _PickRow({required this.text, required this.hint, required this.onTap});

  final String? text;
  final String hint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      child: Row(
        children: [
          Expanded(
            child: Text(text ?? hint, style: t.body.copyWith(color: text == null ? c.textTertiary : c.textPrimary)),
          ),
          Icon(Icons.expand_more_rounded, size: 20, color: c.textTertiary),
        ],
      ),
    );
  }
}

/// 选项面板的外框：标题（右边可带一个按钮）、可滚动的内容。
class _Sheet extends StatelessWidget {
  const _Sheet({required this.title, required this.child, this.action, this.header});

  final String title;
  final Widget? action;
  final Widget? header;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.75),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.l, Gap.l, Gap.s),
                child: Row(children: [Expanded(child: Text(title, style: t.heading)), ?action]),
              ),
              ?header,
              Flexible(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({required this.label, required this.onTap, this.checked = false, this.more = false});

  final String label;
  final VoidCallback onTap;
  final bool checked;

  /// 点了还要往下一级选。
  final bool more;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          children: [
            Expanded(child: Text(label, style: t.rowTitle)),
            if (checked) Icon(Icons.check_rounded, size: 20, color: c.textPrimary),
            if (more) Icon(Icons.chevron_right_rounded, size: 20, color: c.textTertiary),
          ],
        ),
      ),
    );
  }
}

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
          isScrollControlled: true,
          backgroundColor: context.colors.surface,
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
    final t = context.type;
    final c = context.colors;
    final regions = ref.watch(hallRegionsProvider);
    final crumbs = [
      if (_province case final p?) (1, p.label),
      if (_city case final ci?) (2, ci.label),
      if (_area case final a?) (3, a.label),
    ];
    return _Sheet(
      title: widget.field.label ?? l10n.hallChoose,
      // 不要求选全的，选到哪一级都能完成，与网页的「确定」一样。
      action: !_pick.requireFull && _province != null && _step < 4
          ? RucTextButton(label: l10n.actionDone, onPressed: _finish)
          : null,
      header: crumbs.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
              child: Wrap(
                spacing: Gap.xs,
                children: [
                  for (final (level, label) in crumbs)
                    ActionChip(
                      label: Text(label, style: t.rowMeta.copyWith(color: c.textPrimary)),
                      onPressed: () => setState(() => _step = level),
                    ),
                ],
              ),
            ),
      child: RucAsync(
        value: regions,
        onRetry: () => ref.invalidate(hallRegionsProvider),
        data: (all) {
          if (_step == 4) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.l),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _details,
                    autofocus: true,
                    onChanged: (_) => setState(() {}),
                    style: t.body.copyWith(color: c.textPrimary),
                    decoration: InputDecoration(hintText: l10n.hallRegionDetails),
                  ),
                  const SizedBox(height: Gap.m),
                  RucButton(
                    label: l10n.actionDone,
                    primary: true,
                    onPressed: _pick.requireFull && _details.text.trim().isEmpty ? null : _finish,
                  ),
                ],
              ),
            );
          }
          final nodes = switch (_step) {
            1 => [for (final p in all) if (!_pick.hidden.contains(p.value)) p],
            2 => _province!.children,
            _ => _city!.children,
          };
          return ListView(
            shrinkWrap: true,
            children: [
              for (final n in nodes)
                _OptionTile(
                  label: n.label,
                  checked: n.value == switch (_step) { 1 => _province?.value, 2 => _city?.value, _ => _area?.value },
                  more: _step < _pick.levels && (n.children.isNotEmpty || _pick.levels > 3),
                  onTap: () => _choose(_step, n),
                ),
            ],
          );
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
          isScrollControlled: true,
          backgroundColor: context.colors.surface,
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
          ? RucTextButton(
              label: l10n.actionDone,
              onPressed: () {
                final all = countries.requireValue;
                // 照网页 `setSelectData`：按国家列表的顺序存。
                Navigator.of(context).pop([for (final row in all) if (_picked.contains('${row['id']}')) row]);
              },
            )
          : null,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.s),
        child: TextField(
          onChanged: (text) => setState(() => _query = text.trim()),
          style: t.body.copyWith(color: c.textPrimary),
          decoration: InputDecoration(
            hintText: l10n.hallCountrySearch,
            prefixIcon: Icon(Icons.search_rounded, color: c.textTertiary),
          ),
        ),
      ),
      child: RucAsync(
        value: countries,
        onRetry: () => ref.invalidate(hallCountriesProvider),
        data: (all) {
          final shown = [
            for (final row in all)
              if (!_pick.hidden.contains(row['id']) && '${row['name']}'.contains(_query)) row,
          ];
          if (shown.isEmpty) {
            return Padding(
              padding: const EdgeInsets.all(Gap.l),
              child: Text(l10n.hallCountryNotFound, style: t.body.copyWith(color: c.textTertiary)),
            );
          }
          return ListView(
            shrinkWrap: true,
            children: [
              for (final row in shown)
                _OptionTile(
                  label: '${row['name']}',
                  checked: _picked.contains('${row['id']}'),
                  onTap: () {
                    final id = '${row['id']}';
                    if (!_pick.multiple) return Navigator.of(context).pop([row]);
                    setState(() => _picked.contains(id) ? _picked.remove(id) : _picked.add(id));
                  },
                ),
            ],
          );
        },
      ),
    );
  }
}
