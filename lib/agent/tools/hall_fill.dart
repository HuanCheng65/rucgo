import 'dart:convert';

import '../../systems/hall/form.dart';
import '../../systems/hall/hall.dart';
import '../../systems/repair/repair.dart';
import '../authorization.dart';
import '../hall_history.dart';
import '../hall_filling.dart';
import '../repair_filling.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';

/// 把用户说的内容填进办事大厅的申请表，只存草稿，不提交。
class HallFillTool extends AgentTool {
  const HallFillTool();

  @override
  bool get writes => true;

  @override
  Consequence get consequence => Consequence.draft;

  @override
  String get name => 'hall_fill';

  @override
  String get description => '替用户填写办事大厅事项的申请表（事项编号 m_ 来自 hall_search），只填不交。'
      '第一次调用（可以只给 matter）返回整张表：fields 是各栏（id、名称、种类、是否必填、当前值、选项），'
      'tables 是重复表（各列与现有的行），confirmations 是本人声明。之后再调用是接着填，已填的不会丢，'
      '结果只列有变化的栏（changed）、被规则藏起来的栏（hidden），以及 missing 与 problems。'
      'fields 按栏的 id 给值：文字直接写；单选、下拉写选项名称（多选给数组）；'
      '日期写 YYYY-MM-DD，带时刻的写 YYYY-MM-DD HH:MM，年月写 YYYY-MM；人员写姓名或学号工号（hint 说只能按工号搜的只给工号，用户没说工号就直接问）；'
      '地区写成「省/市/区县/详细地址」，写到 hint 说的那一级；国家或地区写中文名称，可多选的给数组。'
      'rows 按重复表的 id 给各行：mode 为「整表替换」的，给全部行，每行是「列名 → 值」；mode 为「按行修改」的，'
      '每项写明「行」（第几行，从 1 起）和要改的列。'
      '用户以前交过这个事项的，第一次调用的结果有 past（上次是哪天），重复表有 past_rows（以前交过的各行，pr_ 编号、名字、哪天）：'
      '用户说「和上次一样」「还照上次填」时带 reuse 为 last，用上次交的各栏和各行填上还空着的（同一次给的 fields、rows 照给的填）；'
      '用户只说以前同行过的某几个人时，rows 里那一行直接写他的 pr_ 编号（字符串），其余行照常写。'
      '用户没说要沿用的，不要带 reuse，也不要自己挑 pr_ 编号填。'
      '各栏的来源：source 为 system 的由系统带出（可推断），不能改；source 为 default 的是表上的默认值，用户没说不用改；'
      '其余栏（用户给）只填用户说过的内容，不要编，事由、电话、日期这类用户没说的就空着。'
      '选项后面的 reveals 是选了它会多出来的栏，可以据此一并问清。'
      'confirmations 是「本人承诺」这类声明，不用填也不用问。须知与声明列在申请卡上，用户按「提交申请」即确认，不挡着你接着填。'
      'attachments 是要上传的附件（picked 是用户已选的文件数）：由用户在卡片上选文件，按「提交申请」时才上传，'
      '助手不能填、也看不到文件内容，不要向用户要文件。告诉用户要准备哪些文件（required 的不选交不了），格式和大小照 format、size 说；'
      'attachments_cleared 是因重复表的行改过而要重新选文件的位置。'
      'missing 是还空着的必填栏（不含附件）：ask 为 ask_user 的有固定选项，用 ask_user 拿这些选项问；ask 为 ask 的要用户写，'
      '直接在回答里问，也可以留给用户在卡片上补（各栏与重复表各行都能在卡片上改）。problems 是表上规则给出的问题（如某行缺项、字数不够），要改正。'
      '回复下方会显示申请卡。只填不交：用户要求提交时再调用 hall_submit。'
      '分两步的事项（step 写明第几步）：第一步只是选办理类型（如选学生组织、选住宿或退宿），按用户的话选好后带 step 为 next 交上第一步，'
      '结果换成第二步的整张表，照常填，由用户在卡片上提交。交第一步不会发起申请。推进前先在回复里用一句话说明第一步选了什么；'
      '用户要改第一步的选择时带 step 为 back 退回第一步（同一次调用里的 fields 填在退回后的第一步上），再带 next 推进。'
      '第一步不只是选择的、只能在电脑上办的事项填不了，结果会说明，那时在回答里用 <open refs="m_…"/> 交给用户。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'matter': {'type': 'string', 'description': 'hall_search 给的 m_ 编号'},
          'fields': {
            'type': 'object',
            'description': '栏的 id → 值',
            'additionalProperties': {
              'anyOf': [
                {'type': 'string'},
                {'type': 'array', 'items': {'type': 'string'}},
              ],
            },
          },
          'step': {
            'type': 'string',
            'enum': ['next', 'back'],
            'description': '分两步的事项：next 填完本次的值后交上这一步、换成下一步；back 先退回上一步再填',
          },
          'rows': {
            'type': 'object',
            'description': '重复表的 id → 各行；沿用以前交过的一行时，那一行写它的 pr_ 编号',
            'additionalProperties': {
              'type': 'array',
              'items': {
                'anyOf': [
                  {'type': 'object', 'additionalProperties': true},
                  {'type': 'string'},
                ],
              },
            },
          },
          'reuse': {
            'type': 'string',
            'enum': ['last'],
            'description': '用户说和上次一样时给 last：用上次交的各栏和各行填上还空着的',
          },
        },
        'required': ['matter'],
      };

  @override
  Set<String> get sites => {Sites.hall};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) =>
      HallFillTopic(_matterName(args, context));

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final ref = args.string('matter') ?? (throw const ToolArgumentError('matter 必填'));
    if (context.refs.peek<RepairMatterRef>(ref) case final RepairMatterRef repair) {
      return _fillRepair(repair, ref, args, context);
    }
    final matter = context.refs.get<HallMatter>(ref, '事项');
    if (matter is! HallFormMatter) {
      throw const ToolUnavailable('这个事项不是填表办理的（是预约或外部链接）。请在回答里用 <open refs="m_…"/> 交给用户。');
    }
    Map<String, dynamic> object(String name, String shape) => switch (args.raw[name]) {
          null => const <String, Object?>{},
          final Map<String, dynamic> map => map,
          _ => throw ToolArgumentError('$name 应是「$shape」的对象'),
        };
    final given = object('fields', '栏的 id → 值');
    final givenRows = object('rows', '重复表的 id → 各行');
    final fillings = context.fillings;
    var filling = fillings.open(matter.id);
    if (filling == null) {
      filling = await HallFilling.start(matter, context.data, auth: context.auth, history: context.history);
      fillings.add(filling);
    }
    final step = switch (args.raw['step']) {
      null || 'next' || 'back' => args.raw['step'] as String?,
      final other => throw ToolArgumentError('step 只能是 next 或 back，收到的是 $other'),
    };
    final problems = <String>[];
    if (step == 'back') {
      try {
        await filling.back();
      } on ToolArgumentError catch (error) {
        problems.add(error.message);
      }
    }
    final before = _snapshot(filling);
    switch (args.raw['reuse']) {
      case null:
        break;
      case 'last':
        if (filling.past.firstOrNull case final HallRecord last) {
          problems.addAll(await filling.reuse(last));
        } else {
          problems.add('用户没有交过「${matter.name}」，没有上次可以沿用，要问用户。');
        }
      case final other:
        throw ToolArgumentError('reuse 只能是 last，收到的是 $other');
    }
    for (final MapEntry(:key, :value) in given.entries) {
      try {
        await filling.fill(filling.fieldNamed(key.trim()), value);
      } on ToolArgumentError catch (error) {
        problems.add(error.message);
      }
    }
    for (final MapEntry(:key, :value) in givenRows.entries) {
      try {
        final table = filling.tableNamed(key.trim());
        // 写成 pr_ 编号的行换成以前交过的那一行，记下来源。
        final past = <int, PastRow>{};
        final rows = value is List
            ? [
                for (final (i, item) in value.indexed)
                  if (item is String)
                    (past[i] = _pastRow(context, item, table)).cells
                  else
                    item,
              ]
            : value;
        await filling.fillRows(table, rows, past: past);
      } on ToolArgumentError catch (error) {
        problems.add(error.message);
      }
    }
    // 填进去的值可能让规则显示出新的必填栏，其中有助手填不了的就整件交给填写页。
    filling.checkReach();
    if (step == 'next') {
      try {
        if (await filling.advance() == HallAdvance.submitted) {
          filling.version++;
          final card = HallFillCard(filling, filling.version);
          final id = context.refs.name('ap', matter.id);
          return ToolOutput(
            data: {
              'matter': matter.name,
              'submitted': '交上「${filling.previous.lastOrNull?.name ?? '这一步'}」后服务端没有下一步，申请已直接发起。'
                  '照实告诉用户申请已提交，不要再提交一次。',
              'view': viewLine(ViewLayout.group, [id]),
            },
            cards: [card],
            items: {id: FillingItem(card)},
          );
        }
      } on ToolArgumentError catch (error) {
        problems.add(error.message);
      }
    }
    // 换了一步（推进或退回）就是新的一张表，照第一次那样整张给出。
    final first = !filling.listed;
    final reveals = first ? await filling.reveals() : const <String, Map<String, List<String>>>{};
    filling.version++;
    final notes = filling.takeNotes();
    final after = _snapshot(filling);
    final fields = [
      for (final f in filling.fields)
        if (!filling.isConfirmation(f) && !HallFilling.isAttachment(f)) f,
    ];
    final tables = filling.tables;
    final attachments = filling.attachments;
    final dropped = filling.takeDroppedPicks();
    final rules = await _problems(filling);
    filling.listed = true;
    final card = HallFillCard(filling, filling.version);
    final id = context.refs.name('ap', matter.id);
    // 须知与声明列在申请卡上，用户按「提交申请」即确认，这里不另放确认卡。只有助手要
    // 自己提交（hall_submit）而用户还没确认过这一份原文时，才另放一张挡住提交。
    await filling.refreshDeclared();
    return ToolOutput(
      data: {
        'matter': matter.name,
        if (filling.stepped) 'step': _step(filling),
        if (first) ...{
          if (filling.past.firstOrNull case final HallRecord last) 'past': '用户 ${pastDay(last.at)} 交过这个事项',
          'fields': [for (final f in fields) _field(filling, f, reveals[f.id])],
          if (tables.isNotEmpty) 'tables': [for (final t in tables) _table(filling, t, past: _pastRows(context, filling, t))],
          if (filling.confirmations.isNotEmpty)
            'confirmations': [for (final f in filling.confirmations) filling.confirmationText(f)],
        } else ...{
          'changed': [
            for (final f in fields)
              if (before[f.id] != after[f.id]) _field(filling, f, null),
            for (final t in tables)
              if (before[t.id] != after[t.id]) _table(filling, t),
          ],
          if (before.keys.where((id) => !after.containsKey(id)).toList() case final hidden when hidden.isNotEmpty)
            'hidden': hidden,
        },
        'missing': [
          for (final f in filling.missing)
            {'id': f.id, 'name': f.label, 'ask': f.field.options.isNotEmpty || filling.optionsOf(f).isNotEmpty ? 'ask_user' : 'ask'},
          for (final t in filling.missingTables) {'id': t.id, 'name': t.label, 'ask': 'ask'},
        ],
        if (attachments.isNotEmpty) 'attachments': [for (final a in attachments) _attachment(filling, a)],
        if (dropped.isNotEmpty) 'attachments_cleared': dropped,
        if (rules.isNotEmpty) 'problems': rules,
        if (problems.isNotEmpty) 'not_filled': problems,
        if (notes.isNotEmpty) 'form_messages': notes,
        if (filling.declarationItems.isNotEmpty && !filling.declared)
          'declarations': '这个事项的须知与本人声明（${filling.declarationItems.length} 条）列在申请卡上，用户按「提交申请」即确认。不用问，接着填。'
        else if (filling.declarationItems.isNotEmpty)
          'declarations': '须知与本人声明用户已经确认过。',
        'view': viewLine(ViewLayout.group, [id]),
        'next': '回复下方已放好申请卡，各栏和各行的取值卡上都列着，回答里不要再逐项复述，只说卡上没有的（还缺什么、要用户定什么）。'
            '这一步只是填写，没有提交；用户要求提交时调用 hall_submit。缺的栏和重复表的行用户都可以在卡片上补${attachments.isEmpty ? '' : '；附件由用户在卡片上选文件，你只需说明要准备哪些'}。',
      },
      cards: [card],
      items: {id: FillingItem(card)},
    );
  }
}

