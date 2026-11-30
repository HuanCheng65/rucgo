import '../../systems/hall/hall.dart';
import '../hall_filling.dart';
import '../results.dart';
import '../tool.dart';

/// 把用户说的内容填进办事大厅的申请表，只存草稿，不提交。
class HallFillTool extends AgentTool {
  const HallFillTool();

  @override
  bool get writes => true;

  @override
  String get name => 'hall_fill';

  @override
  String get description => '替用户填写办事大厅事项的申请表（事项编号 m_ 来自 hall_search），只填不交。'
      'fields 按表上的栏目名给值：文字直接写；单选、下拉写选项名称（多选给数组）；'
      '日期写 YYYY-MM-DD，带时刻的写 YYYY-MM-DD HH:MM；人员写姓名或学号工号。'
      '各栏的来源：姓名、学号、学院这类由系统带出的栏（可推断）不用填；其余栏（用户给）只填用户说过的内容，不要编，'
      '事由、电话、日期这类用户没说的就空着。不知道有哪些栏时先只给 matter 调用一次，结果里有栏目清单。'
      '同一个事项再调用是接着填，已填的不会丢。结果里 missing 是还空着的必填栏：选项是固定几个的，用 ask_user 拿这些选项问；'
      '要用户写一段话的，直接在回答里问，也可以留给用户在卡片上补。'
      '回复下方会显示申请卡，提交要用户在卡片上按「提交申请」。'
      '要上传附件、分几步填写、只能在电脑上办的事项填不了，结果会说明，那时用 app_open（target 为 matter）交给用户。';

  @override
  Map<String, Object?> get parameters => {
        'type': 'object',
        'properties': {
          'matter': {'type': 'string', 'description': 'hall_search 给的 m_ 编号'},
          'fields': {
            'type': 'object',
            'description': '栏目名 → 值',
            'additionalProperties': {
              'anyOf': [
                {'type': 'string'},
                {'type': 'array', 'items': {'type': 'string'}},
              ],
            },
          },
        },
        'required': ['matter'],
      };

  @override
  Set<String> get sites => {Sites.hall};

  @override
  StepTopic topic(ToolArgs args, ToolContext context) =>
      HallFillTopic(switch (args.string('matter')) { final String ref => context.refs.peek<HallMatter>(ref)?.name, null => null });

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final ref = args.string('matter') ?? (throw const ToolArgumentError('matter 必填'));
    final matter = context.refs.get<HallMatter>(ref, '事项');
    if (matter is! HallFormMatter) {
      throw const ToolUnavailable('这个事项不是填表办理的（是预约或外部链接）。请用 app_open（target 为 matter）交给用户。');
    }
    final given = switch (args.raw['fields']) {
      null => const <String, Object?>{},
      final Map<String, dynamic> map => map,
      _ => throw const ToolArgumentError('fields 应是「栏目名 → 值」的对象'),
    };
    final fillings = context.fillings;
    var filling = fillings.open(matter.id);
    if (filling == null) {
      filling = await HallFilling.start(matter, context.data);
      fillings.add(filling);
    }
    final problems = <String>[];
    for (final MapEntry(:key, :value) in given.entries) {
      try {
        await filling.fill(filling.fieldNamed(key.trim()), value);
      } on ToolArgumentError catch (error) {
        problems.add(error.message);
      }
    }
    // 填进去的值可能让规则显示出新的必填栏，其中有助手填不了的就整件交给填写页。
    filling.checkReach();
    filling.version++;
    final notes = filling.takeNotes();
    return ToolOutput(
      data: {
        'matter': matter.name,
        'fields': [
          for (final f in filling.fields)
            {
              'name': f.label,
              'value': ?filling.textOf(f),
              if (f.required) 'required': true,
              if (!f.editable) 'by_system': true,
              if (f.editable && f.field.options.isNotEmpty) 'options': [for (final o in filling.optionsOf(f)) o.name],
            },
        ],
        'missing': [for (final f in filling.missing) f.label],
        if (problems.isNotEmpty) 'not_filled': problems,
        if (notes.isNotEmpty) 'form_messages': notes,
        'next': '回复下方已放好申请卡。用户确认内容后在卡片上按「提交申请」才会提交；缺的栏也可以在卡片上补。',
      },
      cards: [HallFillCard(filling, filling.version)],
    );
  }
}

/// 把申请交给用户提交。模型不能自己提交：这里只检查能不能交、把卡片再放一次，真正
/// 的提交由卡片上的「提交申请」按钮触发。
class HallSubmitTool extends AgentTool {
  const HallSubmitTool();

  @override
  bool get writes => true;

  @override
  String get name => 'hall_submit';

  @override
  String get description => '用户说要提交 hall_fill 填好的申请时调用。它不会直接提交：'
      '会在回复下方放出申请卡，由用户核对后按「提交申请」。还有空着的必填栏时会列出来，先问用户补齐。'
      '不要说已经提交。';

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
      HallSubmitTopic(switch (args.string('matter')) { final String ref => context.refs.peek<HallMatter>(ref)?.name, null => null });

  @override
  Future<ToolOutput> run(ToolArgs args, ToolContext context) async {
    final ref = args.string('matter') ?? (throw const ToolArgumentError('matter 必填'));
    final matter = context.refs.get<HallMatter>(ref, '事项');
    final filling = context.fillings.open(matter.id) ??
        (throw const ToolArgumentError('这个事项还没有填过，先用 hall_fill 填写'));
    final missing = [for (final f in filling.missing) f.label];
    filling.version++;
    return ToolOutput(
      data: {
        if (missing.isNotEmpty) 'missing': missing,
        'waiting_for_user': missing.isEmpty
            ? '申请卡已放在回复下方，用户核对后按「提交申请」才会提交。不要说已经提交。'
            : '还有必填栏空着，「提交申请」按钮暂不可用。请用户补齐（可在卡片上点那一栏补填），或告诉你内容后用 hall_fill 填上。',
      },
      cards: [HallFillCard(filling, filling.version)],
    );
  }
}
