/// 助手代填的一份办事大厅申请：草稿在规则引擎里；提交由授权关决定直接交还是放到卡片上
/// 由用户按（见 `HallSubmitTool`）。
///
/// 走的是原生填写页的那一套（start-data 预填、规则引擎、数据源），只是不画整张表：
/// 模型按栏目名给值，这里换成各种控件的取值写进草稿；用户在卡片上补填缺的几栏，
/// 读完须知后提交。
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../systems/hall/engine.dart';
import '../systems/hall/form.dart';
import '../systems/hall/form_draft.dart';
import '../systems/hall/hall.dart';
import 'actions.dart';
import 'assistant_data.dart';
import 'authorization.dart';
import 'hall_history.dart';
import 'tool.dart';

/// 证件号、银行账号这类栏填了以后给模型看的取值，不能再填回去。还在填的那张表上给的带编号，
/// 见 [HallFilling.toldOf]。
const privateFilled = '已填（内容不提供）';
const _placeholderStart = '已填（内容不提供';

/// 助手能填的栏。附件由用户在卡片上选文件（见 [HallFillAttachment]）；图片栏只在
/// 支付类事项里出现，交给填写页。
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
  FieldKind.region,
  FieldKind.country,
};

/// 栏目在卡片上的一行。
class HallFillField {
  const HallFillField({
    required this.id,
    required this.form,
    required this.field,
    required this.editable,
    required this.required,
  });

  /// 给模型的短编号（f1、f2…），一份申请里不变。栏目名会重名、会空着，填值按它认。
  final String id;

  final HallForm form;
  final HallFormField field;

  /// 能改：权限可填、规则没锁住，而且是助手填得了的种类。
  final bool editable;
  final bool required;

  String get label => field.label ?? field.key;
}

/// 一张显示着的重复表。
class HallFillTable {
  const HallFillTable({required this.id, required this.form, required this.repeat, required this.required});

  final String id;
  final HallForm form;
  final FormRepeat repeat;

  /// 至少要有一行。
  final bool required;

  String get label => repeat.label ?? repeat.key;

  /// 能增删行（整表按给的行替换）；否则行由系统带出（数据源），只能改可写的列。
  /// 表只读只是不能增删行，各列能不能改看列自己的权限，与网页 `isShowAddButton`
  /// 一样。
  bool get growable => repeat.access != FieldAccess.readonly && repeat.canAdd;

  /// 这一列能由助手写：列的权限可填，而且是助手填得了的种类。
  bool writable(HallFormField column) =>
      (column.access == FieldAccess.editable || column.access == FieldAccess.required) &&
      assistantFillable.contains(column.kind);

  /// 有没有一列可写。
  bool get editable => repeat.columns.any(writable);
}

/// 卡片上的一个文件位：一个附件栏，或重复表某一行的附件列。
class HallFillAttachment {
  const HallFillAttachment({
    required this.id,
    required this.form,
    required this.field,
    required this.required,
    this.table,
    this.row,
    this.buttonText,
  });

  /// 选的文件按它记。普通栏就是栏的编号；重复表的是「表编号.行号.列键」。
  final String id;

  final HallForm form;

  /// 附件栏，或重复表的附件列。
  final HallFormField field;

  final bool required;

  /// 在重复表里时，是哪张表、第几行（从 0 起）。
  final HallFillTable? table;
  final int? row;

  /// 规则按行改过的按钮文字（如落户申请按人员类别写的「上传出生医学证明」）。
  final String? buttonText;

  String get label => field.label ?? field.key;

  FileLimits get limits => field.files!;
}

/// 附件栏里的一个文件：用户在卡片上选的，或助手填的用户在对话里发来的。按「提交申请」时才上传；传过的记下结果，提交没成
/// 再按一次时不重传。
class HallPickedFile {
  HallPickedFile({required this.path, required this.name, required this.size, this.sent});

  final String path;
  final String name;

  /// 字节数；读不出为 null，交给服务端判断。
  final int? size;

  /// 助手填的：用户在对话里发来的那个文件的路径（/files/…）。用户在卡片上选的为空。
  final String? sent;

  /// 上传后附件栏里存的 `{name, url, id}`。
  Map<String, Object>? uploaded;
}

/// 选的文件不合附件栏的限制。
sealed class AttachmentRefusal implements Exception {
  const AttachmentRefusal();
}

class AttachmentTooMany extends AttachmentRefusal {
  const AttachmentTooMany(this.max);
  final int max;
}

class AttachmentWrongType extends AttachmentRefusal {
  const AttachmentWrongType(this.extension);
  final String extension;
}

class AttachmentTooLarge extends AttachmentRefusal {
  const AttachmentTooLarge(this.megabytes);
  final int megabytes;
}

/// 一份申请到了哪一步。先后有序：[HallFillings.open] 只认提交完成以前的。
enum HallFillState { filling, submitting, submitted, revoking, revoked }

/// 分步骤事项里已经走过的一步：步骤名，加上这一步选了什么（栏目名 → 取值）。[HallFillStep.told]
/// 是给模型看的，证件号这类不写出来。
class HallFillStep {
  const HallFillStep({required this.name, required this.choices});

  final String name;
  final List<({String label, String value, bool private})> choices;

  Map<String, String> get told => {for (final c in choices) c.label: c.private ? privateFilled : c.value};
}

/// 推进一步的结果。
enum HallAdvance {
  /// 服务端记下了这一步，换成了下一步的表。
  advanced,

  /// 服务端没有下一步，直接发起了申请（不该发生；发生了就照实说，不能再交一次）。
  submitted,
}

/// 一份正在填的申请。一段对话里同一个事项只有一份，模型再调 hall_fill 时接着填。
class HallFilling extends CardAction {
  HallFilling._(this.matter, this._launch, this._draft, this._data, this.reserveId, this._auth, this._history);

  final HallFormMatter matter;
  final AssistantData _data;

  /// 授权设置：提交后记下这个事项提交过、确认过的声明。
  final AuthStore _auth;

  /// 交上去的申请表记在这里（见 [HallRecord]）。
  final HallHistory _history;

  /// 授权关把提交做成了待确认卡片：卡上有「暂不提交」与「始终允许」。用户按了提交或
  /// 暂不提交以后清掉。
  PendingConfirm? pending;

  /// 须知与本人声明已经确认过（这一份原文）。
  bool declared = false;

  /// 上次 hall_submit 报给模型的只提醒的问题：模型补不了、再调一次时照现状提交。
  String? warned;

  /// 提交后在「我的申请」里认出的那一条；认不出为空。
  HallApplication? application;

  /// 约空间后要填的申请表：那次预约的预约号。表单的数据源凭它取回约下的资源与时段，
  /// 提交时一并带上；单独办的事项为空。
  final int? reserveId;

  /// 当前这一步的发起数据与草稿。分步骤的事项推进、退回时一起换掉。
  HallLaunch _launch;
  HallDraft _draft;

  HallLaunch get launch => _launch;

  /// 在这份申请里走过的前几步，卡片与模型据此说明选了什么。进来时服务端已在后面
  /// 的步骤（上回没办完）就没有记录，只知道步骤名。
  final List<HallFillStep> previous = [];

  /// 服务端记的进度与这一份对不上了（在网页或填写页里动过）。不再接着填。
  bool stale = false;

  /// 正在推进或退回一步。
  bool _stepping = false;

  HallFillState state = HallFillState.filling;

  /// 提交后在「我的申请」里认出的那条的流程号；认不出为空。
  String? number;

  /// 规则给出的提示（「请先关注公众号」这类），卡片上显示，也告诉模型。取走后清空。
  final List<String> _notes = [];

  /// 每调一次 hall_fill 加一。卡片只在最新的那一张上画整份表，免得两张卡各有一个
  /// 提交按钮。
  int version = 0;

  /// 栏目与重复表的短编号，按第一次出现的先后发。
  final _ids = <(int, String), String>{};

  /// 模型或用户填过的栏（编号）。没填过而有值的是系统带出或默认的。
  final _touched = <String>{};

  /// 这个事项以前交过的申请表，新的在前；起草时取一次。
  List<HallRecord> past = const [];

  /// 从以前交过的表带进来的栏（编号 → 哪次、带进来时的文字）与行（表编号与那一行的
  /// 样子 → 哪次）。改过以后对不上，就不再算沿用。
  final _reusedFields = <String, ({DateTime at, String text})>{};
  final _reusedRows = <(String, String), DateTime>{};

  /// 用户自己在卡片上填的栏（栏编号 → 当时的文字）与行（表编号、行的样子）。核对时注明，
  /// 免得把用户亲手添的人当成助手编的。之后又被改成别的就不算。
  final _byUserFields = <String, String>{};
  final _byUserRows = <(String, String)>{};

  /// 用户在卡片上选的文件：文件位编号 → 文件。
  final _picks = <String, List<HallPickedFile>>{};

  /// 整表替换时没跟上行的文件位（「表名第 n 行的列名」），要用户重新选。取走后清空。
  final List<String> _droppedPicks = [];

  /// 已经把整张表交给过模型。第一次调用中途出错（取数据源失败之类）时还没交出，
  /// 重试的那次照样给整张表，否则模型拿不到各栏的编号。
  bool listed = false;

  @override
  bool get busy => state == HallFillState.submitting || state == HallFillState.revoking || _stepping;

  /// 须知与本人声明的原文：须知的标题与正文、声明的文字，按表上的先后。
  List<({String title, String content})> get declarationItems => [
        for (final n in notices) (title: n.title, content: n.content),
        for (final f in confirmations)
          (title: f.label, content: confirmationText(f) == f.label ? '' : optionsOf(f).single.name),
      ];

