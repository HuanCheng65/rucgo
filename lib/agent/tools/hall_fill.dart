import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../systems/hall/form.dart';
import '../../systems/hall/form_draft.dart' show isPrivateField;
import '../../systems/hall/hall.dart';
import '../../systems/repair/repair.dart';
import '../authorization.dart';
import '../hall_history.dart';
import '../hall_filling.dart';
import '../repair_filling.dart';
import '../results.dart';
import '../tool.dart';
import '../views.dart';
import 'sent_files.dart';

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
  String get description => '''
填写办事大厅的申请表或报修单，只填写，不提交。
- 第一次调用可以只传 matter，返回整张表和填写说明 guide，按 guide 填写。
- 后续调用保留已填内容，只返回有变化的栏目。
- 只填写用户说过的内容。事由、电话、日期等没有说过的留空；系统带出的栏目不能修改；默认值在用户没有要求时不修改。
- 附件栏和照片栏填用户发来的文件路径，可以填多个。不确定该用哪个文件时先问用户。
- 用户说「和上次一样」时才传 reuse。
- 证件号、银行账号等栏填好后只返回占位文字，内容在卡片上。重写重复表时，要保留的号码把占位文字原样传回，不要为此询问用户。''';

  @override
  Iterable<String> leadsTo(ToolOutput output) => const ['hall_submit'];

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
            'description': '分两步的事项：next 填写后提交这一步，进入下一步；back 退回上一步',
          },
          'rows': {
            'type': 'object',
            'description': '重复表的 id → 各行；沿用以前提交过的一行时，直接写 pr_ 编号',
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
            'description': '用户说和上次一样时传 last：用上次提交的内容补上未填的栏目',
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
    // 附件栏在各行填好以后再填：重复表的附件栏是一行一个。
    final files = {
      for (final MapEntry(:key, :value) in given.entries)
        if (looksLikeFiles(value) || filling.attachmentNamed(key.trim()) != null) key.trim(): value,
    };
    for (final MapEntry(:key, :value) in given.entries) {
      if (files.containsKey(key.trim())) continue;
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
    for (final MapEntry(:key, :value) in files.entries) {
      try {
        await _fillFiles(filling, key, value, context);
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
              'status': 'done',
              'note': '提交「${filling.previous.lastOrNull?.name ?? '这一步'}」后没有下一步，申请已直接发起。告诉用户申请已提交，不要重复提交。',
              'view': viewLine(ViewLayout.group, [id]),
            },
            cards: [card],
            items: {id: CardItem(card)},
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
    final alone = filling.missing.length + filling.missingTables.length == 1;
    return ToolOutput(
      data: {
        'matter': matter.name,
        if (filling.stepped) 'step': _step(filling),
        if (first) ...{
          if (filling.past.firstOrNull case final HallRecord last) 'past': '用户 ${pastDay(last.at)} 交过这个事项',
          'guide': _guide(filling, fields),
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
        // 缺几项时都在回答里一次问全：ask_user 一次只问得了一项，其余的会漏掉。
        'missing': [
          for (final f in filling.missing)
            {'id': f.id, 'name': f.label, 'ask': alone && filling.optionsOf(f).isNotEmpty ? 'ask_user' : 'ask'},
          for (final t in filling.missingTables) {'id': t.id, 'name': t.label, 'ask': 'ask'},
        ],
        if (attachments.isNotEmpty) 'attachments': [for (final a in attachments) _attachment(filling, a)],
        if (dropped.isNotEmpty) 'attachments_cleared': dropped,
        if (rules.isNotEmpty) 'problems': rules,
        if (problems.isNotEmpty) 'not_filled': problems,
        if (notes.isNotEmpty) 'form_messages': notes,
        if (filling.declarationItems.isNotEmpty && !filling.declared)
          'declarations': '须知和本人声明共 ${filling.declarationItems.length} 条，列在申请卡上，用户提交时确认，不用询问。'
        else if (filling.declarationItems.isNotEmpty)
          'declarations': '用户已确认过须知和本人声明。',
        'view': viewLine(ViewLayout.group, [id]),
        'next': '申请卡已放在回复下方，填写的内容都在卡片上，回答中只说明还缺什么、需要用户决定什么。'
            '现在只是填写，没有提交。用户要求提交时用 hall_submit。',
      },
      cards: [card],
      items: {id: CardItem(card)},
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

/// 第一次给出整张表时附的填写说明，只写这张表用得上的几段。
String _guide(HallFilling filling, List<HallFillField> fields) {
  final kinds = {
    for (final f in fields) f.field.kind,
    for (final t in filling.tables) for (final c in t.repeat.columns) c.kind,
  };
  return [
    _guideFields,
    if (kinds.any(const {FieldKind.date, FieldKind.person, FieldKind.region, FieldKind.country}.contains)) _guideFormats,
    if (filling.tables.isNotEmpty) _guideTables,
    if (filling.past.isNotEmpty) _guidePast,
    if (filling.attachments.isNotEmpty) _guideAttachments,
    if (filling.stepped) _guideSteps,
  ].join('\n');
}

const _guideFields = '''
- fields 按栏目 id 传值。文字直接写；单选和下拉写选项名称；多选传数组。
- 选项的 reveals 是选择后新增的栏目，和其他缺少的内容一起问清。
- missing 是未填的必填栏目，也可以由用户在卡片上填写。ask 为 ask_user 时只缺这一项，用 ask_user 问；为 ask 时在回答中把缺少的一次问全。problems 需要修正。
- 须知和声明由用户提交时确认，不用填写，也不用询问。''';

const _guideFormats = '''
- 日期写 YYYY-MM-DD，带时刻写 YYYY-MM-DD HH:MM，年月写 YYYY-MM。
- 人员写姓名或学号、工号。hint 注明只能按工号查询时只写工号，用户没有说过就询问。
- 地区写成「省/市/区县/详细地址」，写到 hint 要求的级别。国家或地区写中文名称。''';

const _guideTables = '''
- rows 按重复表 id 传各行。mode 为「整表替换」时传全部行；为「按行修改」时，每项写明「行」（从 1 开始）和要修改的列。''';

const _guidePast = '''
- 用户说「和上次一样」时，传 reuse: "last"，用上次的内容补上未填的栏目。
- 用户只提到以前的某几位同行人时，对应的行直接传 pr_ 编号。''';

const _guideAttachments = '''
- 附件填用户发来的文件路径，格式和大小要符合这一栏的要求。没有合适的文件时留空，告诉用户需要准备的文件、格式和大小，用户可以在卡片上选择。required 的附件缺少时无法提交。
- attachments_cleared 是行内容修改后需要重新选择的附件。''';

const _guideSteps = '''
- 第一步只选择办理类型。按用户的话选择，在回答中说明选择了什么，再传 step: "next" 进入第二步。这时还不会发起申请。
- 用户要修改第一步时传 step: "back"，修改后再传 "next"。''';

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
    'value': ?filling.toldOf(f),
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
            'name': filling.pastRowTold(t, p),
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
            if (c.kind != FieldKind.files && !t.writable(c)) 'source': 'system',
            if (c.options.isNotEmpty && t.writable(c) && !HallFilling.isTick(c)) 'options': [for (final o in c.options) o.name],
          },
      ],
      'rows': [
        for (final (i, r) in filling.rowsOf(t).indexed)
          {
            '行': i + 1,
            for (final c in t.repeat.columns)
              if (filling.cellTold(c, r) case final String text) c.label ?? c.key: text,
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
        for (final s in filling.previous) {'name': s.name, 'choices': s.told},
      ]
    else if (launch.step > 0)
      'done': '前面的步骤是以前提交的，不知道选择了什么。用户要查看或修改时传 step: "back"。',
    'next': filling.lastStep
        ? '这是最后一步。${launch.step > 0 ? '用户要修改前一步的选择时，传 step: "back"。' : ''}'
        : '这一步只选择办理类型。选好后传 step: "next" 进入下一步，并在回答中说明选择了什么。',
  };
}

/// 把用户发来的文件填进附件栏 [key]。
Future<void> _fillFiles(HallFilling filling, String key, Object? value, ToolContext context) async {
  final slot = filling.attachmentNamed(key) ??
      (throw ToolArgumentError('没有「$key」这个附件栏。'
          '${filling.attachments.isEmpty ? '这张表现在没有附件栏' : '现在的附件栏有：${[for (final a in filling.attachments) '${a.id} ${filling.attachmentLabel(a)}'].join('、')}'}'));
  final name = '「${filling.attachmentLabel(slot)}」';
  final picked = [
    for (final path in filePaths(value, name))
      if (await forSchool(sentFile(context, path)) case (:final file, name: final fileName))
        HallPickedFile(path: file.path, name: fileName, size: file.lengthSync(), sent: path),
  ];
  try {
    filling.setSent(slot, picked);
  } on AttachmentRefusal catch (refusal) {
    throw ToolArgumentError(switch (refusal) {
      AttachmentTooMany(:final max) => '$name最多 $max 个文件',
      AttachmentWrongType() => '$name只收 ${slot.limits.extensions.join('、')} 格式的文件',
      AttachmentTooLarge(:final megabytes) => '$name单个文件不超过 $megabytes MB',
    });
  }
}

/// 一个文件位给模型看的样子：编号、名字、要求、填了哪些。用户在卡片上选的只给个数。
Map<String, Object?> _attachment(HallFilling filling, HallFillAttachment a) {
  final limits = a.limits;
  final files = filling.filesOf(a);
  final sent = [for (final f in files) ?f.sent];
  return {
    'id': a.id,
    'name': filling.attachmentLabel(a),
    if (a.required) 'required': true,
    if (limits.extensions.isNotEmpty) 'format': limits.extensions.join('、'),
    if (limits.maxMegabytes > 0) 'size': '单个不超过 ${limits.maxMegabytes} MB',
    if (limits.maxCount > 0) 'count': '最多 ${limits.maxCount} 个',
    if (sent.isNotEmpty) 'files': sent,
    if (files.length > sent.length) 'picked_by_user': files.length - sent.length,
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
      if (p.message.isNotEmpty && !declared.contains(p.key)) '${p.message}${p.blocking ? '' : '（提醒，不影响提交）'}',
  }.toList();
}

/// 报修单：按栏目名填，选项给选项上的字，照片栏给用户发来的照片的路径。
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
      final photos = filling.photoFields.where((f) => f.label == key.trim()).firstOrNull;
      if (photos != null) {
        filling.setSent(photos, [
          for (final path in filePaths(value, '「${photos.label}」'))
            // 与报修页一样，压到长边 2048 再传。
            if (await forSchool(sentFile(context, path), edge: 2048) case (:final file, :final name))
              RepairPick(path: file.path, name: name, sent: path),
        ]);
        continue;
      }
      filling.fill(filling.fieldNamed(key.trim()), '$value');
    } on ToolArgumentError catch (error) {
      problems.add(error.message);
    }
  }
  filling.version++;
  final card = RepairFillCard(filling, filling.version);
  return ToolOutput(
    items: {ref: CardItem(card)},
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
        for (final f in filling.photoFields)
          {
            'name': f.label,
            'kind': '照片',
            if (f.required) 'required': true,
            if (filling.photosOf(f) case final photos when photos.isNotEmpty) ...{
              if ([for (final p in photos) ?p.sent] case final sent when sent.isNotEmpty) 'files': sent,
              if (photos.where((p) => p.sent == null).length case final int n when n > 0) 'picked_by_user': n,
            },
            if (f.accept.isNotEmpty) 'format': f.accept.join('、'),
            if (f.help.isNotEmpty) 'hint': f.help,
          },
      ],
      'missing': [for (final f in filling.missing) f.label],
      if (problems.isNotEmpty) 'not_filled': problems,
      'view': viewLine(ViewLayout.group, [ref]),
      'next': '报修单已放在回复下方。fields 按栏目名称传值，单选写选项名称；故障情况、地点和时间只填写用户说过的内容，联系方式已按个人信息填好。'
          '现在只是填写，没有提交。用户要求提交时用 hall_submit。',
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
      items: {ref: CardItem(c)},
      cards: [c],
      data: {'status': 'incomplete', 'missing': missing, 'next': '没有提交。问清 missing 中的内容，用 hall_fill 填写后再提交。'},
    ));
  }
  final form = repair.form;
  final fields = [
    for (final f in filling.fillable)
      if (filling.textOf(f) case final String v) '${f.label}=$v',
    for (final f in filling.photoFields)
      if (filling.photosOf(f) case final photos when photos.isNotEmpty) '${f.label}：${[for (final p in photos) p.name].join('、')}',
  ];
  return WriteStep(
    intent: '提交报修「${form.name}」（交给${form.department}受理），提交后撤不回；各栏：${fields.join('；')}',
    needsUser: true,
    execute: () async {
      await filling.submit(pressed: false);
      final c = card();
      return ToolOutput(
        items: {ref: CardItem(c)},
        cards: [c],
        data: {
          'status': 'done',
          'note': '「${form.name}」已提交，等待${form.department}受理。',
          'view': viewLine(ViewLayout.group, [ref]),
        },
      );
    },
    card: (confirm) {
      filling.pending = confirm;
      final c = card();
      return ToolOutput(
        items: {ref: CardItem(c)},
        cards: [c],
        data: {
          ...waiting('提交报修'),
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
  String get description => '''
提交 hall_fill 填写的申请或报修单。用户明确说「提交」「直接交」时使用；只说填写时不要调用。
结果中的 warnings 是不影响提交的提醒：能按用户的话修正的，先用 hall_fill 修正；用户要求照现状提交时，再调用一次。''';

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
        items: {id: CardItem(c), ...items},
        data: {'status': 'incomplete', 'view': viewLine(ViewLayout.group, [id, ...items.keys]), ...data},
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
        'next': [
          '没有提交。',
          if (missing.isNotEmpty || blocking.isNotEmpty) '请用户在卡片上补齐，或问清内容后用 hall_fill 填写。',
          if (files.isNotEmpty) '附件用 hall_fill 填用户发来的文件；没有合适的，请用户在卡片上选择。',
        ].join(),
      });
    }
    final warnings = [for (final p in found) if (!p.blocking) p.message];
    final warned = warnings.join('\n');
    if (warnings.isNotEmpty && filling.warned != warned) {
      filling.warned = warned;
      return hold({
        'warnings': warnings,
        'next': '没有提交。warnings 是提醒，不影响提交：能按用户的话修正的，用 hall_fill 修正后再提交；'
            '需要用户提供内容的，先询问；用户要求照现状提交时，再调用一次 hall_submit。',
      });
    }
    await filling.refreshDeclared();
    if (!filling.declared) {
      final declaration = DeclarationCard(HallDeclaration(filling: filling, auth: context.auth));
      final declarationId = context.refs.name('dc', filling.declarationDigest);
      return hold(
        {
          'next': '没有提交。用户需要先在确认卡上按「确认」，同意须知和本人声明，再调用 hall_submit。',
        },
        extra: [declaration],
        items: {declarationId: CardItem(declaration)},
      );
    }
    final settings = await context.auth.read();
    final departments = matter.departments.join('、');
    return WriteStep(
      intent: submitIntent(filling, said: context.said),
      scope: AllowScope(tool: name, key: 'matter:${matter.id}', action: AllowAction.submit, subject: matter.name),
      // 同一事项第一次通过助手提交：先给预览卡，由用户按。
      needsUser: !settings.submitted.contains(matter.id),
      execute: () async {
        await filling.confirmAll();
        await filling.submit(pressed: false);
        final c = card();
        return ToolOutput(
          items: {id: CardItem(c)},
          data: {
            'status': 'done',
            'note': '「${matter.name}」已提交${filling.number == null ? '' : '，申请号 ${filling.number}'}'
                '${departments.isEmpty ? '' : '，等待$departments审核'}。${filling.canRevoke ? '用户可以在卡片上撤回。' : ''}',
            'view': viewLine(ViewLayout.group, [id]),
          },
          cards: [c],
        );
      },
      card: (confirm) {
        filling.pending = confirm;
        final c = card();
        return ToolOutput(
          items: {id: CardItem(c)},
          data: {
            ...waiting('提交申请'),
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
///
/// 证件号、银行账号这类不写出来，这一句要发给核对模型，见 [_privateNote]。[said] 是用户说过的话。
String submitIntent(HallFilling filling, {List<String> said = const []}) {
  final matter = filling.matter;
  final words = _compact(said.join('\n'));
  // 不是沿用的、不是用户填的，就是助手填的：号码不写出来，核对模型看不出是不是编的，替它比对好。
  String private(String text, {required bool byAssistant}) =>
      _privateNote(text, byAssistant ? words.contains(_compact(text)) : null);
  String from(DateTime? at, bool byUser) => at != null ? '（沿用 ${pastDay(at)} 那次）' : byUser ? '（用户在卡片上填写）' : '';
  final fields = [
    for (final f in filling.fields)
      if (!filling.isConfirmation(f) && !HallFilling.isAttachment(f))
        if (filling.textOf(f) case final String value)
          '${f.label}=${isPrivateField(f.field) ? private(value, byAssistant: f.editable && filling.fieldFrom(f) == null && !filling.fieldByUser(f)) : value}${f.editable ? '' : '（系统带出）'}${from(filling.fieldFrom(f), f.editable && filling.fieldByUser(f))}',
    for (final t in filling.tables)
      if (!t.editable)
        ...[if (filling.rowsOf(t).isNotEmpty) '${t.label} ${filling.rowsOf(t).length} 行（系统带出）']
      else
        for (final (i, r) in filling.rowsOf(t).indexed)
          if ([
            for (final c in t.repeat.columns)
              if (t.writable(c) && c.key != t.repeat.numberColumn)
                if (filling.cellText(c, r) case final String text)
                  '${c.label ?? c.key}=${isPrivateField(c) ? private(text, byAssistant: filling.rowFrom(t, r) == null && !filling.rowByUser(t, r)) : text}',
          ]
              case final cells when cells.isNotEmpty)
            '${t.label}第 ${i + 1} 行：${cells.join('，')}${from(filling.rowFrom(t, r), filling.rowByUser(t, r))}',
    for (final a in filling.attachments)
      if (filling.filesOf(a).isNotEmpty) '${filling.attachmentLabel(a)}：${[for (final f in filling.filesOf(a)) f.name].join('、')}',
  ];
  final departments = matter.departments.join('、');
  return '提交「${matter.name}」申请${departments.isEmpty ? '' : '（交给$departments审核）'}，提交后撤不回；各栏：${fields.join('；')}';
}

/// 证件号这类在提交说明里的写法。带一个随内容变的标记：授权按这一句是否一字不差来认，确认以后
/// 又改了号码，要重新确认。标记用只在这次运行里有效的随机密钥算，推不回号码。
String _privateNote(String text, bool? saidByUser) {
  final mark = '${Hmac(sha256, _markKey).convert(utf8.encode(text))}'.substring(0, 8);
  final source = switch (saidByUser) {
    null => '',
    true => '，与用户说的一致',
    false => '，用户没有说过这个号码',
  };
  return '已填（内容不提供，标记 $mark$source）';
}

final _markKey = List.generate(32, (_) => Random.secure().nextInt(256));

/// 比对号码用：去掉空白与连字符，字母不分大小写。
String _compact(String text) => text.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();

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
