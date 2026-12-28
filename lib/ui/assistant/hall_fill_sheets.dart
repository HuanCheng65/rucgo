part of 'action_cards.dart';

// 代填申请卡的全表面板与行面板。卡片上只放摘要（见 [HallFillView]），点任一行打开
// 全表：系统带出的只读，各栏点开用 [_FillSheet] 改，重复表逐行列出、可增删；添加或
// 编辑一行再弹一层，按表单定义逐列生成。行面板里每改一处都写进草稿、过一遍规则，
// 关掉而没按「添加」「完成」的，整张表换回打开前的样子。

/// 系统带出、不能改的栏：放在卡片摘要上说明这次办的是什么（空间、时段）。个人信息
/// （姓名、学号）只在全表里列。
List<HallFillField> _facts(HallFilling filling) => [
      for (final f in filling.fields)
        if (!f.editable && f.field.kind != FieldKind.user && _shown(filling, f)) f,
    ];

/// 系统带出、有值的栏（全表里的只读一组）。
List<HallFillField> _systemFields(HallFilling filling) => [
      for (final f in filling.fields)
        if (!f.editable && _shown(filling, f)) f,
    ];

bool _shown(HallFilling filling, HallFillField f) =>
    !HallFilling.isAttachment(f) && f.field.kind != FieldKind.images && filling.textOf(f) != null;

/// 用户要填的栏：本人声明（按提交即确认）与附件（另有文件位）以外。
List<HallFillField> _inputs(HallFilling filling) => [
      for (final f in filling.fields)
        if (f.editable && !filling.isConfirmation(f) && !HallFilling.isAttachment(f)) f,
    ];

/// 表的各行是人（「其他申请人」「同行人员」）：按人数说。
bool _ofPeople(HallFillTable t) => RegExp(r'(人|人员|成员)$').hasMatch(t.label);

/// 「其他申请人」这样的表：本人另算，卡片上先列一个「本人」。
bool _withSelf(HallFillTable t) => t.label.startsWith('其他') && _ofPeople(t);

/// 一行叫什么：「其他申请人」的一行是「申请人」。
String _rowNoun(HallFillTable t) => t.label.startsWith('其他') && t.label.length > 2 ? t.label.substring(2) : t.label;

/// 列名去掉表名打头的部分：「其他申请人」表里的「其他申请人学号」只说「学号」。
String _columnName(HallFillTable t, String label) =>
    label.startsWith(t.label) && label.length > t.label.length ? label.substring(t.label.length) : label;

/// 第 [index] 行还空着的必填列，按 [_columnName] 说。
List<String> _rowGaps(HallFilling filling, HallFillTable t, int index) =>
    [for (final g in filling.rowGaps(t, index)) _columnName(t, g)];

/// 还没填好的：必填栏、各行缺的列、还差的人数、必选的附件。卡片上「待补充」一行写它，
/// 有它就不能提交。
List<String> _gaps(L10n l10n, HallFilling filling) => [
      for (final f in filling.missing) f.label,
      for (final t in filling.tables)
        if (t.editable) ...[
          for (final i in filling.filledRows(t))
            if (_rowGaps(filling, t, i) case final gaps when gaps.isNotEmpty)
              l10n.assistantRowGaps(
                filling.rowName(t, filling.rowsOf(t)[i]) ?? l10n.assistantRowNumber(i + 1),
                gaps.join(l10n.listSeparator),
              ),
          if (t.growable && filling.rowsNeeded(t) > 0)
            _ofPeople(t)
                ? l10n.assistantPeopleNeeded(t.label, filling.rowsNeeded(t))
                : l10n.assistantRowsNeeded(t.label, filling.rowsNeeded(t)),
          if (!t.growable && filling.missingTables.contains(t)) t.label,
        ],
      for (final a in filling.missingAttachments) filling.attachmentLabel(a),
    ];

/// App 里填不了的时候（规则显示出认不出的控件）：整张表转到网页。
class _WebExit extends StatelessWidget {
  const _WebExit({required this.filling});