/// 各栏、各重复表此刻的样子（编号 → 显示的值与是否必填），用来找出这次变了的。
Map<String, String> _snapshot(HallFilling filling) => {
      for (final f in filling.fields) f.id: '${filling.textOf(f)}|${f.required}',
      for (final t in filling.tables)
        t.id: [for (final r in filling.rowsOf(t)) [for (final c in t.repeat.columns) filling.cellText(c, r)].join('|')].join('\n'),
    };

String _kind(HallFormField f) => HallFilling.isTick(f) ? '勾选（true 或 false）' : switch (f.kind) {
      FieldKind.text => '文字',
      FieldKind.multiline => '多行文字',
      FieldKind.number => '数字',
      FieldKind.user => '个人信息',
      FieldKind.radio => '单选',
      FieldKind.select => f.multiple ? '多选' : '单选',
      FieldKind.checkbox => '多选',
      FieldKind.date => switch (f.date?.mode ?? (f.dateOnly ? DateMode.date : DateMode.datetime)) {
          DateMode.date => '日期',
          DateMode.datetime => '日期时间',
          DateMode.month => '年月',
          DateMode.year => '年份',
        },
      FieldKind.person => '人员',
      FieldKind.files => '附件',
      FieldKind.images => '图片',
      FieldKind.region => '地区',
      FieldKind.country => '国家或地区',
      FieldKind.serial => '流水号',
      FieldKind.quote => '引用',
      FieldKind.count => '计算结果',
    };

