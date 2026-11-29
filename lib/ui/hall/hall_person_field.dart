import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/sheet.dart';
import '../../design/tokens.dart';
import '../../l10n/l10n.dart';
import '../../systems/hall/form.dart';
import '../failure.dart';

/// 按关键词搜人，返回搜索结果的原样一行一行（见 `HallRepository.searchPeople`）。
typedef HallPeopleSearch = Future<List<Map<String, dynamic>>> Function(String keyword);

/// 人员搜索栏（选审批人、收件人）：显示已选的人，点开搜索选择。
class HallPersonEditor extends StatelessWidget {
  const HallPersonEditor({
    super.key,
    required this.field,
    required this.value,
    required this.search,
    required this.onChanged,
  });

  final HallFormField field;
  final Object? value;
  final HallPeopleSearch search;
  final ValueChanged<Object?> onChanged;

  PersonSearch get _config => field.person!;

  Future<void> _pick(BuildContext context) async {
    final row = await showRucSheet<Map<String, dynamic>>(
      context: context,
      builder: (_) => _PersonSheet(field: field, search: search),
    );
    if (row != null) onChanged(personValue(_config, row));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final picked = value is Map && '${(value as Map)['uid'] ?? ''}'.isNotEmpty ? value as Map : null;
    return InkWell(
      onTap: () => _pick(context),
      child: Row(
        children: [
          Expanded(
            child: picked == null
                ? Text(l10n.hallPersonChoose, style: t.body.copyWith(color: c.textTertiary))
                : _PersonLine(config: _config, person: picked),
          ),
          if (picked != null)
            IconButton(
              tooltip: l10n.hallPersonClear,
              visualDensity: VisualDensity.compact,
              onPressed: () => onChanged(emptyPersonValue),
              icon: Icon(Icons.close_rounded, size: 20, color: c.textTertiary),
            )
          else
            Icon(Icons.search_rounded, size: 20, color: c.textTertiary),
        ],
      ),
    );
  }
}

/// 一个人：姓名在前，其余按这一栏的显示方式（工号、学院……）排在后面。
class _PersonLine extends StatelessWidget {
  const _PersonLine({required this.config, required this.person});

  final PersonSearch config;
  final Map person;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    final c = context.colors;
    final rest = [
      for (final f in config.shownFields.skip(1))
        if ('${person[f] ?? ''}'.trim().isNotEmpty) '${person[f]}'.trim(),
    ];
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: '${person['name'] ?? ''}'.trim(), style: t.body.copyWith(color: c.textPrimary)),
        if (rest.isNotEmpty) TextSpan(text: '  ${rest.join(' · ')}', style: t.rowMeta.copyWith(color: c.textTertiary)),
      ]),
    );
  }
}

class _PersonSheet extends StatefulWidget {
  const _PersonSheet({required this.field, required this.search});

  final HallFormField field;
  final HallPeopleSearch search;

  @override
  State<_PersonSheet> createState() => _PersonSheetState();
}

class _PersonSheetState extends State<_PersonSheet> {
  Timer? _debounce;

  /// 最近一次发出的关键词；回来的结果不是它的就丢掉，免得慢的旧结果盖住新的。
  String _asked = '';
  List<Map<String, dynamic>>? _rows;
  Object? _error;
  bool _searching = false;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  /// 与网页一样，停止输入半秒后再搜。
  void _changed(String text) {
    _debounce?.cancel();
    final keyword = text.trim();
    if (keyword.isEmpty) {
      setState(() {
        _asked = '';
        _rows = null;
        _error = null;
        _searching = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 500), () => _run(keyword));
  }

  Future<void> _run(String keyword) async {
    setState(() {
      _asked = keyword;
      _searching = true;
      _error = null;
    });
    try {
      final rows = await widget.search(keyword);
      if (!mounted || keyword != _asked) return;
      setState(() {
        _rows = rows;
        _searching = false;
      });
    } on Exception catch (error) {
      // 搜索失败在面板里说明，用户改关键词就会重搜；不关掉面板。
      if (!mounted || keyword != _asked) return;
      setState(() {
        _error = error;
        _searching = false;
      });
    }
  }

  String _hint(L10n l10n) {
    if (widget.field.placeholder case final String custom) return custom;
    final fields = widget.field.person!.fields;
    return switch (fields) {
      ['name'] => l10n.hallPersonSearchName,
      ['number'] => l10n.hallPersonSearchNumber,
      _ => l10n.hallPersonSearchAny,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final t = context.type;
    final c = context.colors;
    final rows = _rows;
    return RucSheetFrame(
      title: widget.field.label ?? l10n.hallPersonChoose,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.m),
            child: TextField(
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: _changed,
              onSubmitted: (text) {
                _debounce?.cancel();
                if (text.trim().isNotEmpty) _run(text.trim());
              },
              style: t.body.copyWith(color: c.textPrimary),
              decoration: InputDecoration(
                hintText: _hint(l10n),
                hintStyle: t.body.copyWith(color: c.textTertiary),
                prefixIcon: Icon(Icons.search_rounded, color: c.textTertiary),
                suffixIcon: _searching
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : null,
              ),
            ),
          ),
          if (_error case final Object error)
            Padding(
              padding: const EdgeInsets.all(Gap.xl),
              child: Text(
                l10n.hallPersonSearchFailed(errorReason(l10n, error)),
                style: t.body.copyWith(color: c.brand),
              ),
            )
          else if (rows != null && rows.isEmpty && !_searching)
            Padding(
              padding: const EdgeInsets.all(Gap.xl),
              child: Text(l10n.hallPersonNotFound, style: t.body.copyWith(color: c.textTertiary)),
            )
          else if (rows != null)
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m, Gap.m, Gap.m),
                itemCount: rows.length,
                itemBuilder: (context, i) => RucSheetGroupItem(
                  first: i == 0,
                  last: i == rows.length - 1,
                  child: InkWell(
                    onTap: () {
                      HapticFeedback.selectionClick();
                      Navigator.of(context).pop(rows[i]);
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
                      child: _PersonLine(config: widget.field.person!, person: rows[i]),
                    ),
                  ),
                ),
              ),
            )
          else
            const SizedBox(height: Gap.l),
        ],
      ),
    );
  }
}