  final HallFilling filling;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.assistantFillOnWeb, style: t.rowMeta.copyWith(color: c.textSecondary)),
          const SizedBox(height: Gap.s),
          RucOutlineButton(
            label: l10n.assistantOpenWeb,
            onPressed: () => openInApp(context, filling.webEntry, filling.matter.name),
          ),
        ],
      ),
    );
  }
}

/// 卡片上的一个小标签：重复表的一行（人名），缺项的标红。
class _RowTag extends StatelessWidget {
  const _RowTag({required this.label, this.missing = false});

  final String label;
  final bool missing;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Gap.s, vertical: 2),
      decoration: ShapeDecoration(color: missing ? c.brandMuted : c.surfaceMuted, shape: rucShape(Radii.mark)),
      child: Text(label, style: t.rowMeta.copyWith(color: missing ? c.brandOnMuted : c.textPrimary)),
    );
  }
}

/// 卡片摘要里的一行：名字在左，右边是一排标签或一段标红的字。版式同 [RucFieldRow]；右边的
/// 换了也同它一样原地淡换，所以 [child] 要带 key。
class _SummaryRow extends StatelessWidget {
  const _SummaryRow({required this.label, required this.child, this.onTap});

  final String label;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.4),
              child: Text(label, style: t.rowTitle),
            ),
            const SizedBox(width: Gap.m),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: RucSwitcher(resize: true, alignment: Alignment.topRight, child: child),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 卡片摘要里的一张重复表：能逐行填的，每行一个标签（「本人」打头）；行由系统带出
/// 的，照旧一行一条。
class _TableSummary extends StatelessWidget {
  const _TableSummary({required this.filling, required this.table, required this.onTap});

  final HallFilling filling;
  final HallFillTable table;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final rows = filling.rowsOf(table);
    if (!table.growable) {
      return RucFieldRow(
        label: table.label,
        value: [for (final row in rows) _rowLine(l10n, filling, table.repeat, row)].join('\n'),
        placeholder: l10n.assistantNotFilled,
        wrap: true,
        onTap: onTap,
      );
    }
    final filled = filling.filledRows(table);
    final tags = [
      if (_withSelf(table)) (label: l10n.assistantSelf, missing: false),
      for (final i in filled)
        (
          label: filling.rowName(table, rows[i]) ?? l10n.assistantRowNumber(i + 1),
          missing: filling.rowGaps(table, i).isNotEmpty,
        ),
    ];
    return _SummaryRow(
      label: table.label,
      onTap: onTap,
      child: filled.isEmpty && !_withSelf(table)
          ? Text(l10n.assistantNotFilled, style: t.rowTitle.copyWith(color: c.textTertiary))
          : Wrap(
              key: ValueKey(tags.join()),
              alignment: WrapAlignment.end,
              spacing: Gap.xs + 2,
              runSpacing: Gap.xs + 2,
              children: [for (final tag in tags) _RowTag(label: tag.label, missing: tag.missing)],
            ),
    );
  }
}

/// 全表：卡片上点任一行打开。
class _HallFormSheet extends StatefulWidget {
  const _HallFormSheet({required this.filling, required this.locked});

  final HallFilling filling;

  /// 已提交或正在提交：只看不改。
  final bool locked;

  @override
  State<_HallFormSheet> createState() => _HallFormSheetState();
}

class _HallFormSheetState extends State<_HallFormSheet> {
  HallFilling get _filling => widget.filling;

  Future<void> _editField(HallFillField field) async {
    await showRucSheet<bool>(context: context, builder: (_) => _FillSheet(filling: _filling, field: field));
  }

  /// 添加（[index] 为空）或编辑一行。没按「添加」「完成」就关掉的，整表换回打开前的样子。
  Future<void> _openRow(HallFillTable table, int? index) async {
    final before = [for (final r in _filling.rowsOf(table)) {...r}];
    final int at;
    try {
      at = index ?? await _filling.openRow(table);
    } on ToolUnavailable {
      return;
    }
    if (!mounted) return;
    final kept = await showRucSheet<bool>(
      context: context,
      builder: (_) => _RowSheet(filling: _filling, table: table, index: at, adding: index == null),
    );
    if (kept == true) return;
    try {
      await _filling.restoreRows(table, before);
    } on ToolUnavailable {
      // 换回去以后规则仍要网页填写：面板上给转网页的入口（[_WebExit]）。
    }
  }