Map<String, Object?> _field(HallFilling filling, HallFillField f, Map<String, List<String>>? reveals) {
  final field = f.field;
  final options = f.editable ? filling.optionsOf(f) : const <FieldOption>[];
  final hint = [
    if (field.minWords case final int n) '至少 $n 字',
    if (field.maxWords case final int n) '至多 $n 字',
    if (field.person case final PersonSearch p when p.fields.every((s) => s == 'number')) '只能按工号或学号搜，用户没给工号就直接问工号',
    if (field.region case final RegionPick r) '写到${const ['', '省', '市', '区县', '详细地址'][r.levels.clamp(1, 4)]}${r.requireFull ? '，必须写全' : ''}',
    if (field.country case final CountryPick c) c.multiple ? '可以写几个' : '只写一个',
    if (field.kind == FieldKind.images) '助手填不了，可以空着',
  ];
  return {
    'id': f.id,
    'name': f.label,
    'kind': _kind(field),
    if (f.required) 'required': true,
    'value': ?filling.textOf(f),
    if (filling.fieldFrom(f) case final DateTime at) 'from': '沿用 ${pastDay(at)} 那次',
    if (!f.editable && field.kind != FieldKind.images)
      'source': 'system'
    else if (filling.isDefault(f))
      'source': 'default',
    if (options.isNotEmpty) 'options': [for (final o in options) o.name],
    'reveals': ?reveals,
    if (hint.isNotEmpty) 'hint': hint.join('；'),
  };
}

