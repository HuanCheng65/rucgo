/// 助手代填的一份办事大厅申请：草稿在规则引擎里，提交要用户在卡片上按。
///
/// 走的是原生填写页的那一套（start-data 预填、规则引擎、数据源），只是不画整张表：
/// 模型按栏目名给值，这里换成各种控件的取值写进草稿；用户在卡片上补填缺的几栏，
/// 读完须知，按「提交申请」才真正提交。
library;

import '../systems/hall/engine.dart';
import '../systems/hall/form.dart';
import '../systems/hall/form_draft.dart';
import '../systems/hall/hall.dart';
import 'actions.dart';
import 'assistant_data.dart';
import 'tool.dart';

/// 助手能填的栏。附件、图片、地区、国家、重复表要在填写页里一项项选，交给页面。
const assistantFillable = {
  FieldKind.text,
  FieldKind.multiline,
  FieldKind.number,
  FieldKind.user,
  FieldKind.radio,
  FieldKind.select,
  FieldKind.checkbox,
  FieldKind.date,
  FieldKind.person,
};

/// 栏目在卡片上的一行。
class HallFillField {
  const HallFillField({required this.form, required this.field, required this.editable, required this.required});

  final HallForm form;
  final HallFormField field;

  /// 能改：权限可填、规则没锁住，而且是助手填得了的种类。
  final bool editable;
  final bool required;

  String get label => field.label ?? field.key;
}

enum HallFillState { filling, submitting, submitted }

/// 一份正在填的申请。一段对话里同一个事项只有一份，模型再调 hall_fill 时接着填。
class HallFilling extends CardAction {
  HallFilling._(this.matter, this.launch, this._draft, this._data);

  final HallFormMatter matter;
  final HallLaunch launch;
  final HallDraft _draft;
  final AssistantData _data;

  HallFillState state = HallFillState.filling;

  /// 提交后在「我的申请」里认出的那条的流程号；认不出为空。
  String? number;

  /// 规则给出的提示（「请先关注公众号」这类），卡片上显示，也告诉模型。取走后清空。
  final List<String> _notes = [];

  /// 每调一次 hall_fill 加一。卡片只在最新的那一张上画整份表，免得两张卡各有一个
  /// 提交按钮。
  int version = 0;

  /// 须知读过了，提交时不再弹。
  bool noticesRead = false;

  @override
  bool get busy => state == HallFillState.submitting;

  List<HallForm> get forms => _draft.forms;

  List<FormNotice> get notices => [for (final f in forms) ...f.notices];

  /// 起一份草稿。办不了时（分步骤、表单认不全、要附件之类）抛 [ToolUnavailable]，
  /// 原话告诉模型改用 app_open。
  static Future<HallFilling> start(HallFormMatter matter, AssistantData data) async {
    if (matter.pcOnly) {
      throw const ToolUnavailable('这个事项只能在电脑端网页发起。请告诉用户在电脑上办理。');
    }
    final launch = await data.hallLaunch(matter);
    if (launch.stepNames.isNotEmpty) {
      throw ToolUnavailable('这个事项分 ${launch.stepNames.length} 步填写，助手暂时代填不了。'
          '请用 app_open（target 为 matter）把事项交给用户，在 App 里填写。');
    }
    for (final f in launch.forms) {
      final reasons = switch (f.form) {
        HallFormUnsupported(:final reasons) => reasons,
        HallForm(:final fillBlockers) => fillBlockers,
      };
      if (reasons.isNotEmpty) {
        throw const ToolUnavailable('这个事项的表单 App 内填不了，要在网页办理。'
            '请用 app_open（target 为 matter）把事项交给用户。');
      }
    }
    final draft = await data.hallDraft(launch);
    final filling = HallFilling._(matter, launch, draft, data);
    try {
      if (draft.violations.isNotEmpty) {
        throw const ToolUnavailable('这个事项的表单 App 内填不了，要在网页办理。'
            '请用 app_open（target 为 matter）把事项交给用户。');
      }
      await filling._settle();
      filling._checkOutOfReach();
    } on Object {
      draft.dispose();
      rethrow;
    }
    return filling;
  }

  bool _released = false;

