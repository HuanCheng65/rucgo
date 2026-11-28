/// 正在填的表：值、显示与必填、提交前的检查、提交数据，全由规则引擎持有并计算
/// （见 engine.dart）；这里把引擎的结果整理成界面要的样子，再补上网页控件挂载时
/// 对值做的规整。
///
/// 与界面无关，界面只管把它画出来、把改动交给 [HallDraft.set]、替它去取数据源。
library;

import 'engine.dart';
import 'form.dart';

/// 一处要用户改的地方。[key] 为 null 时是整张表的问题（验证规则的提示）。
class DraftProblem {
  const DraftProblem({required this.formId, required this.key, required this.message, this.blocking = true});

  final int formId;
  final String? key;
  final String message;

  /// 拦不拦提交。只提醒的（验证规则 `errorlevel` 为 1）为假。
  final bool blocking;
}

class HallDraft {
  HallDraft._(this.forms, this._engine);

  /// 把事项 [appId] 的各张表交给引擎，算到稳定，并做挂载时的规整。[env] 是
  /// 数据源要的 `$EVN.url_*`（预约号等）。
  factory HallDraft.start(
    HallEngine engine,
    List<HallForm> forms,
    Map<int, Map<String, dynamic>> prefill, {
    required int appId,
    Map<String, Object?> env = const {},
  }) {
    final draft = HallDraft._(forms, engine);
    try {
      draft._take(engine.load([for (final f in forms) f.engineSpec(appId, prefill[f.id] ?? const {})], env: env));
      draft._mount();
    } on Object {
      engine.dispose();
      rethrow;
    }
    // 引用的值由服务端预填（网页端不求值）。分步骤第二步的引用还没见过服务端
    // 真给了值；显示着却是空的，多半是没给，原生显示会是一张空着的证明，转网页。
    for (final form in forms) {
      for (final field in form.blocks.whereType<HallFormField>()) {
        if (field.kind != FieldKind.quote || !draft.visible(form, field.key)) continue;
        if ('${draft.valueOf(form, field.key) ?? ''}'.trim().isEmpty) draft.violations.add('空着的引用 ${field.key}');
      }
    }
    return draft;
  }

  final List<HallForm> forms;
  final HallEngine _engine;
  late HallEngineState _state;

  /// 打开表单时的须知已经读过、确认了。页面重建或重新挂载时不再弹。
  bool noticesRead = false;

  /// 规则碰到过的替身之外的东西，累积。有就不能原生办。
  final violations = <String>{};

  /// 规则弹出、还没给用户看的提示。界面取走后清空。
  final _messages = <String>[];

  /// 要去取的数据源。界面取走后清空。
  final _pending = <DataSourceRequest>[];

  /// 要弹出的提示框。界面取走后清空。
  final _alerts = <EngineAlert>[];

  /// 取当前时刻，测试里换掉。
  static DateTime Function() now = DateTime.now;

  void _take(HallEngineState state) {
    _state = state;
    violations.addAll(state.violations);
    _messages.addAll([for (final m in state.messages) m.text]);
    _pending.addAll(state.dataSources);
    _alerts.addAll(state.alerts);
  }

  /// 取走要弹出的提示框。
  List<EngineAlert> takeAlerts() {
    final out = [..._alerts];
    _alerts.clear();
    return out;
  }

  EnginePlugin? _plugin(HallForm form, String key) => _state.forms[form.id]?[key];

  Object? valueOf(HallForm form, String key) => _plugin(form, key)?.data;

  /// 这一栏（或说明）现在显不显示。
  bool visible(HallForm form, String key) => _plugin(form, key)?.visible ?? false;

  bool required(HallForm form, String key) => _plugin(form, key)?.required ?? false;

  /// 只读：权限给的，或手写函数改的（如「涉及」一类自动选中后锁住）。
  bool readonly(HallForm form, String key) => _plugin(form, key)?.readonly ?? true;

  /// 规则或数据源改过的选项；没改过为 null，用定义里的。
  List<FieldOption>? optionsOf(HallForm form, String key) => _plugin(form, key)?.options
      ?.map((o) => FieldOption('${o['name'] ?? ''}'.trim(), '${o['value'] ?? ''}'.trim()))
      .toList();