/// 以前交过的各行给模型的样子：编号、名字、哪天。别的列不给，用编号带入时由 App 照原样填。
List<Map<String, Object?>> _pastRows(ToolContext context, HallFilling filling, HallFillTable t) => [
      if (t.growable && t.editable)
        for (final p in filling.pastRows(t))
          {
            'ref': context.refs.put('pr', '${filling.matter.id}|${t.label}|${jsonEncode(p.cells)}', p),
            'name': filling.pastRowName(t, p),
            'date': pastDay(p.at),
          },
    ];

/// 模型写在 rows 里的 pr_ 编号：要是这张表以前交过的行。
PastRow _pastRow(ToolContext context, String ref, HallFillTable t) {
  final row = context.refs.get<PastRow>(ref.trim(), '以前交过的行');
  if (row.table != t.label) throw ToolArgumentError('$ref 是「${row.table}」的行，不是「${t.label}」的');
  return row;
}

Map<String, Object?> _table(HallFilling filling, HallFillTable t, {List<Map<String, Object?>> past = const []}) => {
      'id': t.id,
      'name': t.label,
      'kind': '重复表',
      if (t.required) 'required': true,
      'mode': !t.editable ? '系统带出' : (t.growable ? '整表替换' : '按行修改'),
      'columns': [
        for (final c in t.repeat.columns)
          {
            'name': c.label ?? c.key,
            'kind': _kind(c),
            if (c.access == FieldAccess.required) 'required': true,
            if (c.kind == FieldKind.files) 'source': 'card' else if (!t.writable(c)) 'source': 'system',
            if (c.options.isNotEmpty && t.writable(c) && !HallFilling.isTick(c)) 'options': [for (final o in c.options) o.name],
          },
      ],
      'rows': [
        for (final (i, r) in filling.rowsOf(t).indexed)
          {
            '行': i + 1,
            for (final c in t.repeat.columns)
              if (filling.cellText(c, r) case final String text) c.label ?? c.key: text,
            if (filling.rowFrom(t, r) case final DateTime at) 'from': '沿用 ${pastDay(at)} 那次',
          },
      ],
      if (past.isNotEmpty) 'past_rows': past,
    };

