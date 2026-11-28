/// 正在填的表：每张表的值、规则算出来的显示与必填、提交前的检查、提交数据。
///
/// 与界面无关，界面只管把它画出来、把改动交给 [HallDraft.set]。
library;

import 'form.dart';
import 'rule.dart';

/// 一处要用户改的地方。[key] 为 null 时是整张表的问题（验证规则的提示）。
class DraftProblem {
  const DraftProblem({required this.formId, required this.key, required this.message});

  final int formId;
  final String? key;
  final String message;
}

class HallDraft {
  HallDraft(this.forms, Map<int, Map<String, dynamic>> prefill)
      : _values = {
          for (final form in forms)
            form.id: {
              for (final MapEntry(:key, :value) in form.initial.entries) key: _copy(value),
              for (final MapEntry(:key, :value) in (prefill[form.id] ?? const {}).entries)
                if (form.initial.containsKey(key)) key: _copy(value),
            },
        } {
    for (final form in forms) {
      _reapply(form);
    }
  }

  final List<HallForm> forms;
  final Map<int, Map<String, Object?>> _values;
  final _effects = <int, Map<String, FieldEffect>>{};

  Object? valueOf(HallForm form, String key) => _values[form.id]![key];

  /// 这一栏（或说明）现在显不显示：权限允许，且规则没有把它藏起来。
  bool visible(HallForm form, String key) => _effects[form.id]?[key]?.show ?? true;

  /// 这一栏现在是不是必填：规则改过就以规则为准，否则看权限。
  bool required(HallForm form, HallFormField field) =>
      _effects[form.id]?[field.key]?.required ?? field.access == FieldAccess.required;

  /// 改一栏的值，并重算规则。
  void set(HallForm form, String key, Object? value) {
    _values[form.id]![key] = value;
    _reapply(form);
  }

  /// 规则隐藏并要求清空的栏回到初始值，与网页 `setPluginInfo` 的 `isEmpty` 一致。
  void _reapply(HallForm form) {
    final values = _values[form.id]!;
    final effects = evaluateRules(form, values);
    _effects[form.id] = effects;
    for (final MapEntry(:key, value: effect) in effects.entries) {
      if (effect.clear && effect.show == false && form.initial.containsKey(key)) {
        values[key] = _copy(form.initial[key]);
      }
    }
  }

  /// 提交前要改的地方：显示着又必填却没填的栏，以及成立的验证规则。
  ///
  /// 重复表逐行检查必填的列，问题记在重复表上，说明是第几行的哪一栏。
  List<DraftProblem> problems({
    required String Function(String label) missing,
    required String Function(int row, String label) missingInRow,
    required String Function(String label, int count) tooShort,
    required String Function(String label, int count) tooLong,
  }) {
    final out = <DraftProblem>[];
    for (final form in forms) {
      for (final block in form.blocks) {
        if (!visible(form, switch (block) { HallFormField(:final key) || FormRepeat(:final key) => key, FormNote() => '' })) {
          continue;
        }
        switch (block) {
          case HallFormField():
            if (block.access == FieldAccess.readonly) continue;
            final value = valueOf(form, block.key);
            final label = block.label ?? block.key;
            if (_isEmpty(value)) {
              if (required(form, block)) out.add(DraftProblem(formId: form.id, key: block.key, message: missing(label)));
              continue;
            }
            // 字数只在填了的时候查：没填归必填管。
            if (value is String) {
              final length = value.trim().runes.length;
              if (block.minWords case final int min when length < min) {
                out.add(DraftProblem(formId: form.id, key: block.key, message: tooShort(label, min)));
              } else if (block.maxWords case final int max when length > max) {
                out.add(DraftProblem(formId: form.id, key: block.key, message: tooLong(label, max)));
              }
            }
          case FormRepeat(:final columns, :final access) when access != FieldAccess.readonly:
            final rows = valueOf(form, block.key);
            for (final (i, row) in (rows is List ? rows : const []).indexed) {
              for (final column in columns) {
                if (column.access != FieldAccess.required) continue;
                if (_isEmpty((row as Map)[column.key])) {
                  out.add(DraftProblem(
                    formId: form.id,
                    key: block.key,
                    message: missingInRow(i + 1, column.label ?? column.key),
                  ));
                }
              }
            }
          case FormRepeat() || FormNote():
            continue;
        }
      }
      final values = _values[form.id]!;
      for (final check in form.checks) {
        if (ruleHolds(check.when, (key) => ruleValueOf(key, values[key]))) {
          out.add(DraftProblem(formId: form.id, key: null, message: check.message));
        }
      }
    }
    return out;
  }

  /// 提交数据：表单号 → 控件键 → 值，键集合是 [HallForm.saved]。
  Map<int, Map<String, Object?>> payload() => {
        for (final form in forms) form.id: {for (final key in form.saved) key: _values[form.id]![key]},
      };
}

bool _isEmpty(Object? v) => switch (v) {
      null => true,
      final String s => s.trim().isEmpty,
      final List l => l.isEmpty,
      // 单选没选是空对象；人员没选是 uid 为空。
      final Map m => m.isEmpty || (m.containsKey('uid') && '${m['uid']}'.isEmpty) || (m.containsKey('value') && '${m['value']}'.isEmpty),
      _ => false,
    };

/// 值是 JSON 形状的，深拷贝一份，免得几处共用同一个可变对象。
Object? _copy(Object? v) => switch (v) {
      final Map m => {for (final MapEntry(:key, :value) in m.entries) '$key': _copy(value)},
      final List l => [for (final e in l) _copy(e)],
      _ => v,
    };