  Future<void> _removeRow(HallFillTable table, int index) async {
    _removing = (table: table.id, index: index);
    try {
      await _filling.removeRow(table, index);
    } on ToolUnavailable {
      // 同上：面板上给转网页的入口。
    }
  }

  /// 各张表每一行的编号：行本身没有，删中间一行时靠它认出收起的是哪一行。
  final _rowKeys = <String, List<Key>>{};
  ({String table, int index})? _removing;

  List<Key> _keysOf(HallFillTable table, int count) {
    final keys = _rowKeys[table.id] ??= [];
    if (_removing case (table: final id, :final index) when id == table.id && count < keys.length) {
      keys.removeAt(index);
      _removing = null;
    }
    while (keys.length > count) {
      keys.removeLast();
    }
    while (keys.length < count) {
      keys.add(UniqueKey());
    }
    return keys;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return ListenableBuilder(
      listenable: _filling,
      builder: (context, _) {
        final locked = widget.locked || _filling.state != HallFillState.filling || _filling.busy;
        final system = _systemFields(_filling);
        final inputs = _inputs(_filling);
        final files = [for (final a in _filling.attachments) if (a.table == null) a];
        return RucSheetFrame(
          title: _filling.matter.name,
          trailing: (label: l10n.actionDone, onTap: () => Navigator.of(context).pop()),
          children: [
            RucMaybe(child: _filling.needsWeb && !locked ? _WebExit(filling: _filling) : null),
            if (system.isNotEmpty)
              RucSheetGroup(
                label: _filling.reserveId == null ? l10n.assistantBasicInfo : l10n.assistantReservationInfo,
                children: [for (final f in system) RucSheetFact(label: f.label, value: _filling.textOf(f)!)],
              ),
            if (inputs.isNotEmpty)
              RucSheetGroup(
                label: l10n.assistantApplicationInfo,
                children: [
                  for (final f in inputs)
                    RucSheetOption(
                      label: f.label,
                      value: _filling.textOf(f),
                      trailing: _filling.textOf(f) == null
                          ? Text(
                              f.required ? l10n.assistantRequired : l10n.assistantOptional,
                              style: t.body.copyWith(color: f.required ? c.brand : c.textTertiary),
                            )
                          : null,
                      onTap: locked ? null : () => _editField(f),
                    ),
                ],
              ),
            if (files.isNotEmpty)
              RucSheetGroup(
                label: l10n.assistantAttachments,
                children: [
                  for (final a in files) _AttachmentSlot(filling: _filling, slot: a, title: a.label, locked: locked),
                ],
              ),
            for (final table in _filling.tables)
              if (_tableGroup(context, table, locked) case final Widget group) group,
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.s),
              child: Text(l10n.assistantSyncHint, style: t.rowMeta.copyWith(color: c.textTertiary)),
            ),
          ],
        );
      },
    );
  }

  /// 一张重复表的一组：组名写人数与最少几人；能增删行的列出填了的行、末尾「添加」，
  /// 行由系统带出的列出各行、只能改可写的列。一行都没有、又不能添的不列。
  Widget? _tableGroup(BuildContext context, HallFillTable table, bool locked) {
    final l10n = L10n.of(context);
    final rows = _filling.rowsOf(table);
    final shown = table.growable ? _filling.filledRows(table) : [for (var i = 0; i < rows.length; i++) i];
    final addable = table.growable && !locked;
    if (shown.isEmpty && !addable) return null;
    final count = shown.length;
    final min = _filling.minRows(table);
    final people = _ofPeople(table);
    final keys = _keysOf(table, rows.length);
    return RucSheetGroup(
      label: switch ((people, min > 0 && table.growable)) {
        (true, true) => l10n.assistantTablePeopleMin(table.label, count, min),
        (true, false) => l10n.assistantTablePeople(table.label, count),
        (false, true) => l10n.assistantTableRowsMin(table.label, count, min),
        (false, false) => l10n.assistantTableRows(table.label, count),
      },
      children: [
        // 发丝线跟着上面那一行一起收走。
        RucColumnChanges(
          children: [
            for (final (n, i) in shown.indexed)
              Column(
                key: keys[i],
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _RowTile(
                    title: _filling.rowName(table, rows[i]) ?? l10n.assistantRowNumber(i + 1),
                    gaps: _rowGaps(_filling, table, i),
                    rest: _rowRest(table, rows[i]),
                    onTap: locked || !table.editable ? null : () => _openRow(table, i),
                    onRemove: !locked && _filling.canRemoveRow(table) ? () => _removeRow(table, i) : null,
                  ),
                  if (addable || n < shown.length - 1) const Divider(),
                ],
              ),
            if (addable)
              _AddRowTile(
                key: const ValueKey('add'),
                label: l10n.assistantAddRow(_rowNoun(table)),
                onTap: _filling.canAddRow(table) ? () => _openRow(table, null) : null,
              ),
          ],
        ),
      ],
    );
  }

  /// 一行的附注：名字以外的头两格。
  String _rowRest(HallFillTable table, Map<String, Object?> row) {
    final name = _filling.rowName(table, row);
    return [
      for (final col in _filling.rowColumns(table))
        if (_filling.cellText(col, row) case final String text when text != name) text,
    ].take(2).join(' · ');
  }
}