/// 分步骤事项现在在哪一步、前面选了什么、接下来怎么做。
Map<String, Object?> _step(HallFilling filling) {
  final launch = filling.launch;
  return {
    'current': '第 ${launch.step + 1} 步，共 ${launch.stepNames.length} 步：${filling.stepName}',
    if (filling.previous.isNotEmpty)
      'done': [
        for (final s in filling.previous) {'name': s.name, 'choices': {for (final c in s.choices) c.label: c.value}},
      ]
    else if (launch.step > 0)
      'done': '前面的步骤是之前（在网页、App 填写页或更早的对话里）交上的，选了什么这里不知道；用户要改就带 step 为 back 退回去看',
    'next': filling.lastStep
        ? '这是最后一步：照常填，用户在卡片上按「提交申请」。${launch.step > 0 ? '用户要改前一步的选择时带 step 为 back。' : ''}'
        : '这一步只是选择，选好后带 step 为 next 交上；推进前先在回复里说明选了什么。',
  };
}

/// 一个文件位给模型看的样子：名字、要求、已选几个。不给文件名与内容。
Map<String, Object?> _attachment(HallFilling filling, HallFillAttachment a) {
  final limits = a.limits;
  return {
    'name': filling.attachmentLabel(a),
    if (a.required) 'required': true,
    if (limits.extensions.isNotEmpty) 'format': limits.extensions.join('、'),
    if (limits.maxMegabytes > 0) 'size': '单个不超过 ${limits.maxMegabytes} MB',
    if (limits.maxCount > 0) 'count': '最多 ${limits.maxCount} 个',
    'picked': filling.filesOf(a).length,
  };
}

/// 表上规则给出的问题。空着的必填栏已在 missing 里，不重复；声明在卡片上确认，也不列。
Future<List<String>> _problems(HallFilling filling) async {
  final declared = {for (final f in filling.confirmations) f.field.key};
  final found = await filling.problems(
    missing: (_) => '',
    missingInRow: (row, label) => '第 $row 行的「$label」还空着',
    tooShort: (label, count) => '「$label」至少 $count 个字',
    tooLong: (label, count) => '「$label」至多 $count 个字',
  );
  return {
    for (final p in found)
      if (p.message.isNotEmpty && !declared.contains(p.key)) '${p.message}${p.blocking ? '' : '（只是提醒，不挡提交）'}',
  }.toList();
}

/// 报修单：按栏目名填，选项给选项上的字。照片栏助手填不了（必填的整张交给报修页）。
Future<ToolOutput> _fillRepair(RepairMatterRef repair, String ref, ToolArgs args, ToolContext context) async {
  final given = switch (args.raw['fields']) {
    null => const <String, dynamic>{},
    final Map<String, dynamic> map => map,
    _ => throw const ToolArgumentError('fields 应是「栏目名 → 值」的对象'),
  };
  var filling = context.repairs.open(repair.kind);
  if (filling == null) {
    filling = await RepairFilling.start(repair.form, context.data);
    context.repairs.add(filling);
  }
  final problems = <String>[];
  for (final MapEntry(:key, :value) in given.entries) {
    try {
      filling.fill(filling.fieldNamed(key.trim()), '$value');
    } on ToolArgumentError catch (error) {
      problems.add(error.message);
    }
  }
  filling.version++;
  final card = RepairFillCard(filling, filling.version);
  return ToolOutput(
    items: {ref: RepairFillItem(card)},
    cards: [card],
    data: {
      'matter': repair.form.name,
      'department': repair.form.department,
      'fields': [
        for (final f in filling.fillable)
          {
            'name': f.label,
            'kind': _repairKind(f.type),
            if (f.required) 'required': true,
            'value': ?filling.textOf(f),
            if (f.options.isNotEmpty) 'options': [for (final o in f.options) o.label],
            if (f.help.isNotEmpty) 'hint': f.help,
          },
      ],
      'missing': [for (final f in filling.missing) f.label],
      if (problems.isNotEmpty) 'not_filled': problems,
      'view': viewLine(ViewLayout.group, [ref]),
      'next': '回复下方已放好报修单，各栏卡上都列着。只填用户说过的内容（故障情况、地点、时间），不要编；联系方式已按个人信息填好。'
          '这一步只是填写；用户要求提交时调用 hall_submit。',
    },
  );
}

