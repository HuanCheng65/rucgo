/// 交上去的申请表：每次真正提交成功时按事项记下填过的各栏与重复表各行。申请卡的
/// 「往次填写」、用户说「和上次一样」时沿用、核对描述里注明沿用自哪一次，都从这里取。
library;

import 'dart:convert';
import 'dart:io';

import '../auth/session_cipher.dart';
import '../systems/hall/form.dart';
import '../systems/hall/form_draft.dart';
import 'hall_filling.dart' show assistantFillable;

/// 一次提交的申请表。各栏按栏目名记文字；重复表按表名记各行，每行「列名 → 文字」。
/// 只记用户填得了的：系统带出的、只读的、附件、本人声明（要用户自己确认）都不记，
/// 空行不记。
class HallRecord {
  const HallRecord({required this.at, required this.matter, required this.fields, required this.tables});

  factory HallRecord.fromJson(Map<String, dynamic> json) => HallRecord(
        at: DateTime.parse(json['at'] as String),
        matter: json['matter'] as int,
        fields: (json['fields'] as Map<String, dynamic>).cast<String, String>(),
        tables: {
          for (final MapEntry(:key, :value) in (json['tables'] as Map<String, dynamic>).entries)
            key: [for (final row in value as List) (row as Map<String, dynamic>).cast<String, String>()],
        },
      );

  final DateTime at;

  /// 事项 id。
  final int matter;

  final Map<String, String> fields;
  final Map<String, List<Map<String, String>>> tables;

  Map<String, Object?> toJson() => {
        'at': at.toIso8601String(),
        'matter': matter,
        'fields': fields,
        'tables': tables,
      };
}

/// 以前交过的一行：哪张表（表名）、哪次交的、各列（列名 → 文字）。
class PastRow {
  const PastRow({required this.table, required this.at, required this.cells});

  final String table;
  final DateTime at;
  final Map<String, String> cells;
}

/// 「沿用 12月1日 那次」里的日子。
String pastDay(DateTime at) => '${at.month}月${at.day}日';

/// 照草稿此刻的样子记下一次提交（见 [HallRecord]）。只记最后交上去的那一步。
HallRecord recordOf(HallDraft draft, {required int matter, required DateTime at}) {
  // 与申请卡一样：权限可填、而且是助手填得了的种类（附件不在其中）。
  bool fillable(HallFormField f) =>
      (f.access == FieldAccess.editable || f.access == FieldAccess.required) && assistantFillable.contains(f.kind);
  String? text(HallFormField f, Object? raw) {
    // 一个勾：只有一个没有名字的选项。界面与模型都说「是」。
    if (f.kind == FieldKind.checkbox && f.options.length == 1 && f.options.single.name.isEmpty) {
      return raw is List && raw.isNotEmpty ? '是' : null;
    }
    // 认不出的取值（选项里没有的这类）与申请卡一样当作空着。
    try {
      return formValueText(f, raw, images: (n) => '$n');
    } on FormatException {
      return null;
    }
  }

  final fields = <String, String>{};
  final tables = <String, List<Map<String, String>>>{};
  for (final form in draft.forms) {
    for (final b in form.blocks) {
      switch (b) {
        case HallFormField()
            when draft.visible(form, b.key) &&
                !draft.readonly(form, b.key) &&
                assistantFillable.contains(b.kind) &&
                !_isDeclaration(draft, form, b):
          if (text(b, draft.valueOf(form, b.key)) case final String value) fields[b.label ?? b.key] = value;
        // 能增删行的表；行由系统带出的不记。
        case FormRepeat() when draft.visible(form, b.key) && b.access != FieldAccess.readonly && b.canAdd:
          final rows = [
            for (final r in (draft.valueOf(form, b.key) as List?) ?? const [])
              {
                for (final c in b.columns)
                  if (fillable(c))
                    if (text(c, (r as Map)[c.key]) case final String value) c.label ?? c.key: value,
              },
          ];
          final kept = [for (final r in rows) if (r.isNotEmpty) r];
          if (kept.isNotEmpty) tables[b.label ?? b.key] = kept;
        default:
      }
    }
  }
  return HallRecord(at: at, matter: matter, fields: fields, tables: tables);
}