  /// 手写函数改过的输入框提示。
  String? placeholderOf(HallForm form, String key) => _state.placeholders[form.id]?[key];

  /// 重复表第 [row] 行 [column] 列被规则改过的状态（显示、必填），没改过为 null。
  ({bool? visible, bool? required})? rowStatus(HallForm form, String table, int row, String column) {
    final rows = _plugin(form, table)?.rows;
    if (rows == null || row >= rows.length) return null;
    final cell = rows[row]?[column];
    if (cell is! Map) return null;
    final status = cell['status'];
    if (status is! Map) return null;
    return (visible: status['isshow'] as bool?, required: status['required'] as bool?);
  }

  /// 取走规则弹出的提示。
  List<String> takeMessages() {
    final out = [..._messages];
    _messages.clear();
    return out;
  }

  /// 取走要去取的数据源。
  List<DataSourceRequest> takeDataSources() {
    final out = [..._pending];
    _pending.clear();
    return out;
  }

  /// 改一栏的值。
  void set(HallForm form, String key, Object? value) {
    _take(_engine.set(form.id, key, value));
    _mount();
  }

  /// 把取回来的数据源结果填回去。
  void applyDataSource(DataSourceRequest request, Map<String, Object?> response) {
    _take(_engine.dataSource(request, response));
    _mount();
  }

  /// 网页控件挂载时对自己的值做的规整，只对此刻显示着的栏（被规则藏起来的网页不
  /// 挂载，值保持原样；之后显示出来再挂载）：
  ///
  /// - 时间栏默认当前时间的，空着就填上，写法是 `moment().format()`
  ///   （`2026-11-28T21:44:04+08:00`）；不带默认的空着写成空串；
  /// - 单选：必填且有默认项的预选默认项（网页 `getSelectData`）。
  /// - 重复表：设了打开就有一行的，没有行时补一空行；设了行号列的，各行的行号
  ///   列写成第几行（网页增删行后都会重写）。2026-11-29 在「志愿服务时数认定
  ///   证明」上增删行核对过。没选的单选网页
  ///   有时写成 `{"name": ""}`、有时保持初始的 `[]`，都表示没选；这里不规整。
  ///
  /// 2026-11-28 拿「就业协议用印」「户籍材料扫描件」「户籍材料原件预约」三表与
  /// 网页 `getSaveFormData` 逐项对照：键完全一致，值除当前时刻与没选的单选外完全
  /// 一致。
  void _mount() {
    // 每改一处都交给引擎重算，可能又显示出新的栏；有上限，免得两边来回改。
    for (var round = 0; round < 10; round++) {
      final change = _nextMountChange();
      if (change == null) return;
      _take(_engine.set(change.form.id, change.key, change.value));
    }
    throw StateError('挂载规整 10 轮仍未稳定');
  }

  ({HallForm form, String key, Object? value})? _nextMountChange() {
    for (final form in forms) {
      for (final repeat in form.blocks.whereType<FormRepeat>()) {
        if (!visible(form, repeat.key)) continue;
        final rows = [
          for (final r in (valueOf(form, repeat.key) as List?) ?? const []) (r as Map).cast<String, Object?>(),
        ];
        // 网页 `initAddOne`：一打开就有一空行，删光了也补一行；`initMinLine`：不足最少
        // 行数的补齐。
        final least = [if (repeat.startWithOne) 1, ?repeat.minRows].fold(0, (a, b) => a > b ? a : b);
        if (rows.length < least) {
          return (
            form: form,
            key: repeat.key,
            value: [
              for (final (i, r) in rows.indexed) _numbered(repeat, r, i),
              for (var i = rows.length; i < least; i++) _numbered(repeat, {...repeat.blankRow}, i),
            ],
          );
        }
        // 网页 `shouInsexList`：行号列写成第几行。
        if (repeat.numberColumn case final String column) {
          if ([for (final (i, r) in rows.indexed) r[column] != i + 1].any((wrong) => wrong)) {
            return (form: form, key: repeat.key, value: [for (final (i, r) in rows.indexed) _numbered(repeat, r, i)]);
          }
        }
      }
      for (final field in form.blocks.whereType<HallFormField>()) {
        if (!visible(form, field.key)) continue;
        final value = valueOf(form, field.key);
        if (field.kind == FieldKind.date && value == null) {
          return (form: form, key: field.key, value: field.defaultNow ? momentFormat(now()) : '');
        }
        if (field.kind == FieldKind.date && field.defaultNow && value == '') {
          return (form: form, key: field.key, value: momentFormat(now()));
        }
        if (field.kind == FieldKind.radio && required(form, field.key) && _isEmpty(value)) {
          if (field.defaultOption case final FieldOption preset) {
            return (form: form, key: field.key, value: {'name': preset.name, 'value': preset.value});
          }
        }
      }
    }
    return null;
  }