String _repairKind(RepairFieldType t) => switch (t) {
      RepairFieldType.choice => '单选',
      RepairFieldType.text => '文字',
      RepairFieldType.longText => '多行文字',
      RepairFieldType.dateTime => '日期时间（YYYY-MM-DD HH:MM）',
      RepairFieldType.contact => '联系方式',
      RepairFieldType.identity || RepairFieldType.files => '',
    };

/// 提交报修单。报修的提交接口没有在真实账号上走通过：一律先给预览卡，由用户按。
Prepared _submitRepair(RepairMatterRef repair, String ref, ToolContext context) {
  final filling = context.repairs.open(repair.kind) ?? (throw const ToolArgumentError('这张报修单还没有填过，先用 hall_fill 填写'));
  RepairFillCard card() {
    filling.version++;
    return RepairFillCard(filling, filling.version);
  }

  final missing = [for (final f in filling.missing) f.label];
  if (missing.isNotEmpty) {
    final c = card();
    return NoAction(ToolOutput(
      items: {ref: RepairFillItem(c)},
      cards: [c],
      data: {'submitted': false, 'missing': missing, 'not_submitted': '还有必填栏空着，没有提交。问用户补齐后用 hall_fill 填上。'},
    ));
  }
  final form = repair.form;
  final fields = [
    for (final f in filling.fillable)
      if (filling.textOf(f) case final String v) '${f.label}=$v',
  ];
  return WriteStep(
    intent: '提交报修「${form.name}」（交给${form.department}受理），提交后撤不回；各栏：${fields.join('；')}',
    needsUser: true,
    execute: () async {
      await filling.submit(pressed: false);
      final c = card();
      return ToolOutput(
        items: {ref: RepairFillItem(c)},
        cards: [c],
        data: {
          'submitted': true,
          'receipt': '「${form.name}」已提交，等待${form.department}受理。进度用 hall_status 查。',
          'view': viewLine(ViewLayout.group, [ref]),
        },
      );
    },
    card: (confirm) {
      filling.pending = confirm;
      final c = card();
      return ToolOutput(
        items: {ref: RepairFillItem(c)},
        cards: [c],
        data: {
          'submitted': false,
          'waiting_for_user': '报修单已放在回复下方的待确认卡片上，用户核对后按「提交报修」才会提交。不要说已经提交。',
          'view': viewLine(ViewLayout.group, [ref]),
        },
      );
    },
  );
}

/// 提交 hall_fill 填好的申请。提交撤不回，授权关按撤不回的操作处理：放行就直接提交、
/// 结果卡是回执；否则做成待确认卡片，用户按「提交申请」才交。
///
/// 授权之前先挡下几种情况（不算一步办理，不过授权关）：还有空着的必填栏或拦提交的
/// 问题；须知与声明还没确认；第一次报出只提醒的问题（让助手先补）。同一事项第一次通过
/// 助手提交，一律先给预览卡，由用户按。
class HallSubmitTool extends WriteTool {
  const HallSubmitTool();

  @override
  Consequence get consequence => Consequence.irreversible;

  @override
  String get name => 'hall_submit';