  /// 关掉规则引擎。之后各栏的值仍能读（读的是最后一次算好的），只是不能再改。
  void release() {
    if (_released) return;
    _released = true;
    _draft.dispose();
  }

  @override
  void dispose() {
    release();
    super.dispose();
  }

  /// 此刻显示着的栏，按表上的先后。
  List<HallFillField> get fields => [
        for (final form in forms)
          for (final b in form.blocks)
            if (b is HallFormField && _draft.visible(form, b.key))
              HallFillField(
                form: form,
                field: b,
                editable: !_draft.readonly(form, b.key) && assistantFillable.contains(b.kind),
                required: _draft.required(form, b.key),
              ),
      ];

  Object? valueOf(HallFillField f) => _draft.valueOf(f.form, f.field.key);

  /// 给人看的取值；空着为 null。
  String? textOf(HallFillField f) {
    try {
      return formValueText(f.field, valueOf(f), images: (n) => '$n');
    } on FormatException {
      return null;
    }
  }

  /// 必填而空着的栏。
  List<HallFillField> get missing => [for (final f in fields) if (f.required && textOf(f) == null) f];

  /// 由系统带出、不能改的栏（姓名、学号这类）。
  List<HallFillField> get prefilled => [
        for (final f in fields)
          if (!f.editable && f.field.kind == FieldKind.user && textOf(f) != null) f,
      ];

  /// 当前的选项：规则或数据源改过的优先。
  List<FieldOption> optionsOf(HallFillField f) => _draft.optionsOf(f.form, f.field.key) ?? f.field.options;

  List<String> takeNotes() {
    final out = [..._notes];
    _notes.clear();
    return out;
  }

  /// 按栏目名找一栏。
  HallFillField fieldNamed(String name) {
    final all = fields;
    final hit = all.where((f) => f.label == name).firstOrNull ??
        switch (all.where((f) => f.label.contains(name) || name.contains(f.label)).toList()) {
          [final only] => only,
          _ => null,
        };
    if (hit == null) {
      throw ToolArgumentError('表上没有「$name」这一栏。现在的栏目有：${[for (final f in all) f.label].join('、')}');
    }
    return hit;
  }

  /// 把模型或用户给的一个值写进 [f]：文字照写，选项按名字认，日期按 YYYY-MM-DD
  /// （带时刻的栏 YYYY-MM-DD HH:MM），人员按姓名或学号工号去搜。认不出时抛
  /// [ToolArgumentError]，说清该怎么给。
  Future<void> fill(HallFillField f, Object? raw) async {
    if (!f.editable) {
      throw ToolArgumentError(_draft.readonly(f.form, f.field.key)
          ? '「${f.label}」由系统填写，不能改。'
          : '「${f.label}」要在填写页里选择或上传，助手填不了。');
    }
    final value = await _valueFor(f, raw);
    await _draft.set(f.form, f.field.key, value);
    await _settle();
    notifyListeners();
  }

  /// 直接写一个控件取值（日期选择器、人员候选给的就是现成的值）。
  Future<void> setRaw(HallFillField f, Object? value) async {
    await _draft.set(f.form, f.field.key, value);
    await _settle();
    notifyListeners();
  }

  Future<List<Map<String, dynamic>>> searchPeople(HallFillField f, String keyword) =>
      _data.hallSearchPeople(launch, f.form, f.field.key, keyword);