  /// 须知与声明原文的摘要：用户确认过的按事项与它记下，原文变了要重新确认。
  String get declarationDigest =>
      sha256.convert(utf8.encode(jsonEncode([for (final i in declarationItems) [i.title, i.content]]))).toString();

  DeclarationRecord get declarationRecord =>
      DeclarationRecord(matterId: matter.id, matter: matter.name, digest: declarationDigest, added: DateTime.now());

  /// 按存着的确认记录更新 [declared]。条件须知出现、原文变了，就又是没确认过的。
  Future<void> refreshDeclared() async {
    final settings = await _auth.read();
    declared = declarationItems.isEmpty || settings.declared(matter.id, declarationDigest);
  }

  /// 提交成功后撤回：申请在「我的申请」里认出来了、服务端允许撤回、还在审批中。
  bool get canRevoke => state == HallFillState.submitted && (application?.revocable ?? false) && application!.ongoing;

  /// 撤回刚提交的申请。失败时回到已提交，把错误抛给界面。
  Future<void> revoke() async {
    final app = application;
    if (app == null || !canRevoke) return;
    state = HallFillState.revoking;
    notifyListeners();
    try {
      await _data.hallRevoke(app.instId);
    } on Object {
      state = HallFillState.submitted;
      notifyListeners();
      rethrow;
    }
    state = HallFillState.revoked;
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.revokeApplication,
      modelNote: '用户在卡片上按了「撤回」，「${matter.name}」的申请（申请号 ${app.instId}）已撤回。',
    ));
  }

  /// 待确认卡片上按了「暂不提交」：申请留着，可以接着改。
  void decline() {
    final confirm = pending;
    if (confirm == null || state != HallFillState.filling) return;
    pending = null;
    confirm.decline();
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.declined,
      modelNote: '用户在待确认卡片上按了「暂不提交」，「${matter.name}」没有提交，申请表还在，可以接着改。',
    ));
  }

  /// 分两步以上填写。只有一步的「分步骤」就是普通的表。
  bool get stepped => launch.stepNames.length > 1;

  /// 在最后一步（不分步骤的也算）：这一步交上去就发起了申请。
  bool get lastStep => !stepped || launch.step == launch.stepNames.length - 1;

  String? get stepName => stepped ? launch.stepNames[launch.step] : null;

  List<HallForm> get forms => _draft.forms;

  List<FormNotice> get notices => [for (final f in forms) ...f.notices];

  /// 起一份草稿。办不了时（表单认不全、第一步是整张申请表之类）抛
  /// [ToolUnavailable]，原话告诉模型改用 `<open>` 入口。
  ///
  /// 只有一步的「分步骤」事项就是普通的表：提交一次就办完（语料里 391–395、356）。
  /// 真正分两步的，服务端记着走到了哪一步，取到的就是那一步：多半是第一步，上回
  /// 推进了没办完的直接是后面的步骤，照样接着填、也能退回。
  static Future<HallFilling> start(HallFormMatter matter, AssistantData data,
      {int? reserveId, required AuthStore auth, required HallHistory history}) async {
    if (matter.pcOnly) {
      throw const ToolUnavailable('这个事项只能在电脑端网页发起。请告诉用户在电脑上办理。');
    }
    final launch = await data.hallLaunch(matter, reserveId: reserveId);
    _checkForms(launch);
    final draft = await data.hallDraft(launch);
    final filling = HallFilling._(matter, launch, draft, data, reserveId, auth, history);
    try {
      filling.past = await history.of(matter.id);
      await filling._ready();
    } on Object {
      draft.dispose();
      rethrow;
    }
    return filling;
  }

  /// 约空间之前先看一眼约好后要填的那张申请表助手能不能填（只读：取发起数据与表单
  /// 定义，不带预约号）：填不了就不去占时段，免得占下了又交不上。办不了时抛
  /// [ToolUnavailable]。只看表单认不认得，数据源要等带上预约号才取得到。
  static Future<void> precheck(HallFormMatter matter, AssistantData data) async {
    if (matter.pcOnly) throw const ToolUnavailable('约好后要填的申请表只能在电脑端网页发起。');
    final launch = await data.hallLaunch(matter);
    _checkForms(launch);
    if (launch.stepNames.length > 1) throw const ToolUnavailable('约好后要填的申请表分几步填写，助手代填不了。');
  }

  static const _toPage = '请在回答里用 <open refs="m_…"/> 把事项交给用户。';

  static void _checkForms(HallLaunch launch) {
    for (final f in launch.forms) {
      final reasons = switch (f.form) {
        HallFormUnsupported(:final reasons) => reasons,
        HallForm(:final fillBlockers) => fillBlockers,
      };
      if (reasons.isNotEmpty) throw const ToolUnavailable('这个事项的表单 App 内填不了，要在网页办理。$_toPage');
    }
  }

  /// 新换上的草稿能不能接着填：规则认得全、取完数据源、没有填不了的必填栏；不是
  /// 最后一步的还要是只有选项的一步（见 [_checkChoiceStep]）。
  Future<void> _ready() async {
    if (_draft.violations.isNotEmpty) throw const ToolUnavailable('这个事项的表单 App 内填不了，要在网页办理。$_toPage');
    await _settle();
    _checkOutOfReach();
    _checkChoiceStep();
  }

  /// 不是最后一步的，助手只推进「选办理类型」这样只有选项的一步（394 选学生组织、
  /// 606 选住宿或退宿）：这一步交上去服务端只记下进度，不发起申请、不存草稿
  /// （394 于 2026-11-30 实测）。第一步就是整张申请表的（377 在学证明：要核对个人
  /// 信息、可能要上传复核文件，第二步只是预览）不在此列，交给填写页。
  void _checkChoiceStep() {
    if (lastStep) return;
    const choices = {FieldKind.radio, FieldKind.select, FieldKind.checkbox};
    final other = [
      for (final f in fields)
        if (!_draft.readonly(f.form, f.field.key) && !choices.contains(f.field.kind)) f.label,
      for (final t in tables)
        if (t.editable) t.label,
    ];
    if (other.isNotEmpty) {
      throw ToolUnavailable('这个事项分 ${launch.stepNames.length} 步，「$stepName」这一步要填写「${other.join('、')}」，'
          '不只是选择办理类型，助手代填不了。$_toPage');
    }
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

  String _idOf(HallForm form, String key) => _ids.putIfAbsent((form.id, key), () => 'f${_ids.length + 1}');

  /// 此刻显示着的栏，按表上的先后。
  List<HallFillField> get fields => [
        for (final form in forms)
          for (final b in form.blocks)
            if (b is HallFormField && _draft.visible(form, b.key))
              HallFillField(
                id: _idOf(form, b.key),
                form: form,
                field: b,
                editable: !_draft.readonly(form, b.key) && assistantFillable.contains(b.kind),
                required: _draft.required(form, b.key),
              ),
      ];

  /// 此刻显示着的重复表。
  List<HallFillTable> get tables => [
        for (final form in forms)
          for (final b in form.blocks)
            if (b is FormRepeat && _draft.visible(form, b.key))
              HallFillTable(id: _idOf(form, b.key), form: form, repeat: b, required: _draft.required(form, b.key)),
      ];

  Object? valueOf(HallFillField f) => _draft.valueOf(f.form, f.field.key);

  /// 附件栏：卡片上画成文件位（见 [attachments]），不在 [missing] 里，助手经 [setSent] 填。
  static bool isAttachment(HallFillField f) => f.field.kind == FieldKind.files;

  /// 此刻显示着、用户能选文件的文件位，按表上的先后：附件栏，加上各重复表每一行
  /// 的附件列。只读的附件栏（如由经办人上传的「上传附件」）不算。
  List<HallFillAttachment> get attachments => [
        for (final form in forms)
          for (final b in form.blocks)
            if (b is HallFormField &&
                b.kind == FieldKind.files &&
                _draft.visible(form, b.key) &&
                !_draft.readonly(form, b.key))
              HallFillAttachment(id: _idOf(form, b.key), form: form, field: b, required: _draft.required(form, b.key))
            else if (b is FormRepeat && _draft.visible(form, b.key))
              ..._rowAttachments(
                  HallFillTable(id: _idOf(form, b.key), form: form, repeat: b, required: _draft.required(form, b.key))),
      ];

  /// 重复表各行的附件列。按行改过的显示、必填与按钮文字照规则（`resetRtable`）。
  List<HallFillAttachment> _rowAttachments(HallFillTable t) => [
        for (final (i, _) in rowsOf(t).indexed)
          for (final c in t.repeat.columns)
            if (c.kind == FieldKind.files &&
                (c.access == FieldAccess.editable || c.access == FieldAccess.required) &&
                (_draft.rowStatus(t.form, t.repeat.key, i, c.key)?.visible ?? true))
              HallFillAttachment(
                id: '${t.id}.${i + 1}.${c.key}',
                form: t.form,
                field: c,
                required: _draft.rowStatus(t.form, t.repeat.key, i, c.key)?.required ?? c.access == FieldAccess.required,
                table: t,
                row: i,
                buttonText: switch (_draft.rowAttr(t.form, t.repeat.key, i, c.key)?['buttontext']) {
                  final String s when s.trim().isNotEmpty => s.trim(),
                  _ => null,
                },
              ),
      ];

  /// [slot] 里已选的文件。
  List<HallPickedFile> filesOf(HallFillAttachment slot) => List.unmodifiable(_picks[slot.id] ?? const []);

  /// 按编号或名字找一个文件位；没有、或名字对得上不止一个时为空。
  HallFillAttachment? attachmentNamed(String name) {
    final all = attachments;
    return all.where((a) => a.id == name).firstOrNull ??
        switch (all.where((a) => attachmentLabel(a) == name || a.label == name).toList()) {
          [final only] => only,
          _ => null,
        };
  }

  /// [slot] 换成用户在对话里发来的这几个文件；用户在卡片上选的留着。不合限制时抛
  /// [AttachmentRefusal]，什么也不改。
  void setSent(HallFillAttachment slot, List<HallPickedFile> files) {
    final before = filesOf(slot);
    _picks[slot.id] = [for (final f in before) if (f.sent == null) f];
    try {
      for (final f in files) {
        pick(slot, f);
      }
    } on AttachmentRefusal {
      _picks[slot.id] = [...before];
      rethrow;
    }
    notifyListeners();
  }

  /// 记下用户为 [slot] 选的一个文件，不发任何请求：上传在按「提交申请」时。
  /// 个数、格式、大小不合限制时抛 [AttachmentRefusal]（读不出大小的交给服务端）。
  void pick(HallFillAttachment slot, HallPickedFile file) {
    if (state != HallFillState.filling) throw StateError('申请已在提交或已提交，不能再选文件');
    final limits = slot.limits;
    final have = _picks[slot.id] ?? const [];
    final extension = file.name.contains('.') ? file.name.split('.').last.toLowerCase() : '';
    if (limits.maxCount > 0 && have.length >= limits.maxCount) throw AttachmentTooMany(limits.maxCount);
    if (limits.extensions.isNotEmpty && !limits.extensions.contains(extension)) throw AttachmentWrongType(extension);
    if (limits.maxMegabytes > 0 && (file.size ?? 0) > limits.maxMegabytes * 1024 * 1024) {
      throw AttachmentTooLarge(limits.maxMegabytes);
    }
    (_picks[slot.id] ??= []).add(file);
    notifyListeners();
  }

  void unpick(HallFillAttachment slot, HallPickedFile file) {
    if (state != HallFillState.filling) throw StateError('申请已在提交或已提交，不能再改文件');
    if (_picks[slot.id]?.remove(file) != true) throw StateError('${slot.id} 里没有 ${file.name}');
    notifyListeners();
  }

  /// 必填而还没选文件的文件位。
  List<HallFillAttachment> get missingAttachments => [
        for (final a in attachments)
          if (a.required && filesOf(a).isEmpty) a,
      ];

  /// 文件位给人看的名字：普通栏是栏目名；重复表的是「表名第 n 行的列名」，规则给了
  /// 按钮文字的再括上（「上传进京批件」）。
  String attachmentLabel(HallFillAttachment a) => switch (a.table) {
        null => a.label,
        final t => '${t.label}第 ${a.row! + 1} 行的${a.label}${a.buttonText == null || a.buttonText == a.label ? '' : '（${a.buttonText}）'}',
      };

  List<String> takeDroppedPicks() {
    final out = [..._droppedPicks];
    _droppedPicks.clear();
    return out;
  }

  /// 给人看的取值；空着为 null。
  String? textOf(HallFillField f) {
    try {
      return formValueText(f.field, valueOf(f), images: (n) => '$n');
    } on FormatException {
      return null;
    }
  }

  /// 重复表现在的各行。
  List<Map<String, Object?>> rowsOf(HallFillTable t) => [
        for (final r in (_draft.valueOf(t.form, t.repeat.key) as List?) ?? const []) (r as Map).cast<String, Object?>(),
      ];

  /// 给模型的占位文字 → 真的内容。
  final _placeholders = <String, String>{};

  String _placeholderFor(String text) {
    for (final MapEntry(:key, :value) in _placeholders.entries) {
      if (value == text) return key;
    }
    final placeholder = '$_placeholderStart，编号 ${_placeholders.length + 1}）';
    _placeholders[placeholder] = text;
    return placeholder;
  }

  /// 模型原样传回的占位文字换成真的内容：改重复表要把整表各行重写一遍，没改的号码靠它留住。
  /// 只能填回证件号、银行账号这类栏，填进别的栏就等于把内容给了模型。
  Object? _unmask(HallFormField field, String name, Object? raw) {
    if (raw is List && raw.length == 1) return _unmask(field, name, raw.single);
    if (raw is! String || !raw.trim().startsWith(_placeholderStart)) return raw;
    final text = _placeholders[raw.trim()];
    if (text == null) throw ToolArgumentError('$name的占位文字对不上，要保留原来的内容就把占位文字原样传回');
    if (!isPrivateField(field)) throw ToolArgumentError('$name不是证件号、银行账号这类栏，不能填占位文字');
    return text;
  }

  /// [textOf] 给模型看的样子：证件号、银行账号这类只给占位文字。模型服务是外部的，而号码在
  /// 卡片上看得到、由 App 直接填进表里，模型用不着。
  String? toldOf(HallFillField f) => switch (textOf(f)) {
        final String text => isPrivateField(f.field) ? _placeholderFor(text) : text,
        null => null,
      };

  /// [cellText] 给模型看的样子，见 [toldOf]。
  String? cellTold(HallFormField column, Map<String, Object?> row) => switch (cellText(column, row)) {
        final String text => isPrivateField(column) ? _placeholderFor(text) : text,
        null => null,
      };

  /// 一行里一格的取值；空着为 null。勾上的勾写成「是」，界面另有说法。
  String? cellText(HallFormField column, Map<String, Object?> row) {
    if (isTick(column)) return switch (row[column.key]) { final List l when l.isNotEmpty => '是', _ => null };
    try {
      return formValueText(column, row[column.key], images: (n) => '$n');
    } on FormatException {
      return null;
    }
  }

  /// 声明：必填而只有一个选项的单选、复选、下拉（「本人承诺」这类）。不选就交
  /// 不了，选只有一个可选。选填的单选项（如「销假登记-确认」）是一个动作，不算。助手不填、也不问；卡片上列出原文，用户按「提交申请」
  /// 就是确认，提交前由 [confirmAll] 选上。
  ///
  /// 两个以上选项的（「是否同意」有「是」「否」）照普通选项栏：用户说了才填，没说
  /// 就问。
  bool isConfirmation(HallFillField f) =>
      f.editable &&
      f.required &&
      const {FieldKind.radio, FieldKind.checkbox, FieldKind.select}.contains(f.field.kind) &&
      optionsOf(f).length == 1;

  /// 一个勾：只有一个选项、选项没有名字的复选。
  static bool isTick(HallFormField field) =>
      field.kind == FieldKind.checkbox && field.options.length == 1 && field.options.single.name.isEmpty;

  List<HallFillField> get confirmations => [for (final f in fields) if (isConfirmation(f)) f];

  /// 声明的原文：栏目名，加上那唯一的选项（选项多半才是承诺的全文）。
  String confirmationText(HallFillField f) {
    final option = optionsOf(f).single.name;
    return option == f.label || option.length <= 4 ? f.label : '${f.label}：$option';
  }

  /// 必填而空着的栏，声明与附件除外（附件见 [missingAttachments]）。
  List<HallFillField> get missing => [
        for (final f in fields)
          if (f.required && !isConfirmation(f) && !isAttachment(f) && textOf(f) == null) f,
      ];

  /// 必填而一行都没有的重复表。
  List<HallFillTable> get missingTables => [for (final t in tables) if (t.required && rowsOf(t).isEmpty) t];

  /// 由系统带出、不能改的栏（姓名、学号这类）。
  List<HallFillField> get prefilled => [
        for (final f in fields)
          if (!f.editable && f.field.kind == FieldKind.user && textOf(f) != null) f,
      ];

  /// 有值而没有人填过的可填栏：默认当前时刻的日期、预选的单选。
  bool isDefault(HallFillField f) => f.editable && !_touched.contains(f.id) && textOf(f) != null;

  /// 当前的选项：规则或数据源改过的优先。
  List<FieldOption> optionsOf(HallFillField f) => _draft.optionsOf(f.form, f.field.key) ?? f.field.options;

  List<String> takeNotes() {
    final out = [..._notes];
    _notes.clear();
    return out;
  }

  /// 按编号找一栏；给的不是编号时按栏目名找，名字要唯一。
  HallFillField fieldNamed(String name) {
    final all = fields;
    final byId = all.where((f) => f.id == name).firstOrNull;
    if (byId != null) return byId;
    final exact = all.where((f) => f.label == name).toList();
    final near = exact.isNotEmpty ? exact : all.where((f) => f.label.contains(name) || name.contains(f.label)).toList();
    return switch (near) {
      [final only] => only,
      [] => throw ToolArgumentError('表上没有「$name」这一栏。现在的栏目有：${[for (final f in all) '${f.id} ${f.label}'].join('、')}'),
      _ => throw ToolArgumentError('「$name」对得上不止一栏：${[for (final f in near) '${f.id} ${f.label}'].join('、')}。请按编号填'),
    };
  }

  /// 按编号或表名找一张重复表。
  HallFillTable tableNamed(String name) {
    final all = tables;
    final hit = all.where((t) => t.id == name).firstOrNull ?? switch (all.where((t) => t.label == name).toList()) {
          [final only] => only,
          _ => null,
        };
    if (hit == null) {
      throw ToolArgumentError(all.isEmpty
          ? '表上现在没有重复表'
          : '没有「$name」这张重复表。现在的重复表有：${[for (final t in all) '${t.id} ${t.label}'].join('、')}');
    }
    return hit;
  }

  /// 把模型或用户给的一个值写进 [f]：文字照写，选项按名字认，日期按 YYYY-MM-DD
  /// （带时刻的栏 YYYY-MM-DD HH:MM），人员按姓名或学号工号去搜。认不出时抛
  /// [ToolArgumentError]，说清该怎么给。
  Future<void> fill(HallFillField f, Object? raw) async {
    if (!f.editable) {
      throw ToolArgumentError(switch (f) {
        _ when _draft.readonly(f.form, f.field.key) => '「${f.label}」由系统填写，不能改。',
        _ when isAttachment(f) => '「${f.label}」是附件，要填用户发来的文件路径（/files/…）。',
        _ => '「${f.label}」要用户在 App 里选择或上传，助手填不了。',
      });
    }
    if (isConfirmation(f)) {
      throw ToolArgumentError('「${f.label}」是本人声明，用户按「提交申请」时确认，不用填。');
    }
    final value = await _valueFor(f, raw);
    _touched.add(f.id);
    await _draft.set(f.form, f.field.key, value);
    await _settle();
    notifyListeners();
  }

  /// 直接写一个控件取值（日期选择器、人员候选给的就是现成的值）。
  Future<void> setRaw(HallFillField f, Object? value) async {
    _touched.add(f.id);
    await _draft.set(f.form, f.field.key, value);
    await _settle();
    notifyListeners();
  }

  /// 选填的这一栏能不能清空。单个对象的单选、日期、人员在网页上也清不掉，不算。
  static bool clearable(HallFillField f) =>
      !f.required &&
      switch (f.field.kind) {
        FieldKind.text || FieldKind.multiline || FieldKind.number || FieldKind.user || FieldKind.checkbox => true,
        FieldKind.select => f.field.listValued,
        _ => false,
      };

  /// 清空一栏，见 [clearable]。
  Future<void> clear(HallFillField f) => setRaw(
      f,
      switch (f.field.kind) {
        FieldKind.checkbox || FieldKind.select => const <Object?>[],
        _ => '',
      });

  // ---- 卡片上逐行改重复表 ----
  //
  // 草稿按最少行数补出空行，所以「填了几行」不等于「有几行」：卡片上数人、算还差
  // 几人、决定能不能删，都按 [rowFilled] 数。增删改都直接写控件取值，不经模型那条
  // 由文字认值的路（[fillRows]），只有从「往次填写」带入的那一行按文字认。

  /// 一行里卡片上要填的列：可写，行号与附件以外。附件在卡片上另有文件位。
  List<HallFormField> rowColumns(HallFillTable t) => [
        for (final c in t.repeat.columns)
          if (t.writable(c) && c.key != t.repeat.numberColumn && c.kind != FieldKind.files) c,
      ];

  /// 这一行填了：要填的列有一格有值。
  bool rowFilled(HallFillTable t, Map<String, Object?> row) => rowColumns(t).any((c) => cellText(c, row) != null);

  /// 填了的行的下标。
  List<int> filledRows(HallFillTable t) => [
        for (final (i, r) in rowsOf(t).indexed)
          if (rowFilled(t, r)) i,
      ];

  /// 至少几行：表上写的最少行数；没写而必填的至少一行。
  int minRows(HallFillTable t) => t.repeat.minRows ?? (t.required ? 1 : 0);

  /// 还差几行才够最少行数。
  int rowsNeeded(HallFillTable t) => (minRows(t) - filledRows(t).length).clamp(0, minRows(t));

  /// 还能再加一行：能增删行，填了的行没到最多行数。
  bool canAddRow(HallFillTable t) =>
      t.growable && (t.repeat.maxRows == null || filledRows(t).length < t.repeat.maxRows!);

  /// 能删掉一行填了的：能增删行，删了以后不少于最少行数。
  bool canRemoveRow(HallFillTable t) => t.growable && t.repeat.canDelete && filledRows(t).length > minRows(t);

  /// 第 [index] 行的 [column] 显示着：规则按行改过的照改过的。
  bool rowStatusVisible(HallFillTable t, int index, HallFormField column) =>
      _draft.rowStatus(t.form, t.repeat.key, index, column.key)?.visible ?? true;

  /// 第 [index] 行的 [column] 必填：规则按行改过的照改过的。
  bool rowStatusRequired(HallFillTable t, int index, HallFormField column) =>
      _draft.rowStatus(t.form, t.repeat.key, index, column.key)?.required ?? column.access == FieldAccess.required;

  /// 第 [index] 行还空着的必填列（列名）。
  List<String> rowGaps(HallFillTable t, int index) {
    final row = rowsOf(t)[index];
    return [
      for (final c in rowColumns(t))
        if (rowStatusVisible(t, index, c) && rowStatusRequired(t, index, c) && cellText(c, row) == null) c.label ?? c.key,
    ];
  }

  /// 一行叫什么：第一个填了的要填列（多半是姓名）；都空着为 null。
  String? rowName(HallFillTable t, Map<String, Object?> row) =>
      [for (final c in rowColumns(t)) ?cellText(c, row)].firstOrNull;

  /// 把一列当成一栏，供按文字认值、搜人用。
  HallFillField cellField(HallFillTable t, HallFormField c) =>
      HallFillField(id: t.id, form: t.form, field: c, editable: true, required: c.access == FieldAccess.required);

  Future<void> _setRows(HallFillTable t, List<Map<String, Object?>> rows) async {
    _touched.add(t.id);
    await _draft.set(t.form, t.repeat.key, rows);
    await _settle();
    notifyListeners();
  }

  /// 要添一行时写在哪一行：第一个空行（按最少行数补出来的），没有就在末尾添一个空行。
  /// 返回那一行的下标。
  Future<int> openRow(HallFillTable t) async {
    if (!canAddRow(t)) throw StateError('「${t.label}」不能再添行');
    final rows = rowsOf(t);
    final blank = rows.indexWhere((r) => !rowFilled(t, r));
    if (blank >= 0) return blank;
    await _setRows(t, [for (final r in rows) {...r}, {...t.repeat.blankRow}]);
    return rows.length;
  }

  /// 第 [index] 行的 [column] 写成控件取值 [value]（选择器、人员候选给的就是现成的值）。
  Future<void> setCell(HallFillTable t, int index, HallFormField column, Object? value) async {
    final rows = [for (final r in rowsOf(t)) {...r}];
    rows[index][column.key] = value;
    await _setRows(t, rows);
  }

  /// 第 [index] 行的 [column] 按文字认值（选项名、日期、人名）。认不出时抛
  /// [ToolArgumentError]。
  Future<void> fillCell(HallFillTable t, int index, HallFormField column, Object? raw) async =>
      setCell(t, index, column, await _valueFor(cellField(t, column), raw, label: '「${column.label}」'));

  /// 用以前交过的一行填第 [index] 行：各列按文字认值，认不出的列空着、原因返回。
  /// 返回带入后这一行的样子（交给 [markRowFrom] 对：之后改过就不算沿用）。
  Future<({String key, List<String> problems})> takePastRow(HallFillTable t, int index, PastRow past) async {
    final rows = [for (final r in rowsOf(t)) {...r}];
    final row = {...t.repeat.blankRow, ...rows[index]};
    final problems = <String>[];
    for (final c in rowColumns(t)) {
      final text = past.cells[c.label ?? c.key];
      try {
        row[c.key] = text == null ? t.repeat.blankRow[c.key] : await _valueFor(cellField(t, c), text, label: '「${c.label}」');
      } on ToolArgumentError catch (e) {
        row[c.key] = t.repeat.blankRow[c.key];
        problems.add(e.message);
      }
    }
    rows[index] = row;
    await _setRows(t, rows);
    return (key: _rowKey(t, (c) => cellText(c, rowsOf(t)[index])), problems: problems);
  }

  /// [past] 这一行已经在表上了（[except] 那一行不算）：「往次填写」里不再列。
  bool hasRow(HallFillTable t, PastRow past, {int? except}) {
    final key = _rowKey(t, (c) => past.cells[c.label ?? c.key]);
    return [
      for (final (i, r) in rowsOf(t).indexed)
        if (i != except && _rowKey(t, (c) => cellText(c, r)) == key) i,
    ].isNotEmpty;
  }

  /// 第 [index] 行是从 [past] 带入的，而且还是带入时的样子（[key]）：记下来源。
  void markRowFrom(HallFillTable t, int index, PastRow past, String key) {
    if (_rowKey(t, (c) => cellText(c, rowsOf(t)[index])) == key) _reusedRows[(t.id, key)] = past.at;
  }

  /// 放弃改动：整表换回 [rows]（打开行面板前的样子）。
  Future<void> restoreRows(HallFillTable t, List<Map<String, Object?>> rows) => _setRows(t, rows);

  /// 删掉第 [index] 行。选过文件的行跟着行走（见 [_carryPicks]）。
  Future<void> removeRow(HallFillTable t, int index) async {
    if (!canRemoveRow(t)) throw StateError('「${t.label}」不能再删行');
    final before = rowsOf(t);
    final after = [for (final (i, r) in before.indexed) if (i != index) {...r}];
    _carryPicks(t, before, after);
    await _setRows(t, after);
  }

  /// 一行可写各列的样子，认「同一行」用：带进来的行与以前交过的行按它对。
  String _rowKey(HallFillTable t, String? Function(HallFormField column) cell) =>
      jsonEncode([for (final c in t.repeat.columns) if (t.writable(c)) cell(c)]);

  /// [t] 在以前各次交过的行（按表名对），一模一样的只留最近那次，新的在前。表改过版、
  /// 现在的可写列一列也对不上的行不算（带不进来）。
  List<PastRow> pastRows(HallFillTable t) {
    final seen = <String>{};
    return [
      for (final r in past)
        for (final cells in r.tables[t.label] ?? const <Map<String, String>>[])
          if (_nameOf(t, cells) != null && seen.add(_rowKey(t, (c) => cells[c.label ?? c.key])))
            PastRow(table: t.label, at: r.at, cells: cells),
    ];
  }

  /// 以前交过的一行叫什么：第一个填了的可写列（多半是姓名）。
  String pastRowName(HallFillTable t, PastRow p) => _nameOf(t, p.cells)!;

  /// 同上，给模型看的：跳过证件号这类列。
  String pastRowTold(HallFillTable t, PastRow p) => _nameOf(t, p.cells, private: false) ?? privateFilled;

  String? _nameOf(HallFillTable t, Map<String, String> cells, {bool private = true}) => [
        for (final c in t.repeat.columns)
          if (t.writable(c) && c.key != t.repeat.numberColumn && (private || !isPrivateField(c)))
            if (cells[c.label ?? c.key] case final String text) text,
      ].firstOrNull;

  /// 这一栏是哪次交过的表里带进来的；不是带进来的、带进来以后改过的为 null。
  DateTime? fieldFrom(HallFillField f) => switch (_reusedFields[f.id]) {
        (:final at, :final text) when textOf(f) == text => at,
        _ => null,
      };

  /// 这一栏此刻的值是用户在卡片上填的（之后没被改过）。
  bool fieldByUser(HallFillField f) => switch (textOf(f)) {
        final String text => _byUserFields[f.id] == text,
        null => false,
      };

  /// 记下用户在卡片上填了这一栏。
  void markFieldByUser(HallFillField f) {
    if (textOf(f) case final String text) _byUserFields[f.id] = text;
  }

  /// 这一行此刻的样子是用户在卡片上填的。
  bool rowByUser(HallFillTable t, Map<String, Object?> row) =>
      _byUserRows.contains((t.id, _rowKey(t, (c) => cellText(c, row))));

  /// 记下用户在卡片上填了第 [index] 行。从往次带入而没改过的照旧算沿用（[markRowFrom]）。
  void markRowByUser(HallFillTable t, int index) {
    final row = rowsOf(t)[index];
    if (rowFrom(t, row) == null) _byUserRows.add((t.id, _rowKey(t, (c) => cellText(c, row))));
  }

  /// 这一行是哪次交过的表里带进来的；不是带进来的、带进来以后改过的为 null。
  DateTime? rowFrom(HallFillTable t, Map<String, Object?> row) => _reusedRows[(t.id, _rowKey(t, (c) => cellText(c, row)))];

  /// 照以前交过的 [record] 填：还没人填过的栏，与还没人填过的能增删行的表（行数不到
  /// 最少行数的补空行）。填不上的（选项变了之类）按栏目返回原因，由调用方转告。
  Future<List<String>> reuse(HallRecord record) async {
    final problems = <String>[];
    // 按记下的先后逐栏找现在的栏：前面的值会让规则显示出后面的栏（选了「否」才有代办人）。
    for (final MapEntry(key: label, value: text) in record.fields.entries) {
      final f = fields.where((f) => f.label == label).firstOrNull;
      if (f == null || !f.editable || isConfirmation(f) || isAttachment(f) || _touched.contains(f.id)) continue;
      try {
        await fill(f, text);
        if (textOf(f) case final String now) _reusedFields[f.id] = (at: record.at, text: now);
      } on ToolArgumentError catch (e) {
        problems.add('${f.label}：${e.message}');
      }
    }
    for (final t in tables) {
      final rows = record.tables[t.label];
      if (!t.growable || !t.editable || rows == null || _touched.contains(t.id)) continue;
      final past = [for (final cells in rows) PastRow(table: t.label, at: record.at, cells: cells)];
      try {
        await fillRows(t, [
          for (final p in past) p.cells,
          for (var i = past.length; i < (t.repeat.minRows ?? 0); i++) const <String, Object?>{},
        ], past: {for (final (i, p) in past.indexed) i: p});
      } on ToolArgumentError catch (e) {
        problems.add('${t.label}：${e.message}');
      }
    }
    return problems;
  }

  /// 填重复表。能增删行的表，[raw] 是各行（列名 → 值），整表换成这些行；行由系统
  /// 带出的表，每项要带「行」（第几行，从 1 起），只改给出的列。[past] 是其中从以前
  /// 交过的表带进来的行（第几项，从 0 起 → 那一行），记下来源。
  Future<void> fillRows(HallFillTable t, Object? raw, {Map<int, PastRow> past = const {}}) async {
    if (!t.editable) throw ToolArgumentError('「${t.label}」由系统填写，不能改。');
    if (raw is! List || raw.any((r) => r is! Map)) {
      throw ToolArgumentError('「${t.label}」的值应是各行的数组，每行是「列名 → 值」的对象');
    }
    final columns = t.repeat.columns;
    HallFormField column(String name) {
      final exact = columns.where((c) => (c.label ?? c.key) == name).toList();
      final near = exact.isNotEmpty ? exact : columns.where((c) => (c.label ?? c.key).contains(name)).toList();
      if (near.length != 1) {
        throw ToolArgumentError('「${t.label}」没有「$name」这一列。各列是：${[for (final c in columns) c.label ?? c.key].join('、')}');
      }
      return near.single;
    }

    Future<Map<String, Object?>> cells(Map<String, Object?> row, Map item, int index) async {
      for (final MapEntry(:key, :value) in item.entries) {
        if (key == '行') continue;
        final c = column('$key'.trim());
        if (c.kind == FieldKind.files) {
          throw ToolArgumentError('「${t.label}」的「${c.label}」是附件，填好各行以后，在 fields 中按 attachments 里的 id 填写。');
        }
        if (!t.writable(c)) throw ToolArgumentError('「${t.label}」的「${c.label}」由系统填写，不能改。');
        final cell = HallFillField(id: t.id, form: t.form, field: c, editable: true, required: c.access == FieldAccess.required);
        row[c.key] = value == null || (value is String && value.trim().isEmpty) ? row[c.key] : await _valueFor(cell, value, label: '第 ${index + 1} 行的「${c.label}」');
      }
      return row;
    }

    final List<Map<String, Object?>> rows;
    if (t.growable) {
      if (t.repeat.maxRows case final int max when raw.length > max) {
        throw ToolArgumentError('「${t.label}」最多 $max 行');
      }
      if (t.repeat.minRows case final int min when raw.length < min) {
        throw ToolArgumentError('「${t.label}」至少 $min 行');
      }
      rows = [
        for (final (i, item) in raw.indexed) await cells({...t.repeat.blankRow}, item as Map, i),
      ];
    } else {
      rows = [for (final r in rowsOf(t)) {...r}];
      for (final item in raw.cast<Map>()) {
        final at = switch (item['行']) {
          final int n => n,
          final String s => int.tryParse(s.trim()),
          _ => null,
        };
        if (at == null || at < 1 || at > rows.length) {
          throw ToolArgumentError('「${t.label}」的行由系统带出，共 ${rows.length} 行，每项要用「行」写明改第几行（从 1 起）');
        }
        rows[at - 1] = await cells(rows[at - 1], item, at - 1);
      }
    }
    if (t.growable) _carryPicks(t, rowsOf(t), rows);
    _touched.add(t.id);
    await _draft.set(t.form, t.repeat.key, rows);
    await _settle();
    // 按规则算过以后的样子记：之后拿现在的行来对。
    final now = rowsOf(t);
    for (final MapEntry(key: i, value: p) in past.entries) {
      _reusedRows[(t.id, _rowKey(t, (c) => cellText(c, now[i])))] = p.at;
    }
    notifyListeners();
  }

  /// 整表替换以后，让选过的文件跟着行走：新的一行与某个旧行（附件列、行号列以外）
  /// 完全一样，就带过去；对不上的（这一行改过、删了，或有两行一模一样）丢掉，记进
  /// [_droppedPicks]。宁可让用户重选，也不能把一个人的材料挂到另一个人那一行。
  void _carryPicks(HallFillTable t, List<Map<String, Object?>> before, List<Map<String, Object?>> after) {
    final prefix = '${t.id}.';
    final old = {
      for (final e in _picks.entries)
        if (e.key.startsWith(prefix) && e.value.isNotEmpty) e.key: e.value,
    };
    _picks.removeWhere((key, _) => key.startsWith(prefix));
    String signature(Map<String, Object?> row) => jsonEncode([
          for (final c in t.repeat.columns)
            if (c.kind != FieldKind.files && c.key != t.repeat.numberColumn) row[c.key],
        ]);
    final was = [for (final r in before) signature(r)];
    final now = [for (final r in after) signature(r)];
    for (final MapEntry(:key, :value) in old.entries) {
      final [row, column] = key.substring(prefix.length).split('.');
      final from = int.parse(row) - 1;
      final to = [for (final (i, s) in now.indexed) if (s == was[from]) i];
      if (to.length == 1 && was.where((s) => s == was[from]).length == 1) {
        _picks['${t.id}.${to.single + 1}.$column'] = value;
      } else {
        final c = t.repeat.columns.firstWhere((c) => c.key == column);
        _droppedPicks.add('${t.label}第 $row 行的${c.label ?? c.key}');
      }
    }
  }

  /// 选上全部声明。只由卡片在用户按「提交申请」时调用：卡片上已列出它们的原文。
  Future<void> confirmAll() async {
    for (final f in confirmations) {
      if (textOf(f) != null) continue;
      final o = optionsOf(f).single;
      final picked = {'name': o.name, 'value': o.value};
      await _draft.set(f.form, f.field.key, switch (f.field.kind) {
        FieldKind.radio => picked,
        FieldKind.select when !f.field.listValued => picked,
        _ => [picked],
      });
    }
    await _settle();
    notifyListeners();
  }

  Future<List<Map<String, dynamic>>> searchPeople(HallFillField f, String keyword) =>
      _data.hallSearchPeople(launch, f.form, f.field.key, keyword);

  Future<Object?> _valueFor(HallFillField f, Object? given, {String? label}) async {
    final field = f.field;
    final name = label ?? '「${f.label}」';
    final raw = _unmask(field, name, given);
    List<String> texts() => switch (raw) {
          final String s => [s.trim()],
          final List l when l.every((e) => e is String) => [for (final e in l) (e as String).trim()],
          final num n => ['$n'],
          _ => throw ToolArgumentError('$name的值应是文字，或文字的数组'),
        };
    String one() => switch (texts()) {
          [final only] when only.isNotEmpty => only,
          _ => throw ToolArgumentError('$name只能填一个值'),
        };
    // 只有一个没有名字的选项的复选是一个勾（「课程信息勾选」）：给 true／false。
    if (isTick(field)) {
      final o = field.options.single;
      return switch (raw) {
        true || '是' || '勾选' || 'true' => [{'name': o.name, 'value': o.value}],
        false || '否' || '不勾选' || 'false' => <Object?>[],
        _ => throw ToolArgumentError('$name是一个勾，给 true 或 false'),
      };
    }
    switch (field.kind) {
      case FieldKind.text || FieldKind.multiline || FieldKind.user:
        return one();
      case FieldKind.number:
        final text = one();
        if (num.tryParse(text) == null) {
          // 沿用上次时，这个值模型没见过：证件号这类不能从报错里漏出去。
          throw ToolArgumentError('$name要填数字${isPrivateField(field) ? '' : '，收到的是「$text」'}');
        }
        return text;
      case FieldKind.radio || FieldKind.select || FieldKind.checkbox:
        final options = optionsOf(f);
        Map<String, String> pick(String given) {
          final exact = options.where((o) => o.name == given).toList();
          final near = exact.isNotEmpty ? exact : options.where((o) => o.name.contains(given)).toList();
          if (near.length != 1) {
            throw ToolArgumentError('$name的选项是：${[for (final o in options) o.name].join('、')}，'
                '「$given」${near.isEmpty ? '不在其中' : '对得上不止一个'}');
          }
          return {'name': near.single.name, 'value': near.single.value};
        }
        final names = texts();
        final many = field.kind == FieldKind.checkbox || field.multiple;
        if (!many && names.length != 1) throw ToolArgumentError('$name只能选一项');
        if (field.maxPicks case final int max when names.length > max) {
          throw ToolArgumentError('$name最多选 $max 项');
        }
        final picked = [for (final n in names) pick(n)];
        return switch (field.kind) {
          FieldKind.radio => picked.single,
          FieldKind.select when !field.listValued => picked.single,
          _ => picked,
        };
      case FieldKind.date:
        return _date(f, one(), name).toUtc().toIso8601String();
      case FieldKind.person:
        return _person(f, one(), name);
      case FieldKind.region:
        return matchRegion(field, await _data.hallRegions(), one(), name);
      case FieldKind.country:
        final picked = [for (final n in texts()) matchCountry(field, await _data.hallCountries(), n, name)];
        if (!field.country!.multiple && picked.length != 1) throw ToolArgumentError('$name只能填一个国家或地区');
        // 照网页 `setSelectData`：按国家列表的顺序存，重复的只留一个。
        final ids = {for (final r in picked) '${r['id']}'};
        return [for (final r in await _data.hallCountries()) if (ids.contains('${r['id']}')) r];
      case FieldKind.serial ||
            FieldKind.quote ||
            FieldKind.count ||
            FieldKind.images ||
            FieldKind.files:
        throw StateError('${field.kind} 不在 assistantFillable 里，不该走到这里');
    }
  }

  DateTime _date(HallFillField f, String text, String name) {
    final pick = f.field.date ?? const DatePick(mode: DateMode.datetime);
    final (pattern, example) = switch (pick.mode) {
      DateMode.date => (RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$'), '2026-12-01'),
      DateMode.datetime => (RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})[ T](\d{1,2}):(\d{2})$'), '2026-12-01 14:30'),
      DateMode.month => (RegExp(r'^(\d{4})-(\d{1,2})$'), '2026-12'),
      DateMode.year => (RegExp(r'^(\d{4})$'), '2026'),
    };
    final m = pattern.firstMatch(text);
    if (m == null) throw ToolArgumentError('$name应写成 $example 这样，收到的是「$text」');
    int at(int i) => i <= m.groupCount ? int.parse(m[i]!) : (i <= 3 ? 1 : 0);
    final value = DateTime(at(1), at(2), at(3), at(4), at(5));
    final (first, last) = _range(pick);
    if ((first != null && value.isBefore(first)) || (last != null && !value.isBefore(last))) {
      throw ToolArgumentError('$name不在可选范围里');
    }
    return value;
  }

  /// 可选范围照填写页（网页 disableTypeFn）：相对的以今天零点为准，[last] 不含。
  /// 联动里的结束时间由规则管，这里不限。
  static (DateTime?, DateTime?) _range(DatePick pick) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTime? first, last;
    if (!(pick.isEnd && pick.bindKey != null)) {
      if (pick.beforeDays case final int days) first = today.subtract(Duration(days: days));
      if (pick.laterDays case final int days) last = today.add(Duration(days: days + 1));
      if (pick.from case final DateTime from) first = DateTime(from.year, from.month, from.day);
      if (pick.to case final DateTime to) last = DateTime(to.year, to.month, to.day + 1);
    }
    return (first, last);
  }

  /// 人员搜索栏：按姓名或学号工号搜，正好一人才填；不止一人时把候选列出来，请用户说
  /// 是哪一位（给学号工号）。
  Future<Map<String, Object?>> _person(HallFillField f, String keyword, String name) async {
    final byNumber = f.field.person!.fields.every((s) => s == 'number');
    // 只能按工号搜的栏，给了名字也搜不到：不去搜，直接要工号。
    if (byNumber && !RegExp(r'^[0-9A-Za-z]+$').hasMatch(keyword)) {
      throw ToolArgumentError('$name只能按工号或学号搜，「$keyword」不是工号。请直接问用户要这位老师的工号。');
    }
    final rows = await _data.hallSearchPeople(launch, f.form, f.field.key, keyword);
    final exact = [for (final r in rows) if ('${r['name']}' == keyword || '${r['number']}' == keyword) r];
    final hits = exact.isNotEmpty ? exact : rows;
    if (hits.length == 1) return personValue(f.field.person!, hits.single);
    if (hits.isEmpty) {
      throw ToolArgumentError(byNumber
          ? '$name只能按工号或学号搜，「$keyword」搜不到人。请向用户要工号或学号。'
          : '$name里搜不到「$keyword」。请向用户确认姓名或学号工号。');
    }
    final shown = hits.take(8).toList();
    throw ToolArgumentError('$name里「$keyword」对得上 ${hits.length} 人。用 ask_user 问用户是哪一位，'
        '选项照下面这几行原样写；用户选了以后，用括号里的学号工号再填这一栏：'
        '${[for (final r in shown) '${r['name']}（${[r['college'], r['number']].where((v) => '${v ?? ''}'.isNotEmpty).join('，')}）'].join('、')}'
        '${hits.length > shown.length ? '。另有 ${hits.length - shown.length} 人没列出，都不是时请用户给学号工号' : ''}。');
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
          '请在回答里用 <open refs="m_…"/> 把事项交给用户。');
    }
  }

  /// 显示着的必填栏里有助手填不了的（附件之类），或者能增删行的重复表里有这样的
  /// 必填列，整件交给填写页。
  void _checkOutOfReach() {
    final out = _unreachable();
    if (out.isNotEmpty) {
      throw ToolUnavailable('这个事项要在填写页里上传或选择「${out.join('、')}」，助手代填不了。'
          '请在回答里用 <open refs="m_…"/> 把事项交给用户。');
    }
  }

  /// 此刻 App 里填不了：规则显示出认不出的控件，或有填不了的必填栏。卡片上转网页。
  bool get needsWeb => _draft.violations.isNotEmpty || _unreachable().isNotEmpty;

  /// 网页上填这件事项的地址：从预约转来的带上同一个预约号，网页凭它取回资源与时段。
  Uri get webEntry => switch (reserveId) {
        final int id => launch.entry.replace(queryParameters: {...launch.entry.queryParameters, 'reserve_id': '$id'}),
        null => launch.entry,
      };

  List<String> _unreachable() => [
      for (final f in fields)
        if (f.required && !assistantFillable.contains(f.field.kind) && !isAttachment(f) && textOf(f) == null) f.label,
      for (final t in tables)
        if (t.growable)
          for (final c in t.repeat.columns)
            if (c.access == FieldAccess.required && !assistantFillable.contains(c.kind) && c.kind != FieldKind.files)
              '${t.label}的${c.label}',
      ];

  /// 填完以后再查一遍：模型填的值可能让规则显示出新的必填栏。
  void checkReach() => _checkOutOfReach();

  /// 各单选、单选下拉的每个选项选上以后会多显示哪些栏：栏编号 → 选项名 → 多出的
  /// 栏目名（必填的带「（必填）」）。从刚打开的表起算，每试一个选项另起一份草稿，
  /// 不动这一份。不取数据源，所以靠数据源带出的栏看不到。
  Future<Map<String, Map<String, List<String>>>> reveals() async {
    final base = {for (final f in fields) (f.form.id, f.field.key)};
    final baseTables = {for (final t in tables) (t.form.id, t.repeat.key)};
    final out = <String, Map<String, List<String>>>{};
    var tried = 0;
    for (final f in fields) {
      final kind = f.field.kind;
      if (!f.editable || isConfirmation(f)) continue;
      if (kind != FieldKind.radio && !(kind == FieldKind.select && !f.field.multiple)) continue;
      final options = optionsOf(f);
      if (options.length < 2 || options.length > 6) continue;
      for (final o in options) {
        if (tried++ >= 24) return out;
        final probe = await _data.hallDraft(launch);
        try {
          final picked = {'name': o.name, 'value': o.value};
          await probe.set(f.form, f.field.key, kind == FieldKind.radio || !f.field.listValued ? picked : [picked]);
          final shown = [
            for (final form in probe.forms)
              for (final b in form.blocks)
                if (b is HallFormField && probe.visible(form, b.key) && !base.contains((form.id, b.key)))
                  '${b.label ?? b.key}${probe.required(form, b.key) ? '（必填）' : ''}'
                else if (b is FormRepeat && probe.visible(form, b.key) && !baseTables.contains((form.id, b.key)))
                  '${b.label ?? b.key}（重复表）',
          ];
          if (shown.isNotEmpty) (out[f.id] ??= {})[o.name] = shown;
        } finally {
          probe.dispose();
        }
      }
    }
    return out;
  }

  /// 提交前的检查（必填、验证规则、字数），话由调用方给。
  ///
  /// 选了文件的附件栏在草稿里还是空的（按提交时才上传、才挂上），它们的「必填
  /// 未填」不算。
  Future<List<DraftProblem>> problems({
    required String Function(String label) missing,
    required String Function(int row, String label) missingInRow,
    required String Function(String label, int count) tooShort,
    required String Function(String label, int count) tooLong,
  }) async {
    final found =
        await _draft.problems(missing: missing, missingInRow: missingInRow, tooShort: tooShort, tooLong: tooLong);
    final picked = {
      for (final a in attachments)
        if (filesOf(a).isNotEmpty)
          switch (a.table) {
            null => (a.form.id, a.field.key, null, null),
            final t => (a.form.id, t.repeat.key, a.row, a.field.key),
          },
    };
    return [
      for (final p in found)
        if (!(p.missing && picked.contains((p.formId, p.key, p.row, p.column)))) p,
    ];
  }

  /// 提交。卡片上的按钮按下时 [pressed] 为真：做成后经 [onActed] 记进过程、告诉模型；
  /// 授权关放行、由 hall_submit 直接提交时为假，结果由那次调用交给模型。
  ///
  /// 提交前先记下「我的申请」里已有的那些：提交接口不回流程号，提交后多出来的那一条
  /// 才是这一份。记不下（取不到列表）就不提交，把错误交给界面：用户再按一次即可。
  Future<void> submit({bool pressed = true}) async {
    if (state != HallFillState.filling) return;
    if (!lastStep) throw StateError('${matter.name} 还在第 ${launch.step + 1} 步，不能提交');
    state = HallFillState.submitting;
    notifyListeners();
    final Set<int> before;
    try {
      await _checkProgress();
      before = {for (final a in await _data.hallApplications()) a.instId};
      final payload = await _draft.payload();
      await _attach(payload);
      final outcome = await _data.hallSubmit(launch, payload);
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
      if (added.length == 1) {
        application = added.single;
        number = '${added.single.instId}';
      }
    } on Object {
      number = null;
    }
    state = HallFillState.submitted;
    _remember();
    release();
    notifyListeners();
    // 提交时卡片上列着须知与声明，按下即确认：记下来，下次同一份原文不再单独确认。
    // 也记下这个事项提交过：之后同一事项不必先给预览卡。已经交上去了，这两笔记不下也
    // 不能说提交失败：不等它们，出错交给 Zone 的错误处理报出来。
    if (declarationItems.isNotEmpty) unawaited(_auth.declare(declarationRecord));
    declared = true;
    unawaited(_auth.markSubmitted(matter.id));
    final confirm = pending;
    pending = null;
    confirm?.confirmed();
    if (!pressed) return;
    onActed?.call(CardActed(
      kind: CardActionKind.submitApplication,
      modelNote: '用户在卡片上按了「提交申请」，「${matter.name}」已提交${number == null ? '' : '，申请号 $number'}，'
          '等待${matter.departments.isEmpty ? '' : matter.departments.join('、')}审核。',
    ));
  }

  /// 记下刚交上去的这份（释放草稿之前，照草稿当场记）。已经交上去了，记不下不能说
  /// 提交失败：不等它，出错（连同记的时候抛的）交给 Zone 的错误处理报出来。
  void _remember() =>
      unawaited(Future.sync(() => _history.record(recordOf(_draft, matter: matter.id, at: DateTime.now()))));

  /// 交上当前这一步（只有选项的一步，见 [_checkChoiceStep]），换成下一步的表。
  ///
  /// 这一步还有必填没填、规则不过时抛 [ToolArgumentError]，不交。交之前先重取一次
  /// 进度（只读），与这一份对不上就不交（见 [_checkProgress]）：推进与正式提交是同
  /// 一个接口，不能拿过期的步骤去交。
  Future<HallAdvance> advance() async {
    if (state != HallFillState.filling) throw StateError('申请已在提交或已提交');
    if (lastStep) throw const ToolArgumentError('已经是最后一步，没有下一步了。');
    _checkChoiceStep();
    final problems = await this.problems(
      missing: (label) => '「$label」还没选',
      missingInRow: (row, label) => '第 $row 行的「$label」还空着',
      tooShort: (label, count) => '「$label」至少 $count 个字',
      tooLong: (label, count) => '「$label」至多 $count 个字',
    );
    final blocking = [for (final p in problems) if (p.blocking && p.message.isNotEmpty) p.message];
    if (blocking.isNotEmpty) throw ToolArgumentError('「$stepName」还不能交：${blocking.join('；')}');
    _stepping = true;
    notifyListeners();
    try {
      await _checkProgress();
      final record = HallFillStep(name: stepName!, choices: [
        for (final f in fields)
          if (f.editable)
            if (textOf(f) case final String value) (label: f.label, value: value, private: isPrivateField(f.field)),
      ]);
      final outcome = await _data.hallSubmit(launch, await _draft.payload());
      if (outcome == HallSubmitOutcome.done) {
        state = HallFillState.submitted;
        _remember();
        release();
        return HallAdvance.submitted;
      }
      final next = await _data.hallLaunch(matter, reserveId: reserveId);
      if (next.step != launch.step + 1) {
        throw StateError('${matter.name} 交了第 ${launch.step + 1} 步，服务端却在第 ${next.step + 1} 步');
      }
      previous.add(record);
      try {
        await _enter(next);
      } on ToolUnavailable catch (e) {
        throw ToolUnavailable('「${record.name}」已交上（${[for (final MapEntry(:key, :value) in record.told.entries) '$key：$value'].join('；')}），'
            '服务端已到「${next.stepNames[next.step]}」这一步，但这一步助手代填不了：${e.message}');
      }
      return HallAdvance.advanced;
    } finally {
      _stepping = false;
      notifyListeners();
    }
  }

  /// 退回上一步重选：照网页「上一步」，先带 `stop_rev` 把这一步存一下（不检查、
  /// 不发起），再取上一步（`prev=1`）。服务端记着上一步选过的，取回来就是预填。
  Future<void> back() async {
    if (state != HallFillState.filling) throw StateError('申请已在提交或已提交');
    if (!stepped || launch.step == 0) throw const ToolArgumentError('已经在第一步，没有上一步。');
    _stepping = true;
    notifyListeners();
    try {
      await _checkProgress();
      final outcome = await _data.hallSubmit(launch, await _draft.payload(), back: true);
      if (outcome == HallSubmitOutcome.done) {
        throw StateError('${matter.name} 退回上一步时服务端说已办完');
      }
      final prev = await _data.hallLaunch(matter, back: true, reserveId: reserveId);
      if (prev.step != launch.step - 1) {
        throw StateError('${matter.name} 从第 ${launch.step + 1} 步退回，服务端却在第 ${prev.step + 1} 步');
      }
      if (previous.isNotEmpty) previous.removeLast();
      await _enter(prev);
    } finally {
      _stepping = false;
      notifyListeners();
    }
  }

  /// 服务端记的进度（只读重取 start-data）与这一份一样：同一步、同几张表。分步骤
  /// 的进度存在服务端、跨对话也跨填写页，别处动过就对不上。对不上时这一份作废
  /// （[stale]），抛 [ToolUnavailable] 让模型重新调 hall_fill。
  Future<void> _checkProgress() async {
    if (!stepped) return;
    final now = await _data.hallLaunch(matter, reserveId: reserveId);
    List<int> ids(HallLaunch l) => [for (final f in l.forms) (f.form as HallForm).id];
    if (now.step != launch.step || ids(now).join(',') != ids(launch).join(',')) {
      stale = true;
      throw ToolUnavailable('「${matter.name}」的填写进度在别处变过（服务端现在在「${now.stepNames[now.step]}」这一步），'
          '这份已作废。请重新调用 hall_fill（只给 matter）取现在这一步的表。');
    }
  }

  /// 换成另一步的表：新草稿，编号以外的状态（填过的、选的文件、已交给模型的表）
  /// 都从头来，模型下次拿到的是整张新表。
  ///
  /// 新的一步办不了（[ToolUnavailable]）时这一份作废：服务端已在新的一步，填写页
  /// 打开就是那一步。
  Future<void> _enter(HallLaunch next) async {
    final picked = [for (final a in attachments) if (filesOf(a).isNotEmpty) attachmentLabel(a)];
    try {
      _checkForms(next);
    } on ToolUnavailable {
      stale = true;
      rethrow;
    }
    final draft = await _data.hallDraft(next);
    final old = _draft;
    _draft = draft;
    _launch = next;
    old.dispose();
    _droppedPicks.addAll(picked);
    _picks.clear();
    _touched.clear();
    _reusedFields.clear();
    _reusedRows.clear();
    _byUserFields.clear();
    _byUserRows.clear();
    listed = false;
    try {
      await _ready();
    } on ToolUnavailable {
      stale = true;
      rethrow;
    }
  }

  /// 把选的文件传上去，挂到提交数据里：附件栏的值是 `{name, url, id}` 的数组，
  /// 重复表的挂在那一行的那一格。传过的不重传。
  ///
  /// 挂在提交数据上而不写回草稿：表上没有规则读附件的值（语料里显隐、转化只把
  /// 附件栏当作目标），写回草稿只会多跑一遍规则。
  Future<void> _attach(Map<int, Map<String, Object?>> payload) async {
    for (final a in attachments) {
      final files = _picks[a.id];
      if (files == null || files.isEmpty) continue;
      for (final f in files) {
        f.uploaded ??= await _data.hallUploadAttachment(f.path, f.name);
      }
      final values = [for (final f in files) f.uploaded!];
      final form = payload[a.form.id] ?? (throw StateError('提交数据里没有表 ${a.form.id}'));
      switch (a.table) {
        case null:
          if (!form.containsKey(a.field.key)) throw StateError('${a.field.key} 提交时不带（issave 为假），附件挂不上');
          if (_hasFiles(form[a.field.key])) throw StateError('${a.field.key} 在草稿里已有附件');
          form[a.field.key] = values;
        case final t:
          final rows = form[t.repeat.key];
          if (rows is! List || a.row! >= rows.length) {
            throw StateError('提交数据里 ${t.repeat.key} 没有第 ${a.row! + 1} 行');
          }
          final row = {...(rows[a.row!] as Map).cast<String, Object?>()};
          if (_hasFiles(row[a.field.key])) throw StateError('${t.repeat.key} 第 ${a.row! + 1} 行的 ${a.field.key} 已有附件');
          row[a.field.key] = values;
          form[t.repeat.key] = [...rows]..[a.row!] = row;
      }
    }
  }

  static bool _hasFiles(Object? value) => switch (value) {
        null || '' => false,
        final List l => l.isNotEmpty,
        _ => throw StateError('附件栏的值是 ${value.runtimeType}'),
      };
}

