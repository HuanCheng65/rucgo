/// 助手代填的报修单：表单中心 easyform3 上的三张报修表（见 `systems/repair`），并进办事
/// 流程：hall_search 找得到，hall_fill 填，hall_submit 交，hall_status 查进度。
///
/// 报修表与办事大厅的表是两套：栏目少、没有规则引擎，值按提交键存字符串。照片栏填用户
/// 在对话里发来的照片，用户也可以在卡片上添加；都在提交时才上传。
library;

import 'dart:io';

import '../systems/repair/repair.dart';
import 'actions.dart';
import 'assistant_data.dart';
import 'authorization.dart';
import 'tool.dart';

/// 短编号 `m_` 指的一张报修表。与办事大厅事项分开存（键带 `repair:`），表号不会撞上
/// 事项号。
class RepairMatterRef {
  const RepairMatterRef(this.form);

  final RepairForm form;

  RepairKind get kind => form.kind;
}

enum RepairFillState { filling, submitting, submitted }

/// 照片栏里的一张。[sent] 是用户在对话里发来的那个文件的路径，在卡片上选的为空。
class RepairPick {
  RepairPick({required this.path, required this.name, this.sent});

  final String path;
  final String name;
  final String? sent;

  /// 传过以后学校存下的文件名；提交没成再按一次时不重传。
  String? stored;
}

/// 一张正在填的报修单。
class RepairFilling extends CardAction {
  RepairFilling._(this.form, this.identity, this._data)
      : values = RepairValues(text: {
          for (final f in form.contacts)
            if ((identity.contacts[f.name] ?? '').isNotEmpty) f.name: identity.contacts[f.name]!,
        });

  /// 起一张：联系方式照个人信息预填。
  static Future<RepairFilling> start(RepairForm form, AssistantData data) async {
    return RepairFilling._(form, await data.repairIdentity(), data);
  }

  final RepairForm form;
  final RepairIdentity identity;
  final AssistantData _data;
  final RepairValues values;

  RepairFillState state = RepairFillState.filling;

  /// 授权关把提交做成了待确认卡片。
  PendingConfirm? pending;

  /// 每填一次加一：只有最新的那张卡画按钮。
  int version = 0;

  @override
  bool get busy => state == RepairFillState.submitting;

  /// 填得了的栏：照片栏以外的（联系方式也能改）。
  List<RepairField> get fillable => [
        for (final f in form.fields)
          if (f.type != RepairFieldType.identity && f.type != RepairFieldType.files) f,
      ];

  /// 照片栏。
  List<RepairField> get photoFields => [
        for (final f in form.fields)
          if (f.type == RepairFieldType.files) f,
      ];

  final _photos = <String, List<RepairPick>>{};

  List<RepairPick> photosOf(RepairField field) => List.unmodifiable(_photos[field.name] ?? const []);

  /// [field] 换成用户发来的这几张；用户在卡片上添加的留着。格式不对、太大的抛
  /// [ToolArgumentError]，什么也不改。
  void setSent(RepairField field, List<RepairPick> photos) {
    for (final p in photos) {
      final dot = p.name.lastIndexOf('.');
      if (field.accept.isNotEmpty && !field.accept.contains(dot < 0 ? '' : p.name.substring(dot).toLowerCase())) {
        throw ToolArgumentError('「${field.label}」只收 ${field.accept.join('、')}，「${p.name}」不是');
      }
      if (field.maxBytes case final int max when File(p.path).lengthSync() > max) {
        throw ToolArgumentError('「${field.label}」单个不超过 ${max >> 20} MB，「${p.name}」超过了');
      }
    }
    _photos[field.name] = [...photos, for (final p in photosOf(field)) if (p.sent == null) p];
    notifyListeners();
  }

  void addPhoto(RepairField field, RepairPick photo) {
    (_photos[field.name] ??= []).add(photo);
    notifyListeners();
  }