  Future<Object?> _valueFor(HallFillField f, Object? raw) async {
    final field = f.field;
    List<String> texts() => switch (raw) {
          final String s => [s.trim()],
          final List l when l.every((e) => e is String) => [for (final e in l) (e as String).trim()],
          final num n => ['$n'],
          _ => throw ToolArgumentError('「${f.label}」的值应是文字，或文字的数组'),
        };
    String one() => switch (texts()) {
          [final only] when only.isNotEmpty => only,
          _ => throw ToolArgumentError('「${f.label}」只能填一个值'),
        };
    switch (field.kind) {
      case FieldKind.text || FieldKind.multiline || FieldKind.user:
        return one();
      case FieldKind.number:
        final text = one();
        if (num.tryParse(text) == null) throw ToolArgumentError('「${f.label}」要填数字，收到的是「$text」');
        return text;
      case FieldKind.radio || FieldKind.select || FieldKind.checkbox:
        final options = optionsOf(f);
        Map<String, String> pick(String name) {
          final exact = options.where((o) => o.name == name).toList();
          final near = exact.isNotEmpty ? exact : options.where((o) => o.name.contains(name)).toList();
          if (near.length != 1) {
            throw ToolArgumentError('「${f.label}」的选项是：${[for (final o in options) o.name].join('、')}，'
                '「$name」${near.isEmpty ? '不在其中' : '对得上不止一个'}');
          }
          return {'name': near.single.name, 'value': near.single.value};
        }
        final names = texts();
        final many = field.kind == FieldKind.checkbox || field.multiple;
        if (!many && names.length != 1) throw ToolArgumentError('「${f.label}」只能选一项');
        if (field.maxPicks case final int max when names.length > max) {
          throw ToolArgumentError('「${f.label}」最多选 $max 项');
        }
        final picked = [for (final n in names) pick(n)];
        return switch (field.kind) {
          FieldKind.radio => picked.single,
          FieldKind.select when !field.listValued => picked.single,
          _ => picked,
        };
      case FieldKind.date:
        return _date(f, one()).toUtc().toIso8601String();
      case FieldKind.person:
        return _person(f, one());
      case FieldKind.serial ||
            FieldKind.quote ||
            FieldKind.count ||
            FieldKind.images ||
            FieldKind.files ||
            FieldKind.region ||
            FieldKind.country:
        throw StateError('${field.kind} 不在 assistantFillable 里，不该走到这里');
    }
  }

  DateTime _date(HallFillField f, String text) {
    final pick = f.field.date ?? const DatePick(mode: DateMode.datetime);
    final (pattern, example) = switch (pick.mode) {
      DateMode.date => (RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$'), '2026-12-01'),
      DateMode.datetime => (RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2})$'), '2026-12-01 14:30'),
      DateMode.month => (RegExp(r'^(\d{4})-(\d{1,2})$'), '2026-12'),
      DateMode.year => (RegExp(r'^(\d{4})$'), '2026'),
    };
    final m = pattern.firstMatch(text);
    if (m == null) throw ToolArgumentError('「${f.label}」应写成 $example 这样，收到的是「$text」');
    int at(int i) => i <= m.groupCount ? int.parse(m[i]!) : (i <= 3 ? 1 : 0);
    final value = DateTime(at(1), at(2), at(3), at(4), at(5));
    // 可选范围照填写页（网页 disableTypeFn）：相对的以今天零点为准。联动里的结束时间
    // 由规则管，这里不限。
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime? first, last;
    if (!(pick.isEnd && pick.bindKey != null)) {
      if (pick.beforeDays case final int days) first = today.subtract(Duration(days: days));
      if (pick.laterDays case final int days) last = today.add(Duration(days: days + 1));
      if (pick.from case final DateTime from) first = DateTime(from.year, from.month, from.day);
      if (pick.to case final DateTime to) last = DateTime(to.year, to.month, to.day + 1);
    }
    if ((first != null && value.isBefore(first)) || (last != null && !value.isBefore(last))) {
      throw ToolArgumentError('「${f.label}」不在可选范围里');
    }
    return value;
  }

  /// 人员搜索栏：按姓名或学号工号搜，正好一人才填；不止一人时把候选列出来，请用户说
  /// 是哪一位（给学号工号）。
  Future<Map<String, Object?>> _person(HallFillField f, String keyword) async {
    final rows = await _data.hallSearchPeople(launch, f.form, f.field.key, keyword);
    final exact = [for (final r in rows) if ('${r['name']}' == keyword || '${r['number']}' == keyword) r];
    final hits = exact.isNotEmpty ? exact : rows;
    if (hits.length == 1) return personValue(f.field.person!, hits.single);
    if (hits.isEmpty) throw ToolArgumentError('「${f.label}」里搜不到「$keyword」。请向用户确认姓名或学号工号。');
    throw ToolArgumentError('「${f.label}」里「$keyword」对得上 ${hits.length} 人：'
        '${[for (final r in hits.take(8)) '${r['name']}（${[r['college'], r['number']].where((v) => '${v ?? ''}'.isNotEmpty).join('，')}）'].join('、')}。'
        '请让用户说是哪一位，再用学号工号填。');
  }