/// 一段对话里的各份申请。换新对话时全部释放（引擎跑在后台 isolate）。
class HallFillings {
  final _all = <HallFilling>[];

  /// 这个事项还没提交的那一份。提交了的不再接着填：再填同一个事项就重新起一份。
  HallFilling? open(int matterId) =>
      _all.where((f) => f.matter.id == matterId && f.state.index <= HallFillState.submitting.index && !f.stale).lastOrNull;

  void add(HallFilling filling) => _all.add(filling);

  void dispose() {
    for (final f in _all) {
      f.dispose();
    }
    _all.clear();
  }
}


/// 去掉行政区划的通名后缀，用来比「北京」与「北京市」、「海淀」与「海淀区」。
String _bare(String s) => s.replaceAll(RegExp(r'(特别行政区|维吾尔自治区|壮族自治区|回族自治区|自治区|自治州|地区|省|市|区|县|盟|旗)$'), '');

/// 按字典认出一段地区文字，换成地区栏的值（见 [regionValue]）。
///
/// 认两种写法：用「/」分开的「省/市/区县/详细地址」，或连写的「北京市海淀区中关村大街
/// 59 号」（逐级从开头认）。每一级先比全名，再比去掉「省」「市」「区」这类后缀的
/// 名字。栏目只要到某一级的，多给的下级与详细地址不要；要选全而没给到那一级，或
/// 要详细地址而没给，报给模型。
Map<String, Object?> matchRegion(HallFormField field, List<RegionNode> dictionary, String text, String name) {
  final pick = field.region!;
  final segments = text.contains('/') ? text.split('/').map((s) => s.trim()).where((s) => s.isNotEmpty).toList() : null;
  var rest = segments == null ? text.replaceAll(RegExp(r'\s+'), '') : '';
  final chosen = <RegionNode>[];
  var options = [for (final p in dictionary) if (!pick.hidden.contains(p.value)) p];
  var details = '';
  for (var level = 1; level <= 3 && level <= pick.levels && options.isNotEmpty; level++) {
    RegionNode? hit;
    if (segments != null) {
      if (segments.isEmpty) break;
      final given = segments.first;
      final exact = options.where((o) => o.label == given || _bare(o.label) == _bare(given)).toList();
      if (exact.length > 1) throw ToolArgumentError('$name的「$given」对得上不止一处');
      hit = exact.singleOrNull;
      if (hit != null) segments.removeAt(0);
    } else {
      final starts = options.where((o) => rest.startsWith(o.label)).toList();
      final loose = starts.isNotEmpty
          ? starts
          : options.where((o) => _bare(o.label).isNotEmpty && rest.startsWith(_bare(o.label))).toList();
      if (loose.length > 1) throw ToolArgumentError('$name的「$rest」开头对得上不止一处');
      hit = loose.singleOrNull;
      if (hit != null) rest = rest.substring(rest.startsWith(hit.label) ? hit.label.length : _bare(hit.label).length);
    }
    if (hit == null) {
      if (level == 1) {
        throw ToolArgumentError('$name认不出「$text」里的省份。写成「省/市/区县」，如「北京市/海淀区」或「河北省/石家庄市/长安区」');
      }
      break;
    }
    chosen.add(hit);
    options = hit.children;
  }
  if (chosen.isEmpty) throw StateError('地区字典是空的');
  if (pick.levels >= 4) details = segments == null ? rest : segments.join('');
  final deepest = chosen.length;
  final reachable = deepest < 3 && deepest < pick.levels && chosen.last.children.isNotEmpty;
  if (pick.requireFull && reachable) {
    final path = chosen.map((n) => n.label).join('/');
    throw ToolArgumentError('$name要写全，「$path」下面还要再写一级（如「$path/${chosen.last.children.first.label}」），问用户具体是哪里');
  }
  if (pick.requireFull && pick.levels >= 4 && details.isEmpty) {
    throw ToolArgumentError('$name还要详细地址（街道门牌），问用户');
  }
  return regionValue(
    field.initial,
    province: chosen.elementAtOrNull(0),
    city: chosen.elementAtOrNull(1),
    area: chosen.elementAtOrNull(2),
    details: details,
  );
}