  void removePhoto(RepairField field, RepairPick photo) {
    _photos[field.name]?.remove(photo);
    notifyListeners();
  }

  List<RepairField> get missing => [
        for (final f in missingFields(form, values))
          if (f.type != RepairFieldType.files || photosOf(f).isEmpty) f,
      ];

  RepairField fieldNamed(String name) =>
      fillable.where((f) => f.label == name || f.name == name).firstOrNull ??
      (throw ToolArgumentError('没有叫「$name」的栏，可填的有：${[for (final f in fillable) f.label].join('、')}'));

  /// 填一栏。选项给选项上的字；日期时间写 YYYY-MM-DD HH:MM。
  void fill(RepairField field, String value) {
    final v = value.trim();
    switch (field.type) {
      case RepairFieldType.choice:
        final option = field.options.where((o) => o.label == v || o.value == v).firstOrNull ??
            (throw ToolArgumentError('「${field.label}」只能选：${[for (final o in field.options) o.label].join('、')}'));
        values.text[field.name] = option.value;
      case RepairFieldType.dateTime:
        if (parseRepairTime(v) == null) throw ToolArgumentError('「${field.label}」要写成 YYYY-MM-DD HH:MM，收到的是「$v」');
        values.text[field.name] = v;
      case RepairFieldType.text || RepairFieldType.longText || RepairFieldType.contact:
        values.text[field.name] = v;
      case RepairFieldType.identity || RepairFieldType.files:
        throw ToolArgumentError('「${field.label}」不用填');
    }
    notifyListeners();
  }

  /// 一栏显示的值：选项换回选项上的字。
  String? textOf(RepairField field) {
    final v = values.textOf(field).trim();
    if (v.isEmpty) return null;
    if (field.type == RepairFieldType.choice) {
      return field.options.where((o) => o.value == v).firstOrNull?.label ?? v;
    }
    return v;
  }

  /// 提交。卡片上按下时 [pressed] 为真，做成后经 [onActed] 记进过程、告诉模型；授权关
  /// 放行、由 hall_submit 直接交时为假。
  Future<void> submit({bool pressed = true}) async {
    if (state != RepairFillState.filling) return;
    state = RepairFillState.submitting;
    notifyListeners();
    try {
      for (final f in photoFields) {
        for (final p in photosOf(f)) {
          p.stored ??= await _data.repairUpload(p.path, p.name);
        }
        values.photos[f.name] = [for (final p in photosOf(f)) RepairPhoto(path: p.path, stored: p.stored!)];
      }
      final route = await _data.repairRoute(form.kind);
      await _data.submitRepair(form.kind, startBody(form: form, values: values, identity: identity, route: route));
    } on Object {
      state = RepairFillState.filling;
      notifyListeners();
      rethrow;
    }
    state = RepairFillState.submitted;
    notifyListeners();
    final confirm = pending;
    pending = null;
    confirm?.confirmed();
    if (!pressed) return;
    onActed?.call(CardActed(
      kind: CardActionKind.submitApplication,
      modelNote: '用户在卡片上按了「提交报修」，「${form.name}」已提交，等待${form.department}受理。',
    ));
  }

  /// 待确认卡片上按了「暂不提交」。
  void decline() {
    final confirm = pending;
    if (confirm == null || state != RepairFillState.filling) return;
    pending = null;
    confirm.decline();
    notifyListeners();
    onActed?.call(CardActed(
      kind: CardActionKind.declined,
      modelNote: '用户在待确认卡片上按了「暂不提交」，「${form.name}」没有提交，报修单还在，可以接着改。',
    ));
  }
}

/// 本段对话里在填的报修单，一张表一份；交过的不再接着填。
class RepairFillings {
  final _all = <RepairKind, RepairFilling>{};

  RepairFilling? open(RepairKind kind) => switch (_all[kind]) {
        final RepairFilling f when f.state != RepairFillState.submitted => f,
        _ => null,
      };

  void add(RepairFilling filling) => _all[filling.form.kind] = filling;
}
