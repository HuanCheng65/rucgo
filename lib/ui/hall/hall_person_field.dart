import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../design/components.dart';
import '../../design/motion_kit.dart';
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
            child: RucSwitcher(
              alignment: Alignment.centerLeft,
              resize: true,
              child: SizedBox(
                key: ValueKey(picked?['uid']),
                width: double.infinity,
                child: picked == null
                    ? Text(l10n.hallPersonChoose, style: t.body.copyWith(color: c.textTertiary))
                    : _PersonLine(config: _config, person: picked),
              ),
            ),
          ),
          RucSwitcher(
            fast: true,
            resize: true,
            alignment: Alignment.centerRight,
            child: picked != null
                ? IconButton(
                    key: const ValueKey(true),
                    tooltip: l10n.hallPersonClear,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => onChanged(emptyPersonValue),
                    icon: Icon(Icons.close_rounded, size: 20, color: c.textTertiary),
                  )
                : Icon(key: const ValueKey(false), Icons.search_rounded, size: 20, color: c.textTertiary),
          ),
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
  final _keyword = TextEditingController();

  /// 上一次看到的关键词。控制器在光标移动时也会通知，只有字变了才算改了。
  String _typed = '';

  /// 最近一次发出的关键词；回来的结果不是它的就丢掉，免得慢的旧结果盖住新的。
  String _asked = '';
  List<Map<String, dynamic>>? _rows;

  /// [_rows] 是搜哪个词搜到的。
  String _found = '';
  Object? _error;
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _keyword.addListener(() {
      if (_keyword.text == _typed) return;
      _typed = _keyword.text;
      _changed(_typed);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _keyword.dispose();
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
        _found = keyword;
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
    return RucSheetFrame(
      title: widget.field.label ?? l10n.hallPersonChoose,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.m),
            child: RucSearchField(
              controller: _keyword,
              hint: _hint(l10n),
              autofocus: true,
              busy: _searching,
              // 回车不等防抖，立刻搜；清空时由监听退回没搜过的样子。
              onSubmitted: (text) {
                if (text.trim().isEmpty) return;
                _debounce?.cancel();
                _run(text.trim());
              },
            ),
          ),
          // 没搜、搜到了、没搜到、出错了之间淡入淡出；还在搜的时候留着上一次的结果。
          Flexible(child: RucSwitcher(child: _results(l10n))),
        ],
      ),
    );
  }

  Widget _results(L10n l10n) {
    final t = context.type;
    final c = context.colors;
    final rows = _rows;
    if (_error case final Object error) {
      return Padding(
        key: const ValueKey(#error),
        padding: const EdgeInsets.all(Gap.xl),
        child: Text(
          l10n.hallPersonSearchFailed(errorReason(l10n, error)),
          style: t.body.copyWith(color: c.brand),
        ),
      );
    }
    if (rows == null) return const SizedBox(key: ValueKey(#idle), height: Gap.l);
    if (rows.isEmpty) {
      return Padding(
        key: const ValueKey(#empty),
        padding: const EdgeInsets.all(Gap.xl),
        child: Text(l10n.hallPersonNotFound, style: t.body.copyWith(color: c.textTertiary)),
      );
    }
    return ListView.builder(
      key: ValueKey((#rows, _found)),
      shrinkWrap: true,
      padding: const EdgeInsets.all(Gap.m),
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
    );
  }
}