/// 全表里重复表的一行：名字，下面一行是其余两格，缺项时换成标红的「待补充：……」。要画的字
/// 都给现成的：删掉以后收起的那一段时间里，草稿里已经没有这一行了。
class _RowTile extends StatelessWidget {
  const _RowTile({required this.title, required this.gaps, required this.rest, this.onTap, this.onRemove});

  final String title;
  final List<String> gaps;
  final String rest;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final meta = gaps.isNotEmpty ? l10n.assistantRowMissing(gaps.join(l10n.listSeparator)) : rest;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: RucSheetOption.height),
        child: Padding(
          padding: EdgeInsets.fromLTRB(Gap.l, Gap.s, onRemove == null ? Gap.l : Gap.xs, Gap.s),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: t.rowTitle),
                    RucSwitcher(
                      resize: true,
                      alignment: Alignment.topLeft,
                      child: meta.isEmpty
                          ? const SizedBox.shrink()
                          : Padding(
                              key: ValueKey(meta),
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                meta,
                                style: t.rowMeta.copyWith(color: gaps.isNotEmpty ? c.brand : c.textSecondary),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              if (onRemove case final VoidCallback remove)
                IconButton(
                  tooltip: l10n.assistantRemoveRow,
                  onPressed: remove,
                  icon: Icon(Icons.close_rounded, size: 20, color: c.textTertiary),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「＋ 添加申请人」：到了最多行数时淡下去。
class _AddRowTile extends StatelessWidget {
  const _AddRowTile({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final t = context.type;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: RucSheetOption.height),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.l),
          child: FadedTint(
            faded: onTap == null,
            builder: (context, tint) => Row(
              children: [
                Icon(Icons.add_rounded, size: 20, color: tint(c.textPrimary)),
                const SizedBox(width: Gap.s),
                Text(label, style: t.button.copyWith(color: tint(c.textPrimary))),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 添加或编辑重复表的一行：上面是「往次填写」（只在添加时），一点整行带入；下面按表单
/// 定义逐列生成。改动直接写进草稿那一行，过一遍规则，缺的列与规则给的问题标在
/// 那一列下面。
class _RowSheet extends StatefulWidget {
  const _RowSheet({required this.filling, required this.table, required this.index, required this.adding});

  final HallFilling filling;
  final HallFillTable table;
  final int index;
  final bool adding;

  @override
  State<_RowSheet> createState() => _RowSheetState();
}

class _RowSheetState extends State<_RowSheet> {
  HallFilling get _filling => widget.filling;
  HallFillTable get _table => widget.table;
  int get _index => widget.index;

  /// 文字列的输入框：列键 → 输入框。改了等一会儿再写进草稿，免得每个字都跑一遍规则。
  late final Map<String, TextEditingController> _inputs = {
    for (final c in _filling.rowColumns(_table))
      if (_typed(c)) c.key: TextEditingController(text: _filling.cellText(c, _row) ?? ''),
  };
  final _timers = <String, Timer>{};

  /// 从「往次填写」带入的那一行，与带入后的样子：按「添加」时还是这个样子，就记下沿用自哪次。
  PastRow? _past;
  String? _pastKey;

  /// 人员列按名字搜出的几位：列键 → 候选。
  final _people = <String, List<Map<String, dynamic>>>{};

  /// 各列的问题（认不出的值、规则给的提示）：列键 → 原话；不属于哪一列的放在 null 下。
  Map<String?, String> _errors = const {};

  bool _busy = false;

  Map<String, Object?> get _row => _filling.rowsOf(_table)[_index];

  List<String?> _texts() => [for (final c in _filling.rowColumns(_table)) _filling.cellText(c, _row)];

  /// 打开时这一行的样子：按「完成」时没改过就不算用户填的（只是点开看了看）。
  late final List<String?> _before;

  @override
  void initState() {
    super.initState();
    _before = _texts();
  }

  static bool _typed(HallFormField c) => const {
        FieldKind.text,
        FieldKind.multiline,
        FieldKind.number,
        FieldKind.user,
        FieldKind.person,
      }.contains(c.kind);

  @override
  void dispose() {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    for (final input in _inputs.values) {
      input.dispose();
    }
    super.dispose();
  }

  /// 做一处改动，再查一遍这一行。认不出的值标在 [column] 下面。
  Future<void> _apply(HallFormField? column, Future<void> Function() change) async {
    final l10n = L10n.of(context);
    setState(() => _busy = true);
    final errors = {..._errors}..remove(column?.key);
    try {
      await change();
    } on ToolArgumentError catch (e) {
      errors[column?.key] = e.message;
    } on ToolUnavailable {
      // 规则显示出 App 认不出的控件：面板上给转网页的入口（[_WebExit]）。
    }
    final found = await _filling.problems(
      missing: (_) => '',
      missingInRow: (_, _) => '',
      tooShort: l10n.hallTooShort,
      tooLong: l10n.hallTooLong,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      _errors = {
        for (final MapEntry(:key, :value) in errors.entries)
          if (key != null || value.isNotEmpty) key: value,
        for (final p in found)
          if (p.row == _index && p.key == _table.repeat.key && !p.missing && p.message.isNotEmpty) p.column: p.message,
      };
    });
  }

  void _typedLater(HallFormField column, String text) {
    _timers[column.key]?.cancel();
    _timers[column.key] = Timer(const Duration(milliseconds: 400), () => _commitTyped(column));
  }

  Future<void> _commitTyped(HallFormField column) async {
    _timers.remove(column.key)?.cancel();
    final text = _inputs[column.key]!.text.trim();
    if (text == (_filling.cellText(column, _row) ?? '')) return;
    // 人员列按名字认：只对得上一位才填上，几位的列出候选。
    if (column.kind == FieldKind.person) {
      if (text.isEmpty) return _apply(column, () => _filling.setCell(_table, _index, column, _table.repeat.blankRow[column.key]));
      final found = await _filling.searchPeople(_filling.cellField(_table, column), text);
      if (!mounted) return;
      if (found.length == 1) return _apply(column, () => _filling.setCell(_table, _index, column, personValue(column.person!, found.single)));
      setState(() {
        _people[column.key] = found;
        _errors = {..._errors, column.key: found.isEmpty ? L10n.of(context).assistantPersonNotFound : ''};
      });
      return;
    }
    await _apply(column, () => text.isEmpty
        ? _filling.setCell(_table, _index, column, _table.repeat.blankRow[column.key])
        : _filling.fillCell(_table, _index, column, text));
  }

  Future<void> _takePast(PastRow past) async {
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    String? key;
    List<String> problems = const [];
    await _apply(null, () async {
      (:key, :problems) = await _filling.takePastRow(_table, _index, past);
    });
    if (!mounted) return;
    setState(() {
      _past = past;
      _pastKey = key;
      for (final c in _filling.rowColumns(_table)) {
        _inputs[c.key]?.text = _filling.cellText(c, _row) ?? '';
      }
      if (problems.isNotEmpty) _errors = {..._errors, null: problems.join('\n')};
    });
  }

  Future<void> _done() async {
    for (final key in [..._timers.keys]) {
      await _commitTyped(_filling.rowColumns(_table).singleWhere((c) => c.key == key));
    }
    if (!mounted) return;
    if (_past case final PastRow past) _filling.markRowFrom(_table, _index, past, _pastKey!);
    if (!listEquals(_texts(), _before)) _filling.markRowByUser(_table, _index);
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    return ListenableBuilder(
      listenable: _filling,
      builder: (context, _) {
        final row = _row;
        final gaps = _rowGaps(_filling, _table, _index);
        final past = widget.adding
            ? [for (final p in _filling.pastRows(_table)) if (!_filling.hasRow(_table, p, except: _index)) p]
            : const <PastRow>[];
        final columns = [
          for (final col in _filling.rowColumns(_table))
            if (_filling.rowStatusVisible(_table, _index, col)) col,
        ];
        final slots = [
          for (final a in _filling.attachments)
            if (a.table?.id == _table.id && a.row == _index) a,
        ];
        final blocking = [for (final e in _errors.values) if (e.isNotEmpty) e];
        final ready = gaps.isEmpty && _filling.rowFilled(_table, row) && blocking.isEmpty && !_busy && !_filling.needsWeb;
        final noun = _rowNoun(_table);
        return RucSheetFrame(
          title: widget.adding ? l10n.assistantAddRow(noun) : l10n.assistantEditRow(noun),
          trailing: (label: widget.adding ? l10n.assistantAdd : l10n.actionDone, onTap: ready ? _done : null),
          children: [
            RucMaybe(child: _filling.needsWeb ? _WebExit(filling: _filling) : null),
            if (past.isNotEmpty)
              RucSheetGroup(
                label: l10n.assistantPastRows,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(Gap.m),
                    child: Wrap(
                      spacing: Gap.s,
                      runSpacing: Gap.s,
                      children: [
                        for (final p in past)
                          RucChip(
                            label: _filling.pastRowName(_table, p),
                            selected: p.at == _past?.at && mapEquals(p.cells, _past?.cells),
                            onPressed: () => _takePast(p),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            RucSheetGroup(
              label: past.isEmpty ? l10n.assistantFillEachOnly : l10n.assistantFillEach,
              children: [for (final col in columns) _cell(context, col, row)],
            ),
            if (slots.isNotEmpty)
              RucSheetGroup(
                label: l10n.assistantAttachments,
                children: [
                  for (final a in slots)
                    _AttachmentSlot(filling: _filling, slot: a, title: a.buttonText ?? a.label, locked: _busy),
                ],
              ),
            RucMaybe(
              child: gaps.isNotEmpty || _errors[null] != null
                  ? Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(Gap.s, 0, Gap.s, Gap.s),
                      child: Text(
                        [
                          if (gaps.isNotEmpty) l10n.assistantRowMissing(gaps.join(l10n.listSeparator)),
                          ?_errors[null],
                        ].join('\n'),
                        style: t.rowMeta.copyWith(color: c.brand),
                      ),
                    )
                  : null,
            ),
          ],
        );
      },
    );
  }

  /// 一列的编辑器：选项用胶囊，日期用选择器，文字、数字、人员用输入框；缺了或规则
  /// 不过的，原话写在下面。
  Widget _cell(BuildContext context, HallFormField column, Map<String, Object?> row) {
    final l10n = L10n.of(context);
    final c = context.colors;
    final t = context.type;
    final required = _filling.rowStatusRequired(_table, _index, column);
    final label = _columnName(_table, column.label ?? column.key);
    final error = _errors[column.key];
    final Widget editor;
    if (HallFilling.isTick(column)) {
      final on = _filling.cellText(column, row) != null;
      editor = Align(
        alignment: Alignment.centerLeft,
        child: RucChip(
          label: label,
          selected: on,
          onPressed: () => _apply(column, () => _filling.fillCell(_table, _index, column, !on)),
        ),
      );
    } else if (const {FieldKind.radio, FieldKind.select, FieldKind.checkbox}.contains(column.kind)) {
      final many = column.kind == FieldKind.checkbox || column.multiple;
      final picked = (_filling.cellText(column, row) ?? '').split('、').toSet();
      editor = Wrap(
        spacing: Gap.s,
        runSpacing: Gap.s,
        children: [
          for (final o in column.options)
            RucChip(
              label: o.name,
              selected: picked.contains(o.name),
              onPressed: () {
                final next = many
                    ? (picked.contains(o.name) ? ({...picked}..remove(o.name)) : {...picked, o.name})
                    : {o.name};
                next.remove('');
                _apply(
                  column,
                  () => next.isEmpty
                      ? _filling.setCell(_table, _index, column, _table.repeat.blankRow[column.key])
                      : _filling.fillCell(_table, _index, column, [...next]),
                );
              },
            ),
        ],
      );
    } else if (column.kind == FieldKind.date) {
      editor = HallDateEditor(
        field: column,
        value: row[column.key],
        onChanged: (v) => _apply(column, () => _filling.setCell(_table, _index, column, v)),
      );
    } else {
      editor = TextField(
        controller: _inputs[column.key],
        textAlign: TextAlign.end,
        minLines: 1,
        maxLines: column.kind == FieldKind.multiline ? 4 : 1,
        keyboardType: column.kind == FieldKind.number
            ? const TextInputType.numberWithOptions(decimal: true)
            : (column.phone || column.userType == 'mobile')
                ? TextInputType.phone
                : TextInputType.text,
        style: t.rowTitle,
        onChanged: (text) => _typedLater(column, text),
        onSubmitted: (_) => _commitTyped(column),
        decoration: InputDecoration.collapsed(
          hintText: column.kind == FieldKind.person
              ? l10n.assistantPersonHint
              : (required ? l10n.assistantRequired : l10n.assistantOptional),
          hintStyle: t.rowTitle.copyWith(color: required && column.kind != FieldKind.person ? c.brand : c.textTertiary),
        ),
      );
    }
    final inline = editor is TextField;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (inline)
            Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.35),
                  child: Text(label, style: t.rowTitle),
                ),
                const SizedBox(width: Gap.m),
                Expanded(child: editor),
              ],
            )
          else ...[
            if (!HallFilling.isTick(column)) ...[
              Text(label, style: t.rowTitle),
              const SizedBox(height: Gap.s),
            ],
            editor,
          ],
          RucMaybe(
            child: switch (_people[column.key]) {
              final people? when people.isNotEmpty => Container(
                  width: double.infinity,
                  padding: const EdgeInsets.only(top: Gap.s),
                  child: Wrap(
                    spacing: Gap.s,
                    runSpacing: Gap.s,
                    children: [
                      for (final p in people.take(12))
                        RucChip(
                          label: [p['name'], p['college'] ?? p['number']].where((v) => '${v ?? ''}'.trim().isNotEmpty).join(' · '),
                          selected: false,
                          onPressed: () {
                            setState(() => _people.remove(column.key));
                            _inputs[column.key]?.text = '${p['name'] ?? ''}';
                            _apply(column, () => _filling.setCell(_table, _index, column, personValue(column.person!, p)));
                          },
                        ),
                    ],
                  ),
                ),
              _ => null,
            },
          ),
          RucMaybe(
            child: error != null && error.isNotEmpty
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.only(top: Gap.xs),
                    child: Text(error, style: t.rowMeta.copyWith(color: c.brand)),
                  )
                : null,
          ),
        ],
      ),
    );
  }
}