  @override
  String get description => '提交 hall_fill 填好的申请。用户明确要求提交（「提交吧」「直接交」）时才调用；用户只说填一下的，不要调用。'
      '是否要用户先在卡片上确认由 App 决定，你照用户的要求调用即可：结果里 submitted 为 true 是已提交（回复下方是回执卡）；'
      '有 waiting_for_user 是放到了待确认卡片上，用户按「提交申请」才提交，照结果如实说，不要说已经提交。'
      '还有空着的必填栏、表上的问题、没确认的须知与声明时不会提交，结果会列出来：必填栏问用户补齐，'
      'warnings 是只提醒、不拦提交的问题，按用户说过的话能补的用 hall_fill 补好再调用，要用户提供信息的问用户，用户要照现状提交的再调用一次。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'matter': {'type': 'string', 'description': '事项的 m_ 编号，与 hall_fill 用的一样'},
        },
        'required': ['matter'],
      };

  /// 不访问站点，但要排在同一轮里的 hall_fill 后面：先填完，再看能不能交。
  @override
  Set<String> get sites => {Sites.hall};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) =>
      HallSubmitTopic(_matterName(args, context));

  @override
  Future<Prepared> prepare(ToolArgs args, ToolContext context) async {
    final ref = args.string('matter') ?? (throw const ToolArgumentError('matter 必填'));
    if (context.refs.peek<RepairMatterRef>(ref) case final RepairMatterRef repair) {
      return _submitRepair(repair, ref, context);
    }
    final matter = context.refs.get<HallMatter>(ref, '事项');
    final filling = context.fillings.open(matter.id) ??
        (throw const ToolArgumentError('这个事项还没有填过，先用 hall_fill 填写'));
    if (!filling.lastStep) {
      throw ToolArgumentError('「${matter.name}」还在「${filling.stepName}」这一步，不能提交。'
          '先用 hall_fill 带 step 为 next 交上这一步，在最后一步填好后再提交。');
    }
    final id = context.refs.name('ap', matter.id);
    HallFillCard card() {
      filling.version++;
      return HallFillCard(filling, filling.version);
    }

    NoAction hold(Map<String, Object?> data, {List<AssistantCard> extra = const [], Map<String, ViewItem> items = const {}}) {
      final c = card();
      return NoAction(ToolOutput(
        items: {id: FillingItem(c), ...items},
        data: {'submitted': false, 'view': viewLine(ViewLayout.group, [id, ...items.keys]), ...data},
        cards: [c, ...extra],
      ));
    }

    final missing = [
      for (final f in filling.missing) f.label,
      for (final t in filling.missingTables) t.label,
    ];
    final files = [for (final a in filling.missingAttachments) filling.attachmentLabel(a)];
    final found = await _found(filling);
    final blocking = [for (final p in found) if (p.blocking) p.message];
    if (missing.isNotEmpty || files.isNotEmpty || blocking.isNotEmpty) {
      return hold({
        if (missing.isNotEmpty) 'missing': missing,
        if (files.isNotEmpty) 'missing_attachments': files,
        if (blocking.isNotEmpty) 'problems': blocking,
        'not_submitted': switch ((missing.isEmpty && blocking.isEmpty, files.isEmpty)) {
          (true, false) => '还有必选的附件没选，没有提交。请用户在卡片上为这些附件选文件，选好后再提交。',
          _ => '还有必填栏空着或表上的问题没改，没有提交。请用户在卡片上补齐，'
              '或告诉你内容后用 hall_fill 填上${files.isEmpty ? '' : '；必选的附件由用户在卡片上选文件'}。',
        },
      });
    }
    final warnings = [for (final p in found) if (!p.blocking) p.message];
    final warned = warnings.join('\n');
    if (warnings.isNotEmpty && filling.warned != warned) {
      filling.warned = warned;
      return hold({
        'warnings': warnings,
        'not_submitted': '表上有只提醒、不拦提交的问题，这次没有提交。能按用户说过的话补好的，用 hall_fill 补好再调用 hall_submit；'
            '要用户提供信息的问用户；用户要照现状提交的，再调用一次 hall_submit。',
      });
    }
    await filling.refreshDeclared();
    if (!filling.declared) {
      final declaration = DeclarationCard(HallDeclaration(filling: filling, auth: context.auth));
      final declarationId = context.refs.name('dc', filling.declarationDigest);
      return hold(
        {
          'not_submitted': '提交前要用户先确认这个事项的须知与本人声明，确认卡已放在回复下方。用户按「确认」以后再调用 hall_submit。',
        },
        extra: [declaration],
        items: {declarationId: DeclarationItem(declaration)},
      );
    }
    final settings = await context.auth.read();
    final departments = matter.departments.join('、');
    return WriteStep(
      intent: submitIntent(filling),
      scope: AllowScope(tool: name, key: 'matter:${matter.id}', action: AllowAction.submit, subject: matter.name),
      // 同一事项第一次通过助手提交：先给预览卡，由用户按。
      needsUser: !settings.submitted.contains(matter.id),
      execute: () async {
        await filling.confirmAll();
        await filling.submit(pressed: false);
        final c = card();
        return ToolOutput(
          items: {id: FillingItem(c)},
          data: {
            'submitted': true,
            'receipt': '「${matter.name}」已提交${filling.number == null ? '' : '，申请号 ${filling.number}'}'
                '${departments.isEmpty ? '' : '，等待$departments审核'}。回复下方是回执卡${filling.canRevoke ? '，卡上可以撤回' : ''}。',
            'view': viewLine(ViewLayout.group, [id]),
          },
          cards: [c],
        );
      },
      card: (confirm) {
        filling.pending = confirm;
        final c = card();
        return ToolOutput(
          items: {id: FillingItem(c)},
          data: {
            'submitted': false,
            'waiting_for_user': '申请已放在回复下方的待确认卡片上，用户核对后按「提交申请」才会提交。不要说已经提交。',
            'view': viewLine(ViewLayout.group, [id]),
          },
          cards: [c],
        );
      },
    );
  }
}