/// 本人声明：必填而只有一个选项的单选、复选、下拉（「本人承诺」这类），与申请卡的
/// 认法一样。每次都要用户自己确认，不沿用。
bool _isDeclaration(HallDraft draft, HallForm form, HallFormField f) =>
    draft.required(form, f.key) &&
    const {FieldKind.radio, FieldKind.checkbox, FieldKind.select}.contains(f.kind) &&
    (draft.optionsOf(form, f.key) ?? f.options).length == 1;

abstract interface class HallHistory {
  /// 记下一次提交。同一事项只留最近 [HallHistory.keep] 次。
  Future<void> record(HallRecord record);

  /// 这个事项交过的，新的在前。
  Future<List<HallRecord>> of(int matter);

  /// 退出登录、换身份时清掉：记的是这个人填过的。
  Future<void> clear();

  static const keep = 10;
}

class MemoryHallHistory implements HallHistory {
  final _records = <HallRecord>[];

  @override
  Future<void> record(HallRecord record) async {
    _records.insert(0, record);
    _trim(_records);
  }

  @override
  Future<List<HallRecord>> of(int matter) async => [for (final r in _records) if (r.matter == matter) r];

  @override
  Future<void> clear() async => _records.clear();
}

/// 每个事项只留最近 [HallHistory.keep] 次。[records] 新的在前。
void _trim(List<HallRecord> records) {
  final seen = <int, int>{};
  records.removeWhere((r) => (seen[r.matter] = (seen[r.matter] ?? 0) + 1) > HallHistory.keep);
}

/// 存成一个加密的 JSON 文件，新的在前：里面有手机号、证件号、银行账号。密钥与登录状态同一把，
/// 见 [SessionCipher]；以前版本留下的明文读到时当场换成密文。
class FileHallHistory implements HallHistory {
  FileHallHistory(this.file, {this._cipher = SessionCipher.shared}) : _sealed = SealedFile(file);

  final File file;
  final SealedFile _sealed;
  final Future<SessionCipher?> Function() _cipher;

  /// 取不到密钥时只记在这里，不退回明文；取到以后并进文件。
  List<HallRecord> _memory = [];

  Future<void> _tail = Future.value();

  /// 一个接一个：两张卡片前后脚提交，后写的不盖掉先写的。
  Future<T> _serial<T>(Future<T> Function() job) {
    final result = _tail.then((_) => job());
    _tail = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  Future<List<HallRecord>> _read() async {
    final cipher = await _cipher();
    if (cipher == null) return [..._memory];
    final List<HallRecord> kept;
    try {
      kept = [
        for (final r in jsonDecode(_sealed.read(cipher) ?? '[]') as List) HallRecord.fromJson(r as Map<String, dynamic>),
      ];
    } on Object {
      // 读不懂的当作没交过：只是少了沿用，不能让申请表打不开。
      return [..._memory];
    }
    return [..._memory, ...kept];
  }

  /// 以前版本写到一半被杀掉时留下的明文。
  void _dropPlainTemp() {
    final tmp = File('${file.path}.tmp');
    if (tmp.existsSync()) tmp.deleteSync();
  }

  /// 以前版本留下的明文换成密文，不等用到。
  Future<void> seal() => _serial(() async {
        _dropPlainTemp();
        await _read();
      });

  @override
  Future<void> record(HallRecord record) => _serial(() async {
        final records = [record, ...await _read()];
        _trim(records);
        final cipher = await _cipher();
        if (cipher == null) {
          _memory = records;
          return;
        }
        _sealed.write(cipher, jsonEncode([for (final r in records) r.toJson()]));
        _memory = [];
      });

  @override
  Future<List<HallRecord>> of(int matter) =>
      _serial(() async => [for (final r in await _read()) if (r.matter == matter) r]);

  @override
  Future<void> clear() => _serial(() async {
        _memory = [];
        _dropPlainTemp();
        _sealed.delete();
      });
}