/// 按国家列表认出一个国家或地区：先比全名，再比包含；隐藏的不算。
Map<String, dynamic> matchCountry(HallFormField field, List<Map<String, dynamic>> countries, String text, String name) {
  final hidden = field.country!.hidden;
  final shown = [for (final c in countries) if (!hidden.contains(int.tryParse('${c['id']}'))) c];
  final exact = shown.where((c) => '${c['name']}'.trim() == text).toList();
  final near = exact.isNotEmpty ? exact : shown.where((c) => '${c['name']}'.contains(text)).toList();
  if (near.length == 1) return near.single;
  if (near.isEmpty) throw ToolArgumentError('$name里没有「$text」，请写国家或地区的中文全称');
  throw ToolArgumentError('$name里「$text」对得上 ${near.length} 个：${[for (final c in near.take(8)) c['name']].join('、')}，请写全称');
}

enum DeclarationState { pending, confirming, confirmed }

/// 一个事项的须知与本人声明，放在对话里的确认卡上等用户按「确认」。不挡着助手接着填
/// 表，只有提交要等它确认完。确认后按事项与原文摘要记在本机，原文不变就不再问。
class HallDeclaration extends CardAction {
  HallDeclaration({required this.filling, required this._auth})
      : items = filling.declarationItems,
        record = filling.declarationRecord;

  final HallFilling filling;
  final AuthStore _auth;

  /// 放卡片时的原文。之后表上又出现条件须知的，另放一张。
  final List<({String title, String content})> items;
  final DeclarationRecord record;

  DeclarationState state = DeclarationState.pending;

  @override
  bool get busy => state == DeclarationState.confirming;

  Future<void> confirm() async {
    if (state != DeclarationState.pending) return;
    state = DeclarationState.confirming;
    notifyListeners();
    try {
      await _auth.declare(record);
    } on Object {
      state = DeclarationState.pending;
      notifyListeners();
      rethrow;
    }
    state = DeclarationState.confirmed;
    if (filling.declarationDigest == record.digest) filling.declared = true;
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.declare,
      modelNote: '用户在卡片上确认了「${filling.matter.name}」的须知与本人声明（${items.length} 条）。',
    ));
  }
}