  /// 把规则要的数据源取回来、填回去，取到没有为止；规则的提示收进 [_notes]。
  Future<void> _settle() async {
    for (var requests = _draft.takeDataSources(); requests.isNotEmpty; requests = _draft.takeDataSources()) {
      // 同一个数据源排着几次的只取最后一次：参数是最新的。
      final latest = <(int, String, Object?), DataSourceRequest>{};
      for (final r in requests) {
        latest[(r.formId, r.key, (r.request['params'] as Map?)?['rRetableRowNum'])] = r;
      }
      for (final r in latest.values) {
        await _draft.applyDataSource(r, await _data.hallDataSource(r, launch));
      }
    }
    _notes.addAll(_draft.takeMessages());
    for (final alert in _draft.takeAlerts()) {
      _notes.add([alert.title, alert.content].where((s) => s.trim().isNotEmpty).join('：'));
    }
    if (_draft.violations.isNotEmpty) {
      throw const ToolUnavailable('这个事项的表单 App 内填不了，要在网页办理。'
          '请用 app_open（target 为 matter）把事项交给用户。');
    }
  }

  /// 显示着的必填栏里有助手填不了的（附件之类），整件交给填写页。
  void _checkOutOfReach() {
    final out = [
      for (final f in fields)
        if (f.required && !assistantFillable.contains(f.field.kind) && textOf(f) == null) f.label,
    ];
    if (out.isNotEmpty) {
      throw ToolUnavailable('这个事项要在填写页里上传或选择「${out.join('、')}」，助手代填不了。'
          '请用 app_open（target 为 matter）把事项交给用户。');
    }
  }

  /// 填完以后再查一遍：模型填的值可能让规则显示出新的必填栏。
  void checkReach() => _checkOutOfReach();

  /// 提交前的检查（必填、验证规则、字数），话由调用方给。
  Future<List<DraftProblem>> problems({
    required String Function(String label) missing,
    required String Function(int row, String label) missingInRow,
    required String Function(String label, int count) tooShort,
    required String Function(String label, int count) tooLong,
  }) =>
      _draft.problems(missing: missing, missingInRow: missingInRow, tooShort: tooShort, tooLong: tooLong);

  /// 提交。只由卡片上的按钮调用。
  ///
  /// 提交前先记下「我的申请」里已有的那些：提交接口不回流程号，提交后多出来的那一条
  /// 才是这一份。记不下（取不到列表）就不提交，把错误交给界面：用户再按一次即可。
  Future<void> submit() async {
    if (state != HallFillState.filling) return;
    state = HallFillState.submitting;
    notifyListeners();
    final Set<int> before;
    try {
      before = {for (final a in await _data.hallApplications()) a.instId};
      final outcome = await _data.hallSubmit(launch, await _draft.payload());
      if (outcome == HallSubmitOutcome.nextStep) {
        throw StateError('${matter.name} 按单步事项提交，服务端却说还有下一步');
      }
    } on Object {
      state = HallFillState.filling;
      notifyListeners();
      rethrow;
    }
    // 已经交上去了：之后取不到列表只是认不出流程号，不能再说提交失败。
    try {
      final added = [
        for (final a in await _data.hallApplications())
          if (a.appId == matter.id && !before.contains(a.instId)) a,
      ];
      if (added.length == 1) number = '${added.single.instId}';
    } on Object {
      number = null;
    }
    state = HallFillState.submitted;
    release();
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.submitApplication,
      number: number,
      modelNote: '用户在卡片上按了「提交申请」，「${matter.name}」已提交${number == null ? '' : '，申请号 $number'}，'
          '等待${matter.departments.isEmpty ? '' : matter.departments.join('、')}审核。',
    ));
  }
}

/// 一段对话里的各份申请。换新对话时全部释放（引擎跑在后台 isolate）。
class HallFillings {
  final _all = <HallFilling>[];

  /// 这个事项还没提交的那一份。提交了的不再接着填：再填同一个事项就重新起一份。
  HallFilling? open(int matterId) =>
      _all.where((f) => f.matter.id == matterId && f.state != HallFillState.submitted).lastOrNull;

  void add(HallFilling filling) => _all.add(filling);

  void dispose() {
    for (final f in _all) {
      f.dispose();
    }
    _all.clear();
  }
}