  Map<String, Object?> _numbered(FormRepeat repeat, Map<String, Object?> row, int index) => {
        ...row,
        if (repeat.numberColumn case final String column) column: index + 1,
      };

  /// 提交前要改的地方，照网页的检查（必填、验证规则、字数）。规则在检查时弹出
  /// 的提示（手写验证函数用 `$message.error` 说原因）也算整张表的问题。
  List<DraftProblem> problems({
    required String Function(String label) missing,
    required String Function(int row, String label) missingInRow,
    required String Function(String label, int count) tooShort,
    required String Function(String label, int count) tooLong,
  }) {
    final state = _engine.check();
    _take(state);
    String labelOf(int formId, String key) {
      final form = forms.firstWhere((f) => f.id == formId);
      for (final b in form.blocks) {
        if (b is HallFormField && b.key == key) return b.label ?? key;
        if (b is FormRepeat) {
          if (b.key == key) return b.label ?? key;
          for (final c in b.columns) {
            if (c.key == key) return c.label ?? key;
          }
        }
      }
      return key;
    }

    final out = <DraftProblem>[
      for (final p in state.problems)
        DraftProblem(
          formId: p.formId,
          key: p.key,
          blocking: p.blocking,
          message: switch (p.kind) {
            'required' when p.row != null => missingInRow(p.row! + 1, labelOf(p.formId, p.column!)),
            'required' => missing(labelOf(p.formId, p.key)),
            'words' when p.minWords != null => tooShort(labelOf(p.formId, p.key), p.minWords!),
            'words' => tooLong(labelOf(p.formId, p.key), p.maxWords!),
            _ => p.message ?? '',
          },
        ),
    ];
    for (final text in takeMessages()) {
      out.add(DraftProblem(formId: forms.first.id, key: null, message: text));
    }
    return [for (final p in out) if (p.message.isNotEmpty || p.key != null) p];
  }

  /// 提交数据：表单号 → 控件键 → 值，照网页 `getFormData`，只带 `issave` 的。
  Map<int, Map<String, Object?>> payload() => {
        for (final form in forms)
          form.id: {
            for (final MapEntry(:key, :value) in _state.forms[form.id]!.entries)
              if (value.saves) key: value.data,
          },
      };

  void dispose() => _engine.dispose();
}

/// `moment().format()` 的写法：本地时间带时区偏移，到秒，如
/// `2026-12-05T00:00:00+08:00`。
String momentFormat(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  final offset = at.timeZoneOffset;
  final sign = offset.isNegative ? '-' : '+';
  final minutes = offset.inMinutes.abs();
  return '${at.year}-${two(at.month)}-${two(at.day)}T${two(at.hour)}:${two(at.minute)}:${two(at.second)}'
      '$sign${two(minutes ~/ 60)}:${two(minutes % 60)}';
}

bool _isEmpty(Object? v) => switch (v) {
      null => true,
      final String s => s.trim().isEmpty,
      final List l => l.isEmpty,
      final Map m => m.isEmpty || (m.containsKey('value') && '${m['value']}'.isEmpty) ||
          (!m.containsKey('value') && '${m['name'] ?? ''}'.isEmpty),
      _ => false,
    };