/// 交给授权关核对的这一步：交给哪、各栏与各行填了什么、哪些是从以前交过的表带进来的。
/// 重复表逐行写出可写的各列（同行的人是谁要能核对），行由系统带出的表只写行数。
String submitIntent(HallFilling filling) {
  final matter = filling.matter;
  String from(DateTime? at, bool byUser) => at != null ? '（沿用 ${pastDay(at)} 那次）' : byUser ? '（用户在卡片上填写）' : '';
  final fields = [
    for (final f in filling.fields)
      if (!filling.isConfirmation(f) && !HallFilling.isAttachment(f))
        if (filling.textOf(f) case final String value)
          '${f.label}=$value${f.editable ? '' : '（系统带出）'}${from(filling.fieldFrom(f), f.editable && filling.fieldByUser(f))}',
    for (final t in filling.tables)
      if (!t.editable)
        ...[if (filling.rowsOf(t).isNotEmpty) '${t.label} ${filling.rowsOf(t).length} 行（系统带出）']
      else
        for (final (i, r) in filling.rowsOf(t).indexed)
          if ([
            for (final c in t.repeat.columns)
              if (t.writable(c) && c.key != t.repeat.numberColumn)
                if (filling.cellText(c, r) case final String text) '${c.label ?? c.key}=$text',
          ]
              case final cells when cells.isNotEmpty)
            '${t.label}第 ${i + 1} 行：${cells.join('，')}${from(filling.rowFrom(t, r), filling.rowByUser(t, r))}',
    for (final a in filling.attachments)
      if (filling.filesOf(a).isNotEmpty) '${filling.attachmentLabel(a)}：${filling.filesOf(a).length} 个文件',
  ];
  final departments = matter.departments.join('、');
  return '提交「${matter.name}」申请${departments.isEmpty ? '' : '（交给$departments审核）'}，提交后撤不回；各栏：${fields.join('；')}';
}

/// 表上规则给出的问题（声明在卡片上确认，不算）。空着的必填栏另外列，不在这里。
Future<List<({String message, bool blocking})>> _found(HallFilling filling) async {
  final declared = {for (final f in filling.confirmations) f.field.key};
  final found = await filling.problems(
    missing: (_) => '',
    missingInRow: (row, label) => '第 $row 行的「$label」还空着',
    tooShort: (label, count) => '「$label」至少 $count 个字',
    tooLong: (label, count) => '「$label」至多 $count 个字',
  );
  return [
    for (final p in found)
      if (p.message.isNotEmpty && !declared.contains(p.key)) (message: p.message, blocking: p.blocking),
  ];
}

/// 过程行上写的事项名：办事大厅事项或报修表，编号不对时为空。
String? _matterName(ToolArgs args, ToolContext context) => switch (args.string('matter')) {
      final String ref => context.refs.peek<HallMatter>(ref)?.name ?? context.refs.peek<RepairMatterRef>(ref)?.form.name,
      null => null,
    };
