/// 正在填的表：值、显示与必填、提交前的检查、提交数据，全由规则引擎持有并计算
/// （见 engine.dart）；这里把引擎的结果整理成界面要的样子，再补上网页控件挂载时
/// 对值做的规整。
///
/// 与界面无关，界面只管把它画出来、把改动交给 [HallDraft.set]、替它去取数据源。
///
/// 引擎跑在后台（见 [HallEngine.spawn]），所以改动、回填、检查都是异步的。它们排成
/// 一队，一个算完（连同挂载时的规整）下一个才开始，次序与引擎在界面线程上同步执行
/// 时完全一样。
library;

import 'engine.dart';
import 'form.dart';

/// 一处要用户改的地方。[key] 为 null 时是整张表的问题（验证规则的提示）。
class DraftProblem {
  const DraftProblem({
    required this.formId,
    required this.key,
    required this.message,
    this.blocking = true,
    this.row,
    this.column,
    this.missing = false,
  });

  final int formId;
  final String? key;
  final String message;

  /// 重复表里某一格的问题：[key] 是表，[row] 从 0 起，[column] 是列。
  final int? row;
  final String? column;

  /// 必填而空着（其余是验证规则、字数）。
  final bool missing;

  /// 拦不拦提交。只提醒的（验证规则 `errorlevel` 为 1）为假。
  final bool blocking;
}

/// 用户在一栏里填的内容，存成本机草稿、下次再填回去，见 [HallDraft.written]。
class HallSavedField {
  const HallSavedField({required this.formId, required this.key, required this.kind, required this.value});

  factory HallSavedField.fromJson(Map<String, dynamic> json) => HallSavedField(
        formId: json['form'] as int,
        key: json['key'] as String,
        kind: json['kind'] as String,
        value: json['value'],
      );

  final int formId;
  final String key;

  /// 存的时候是哪种栏。学校改过表、同一个键换成了别的栏时，旧值不能填回去。
  final String kind;
  final Object? value;

  Map<String, Object?> toJson() => {'form': formId, 'key': key, 'kind': kind, 'value': value};
}

/// 写着证件号、银行账号的栏，按栏目名认：不写进草稿，也不交给模型。选的（证件类型）不算。
bool isPrivateField(HallFormField f) =>
    const {FieldKind.text, FieldKind.multiline, FieldKind.number, FieldKind.user}.contains(f.kind) &&
    _privateLabel.hasMatch(f.label ?? '');
final _privateLabel = RegExp('证件|身份证|护照|通行证|居留|银行卡|[账帐][号户]');

class HallDraft {
  HallDraft._(this.forms, this._engine);

  /// 把事项 [appId] 的各张表交给引擎，算到稳定，并做挂载时的规整。[env] 是
  /// 数据源要的 `$EVN.url_*`（预约号等）。
  static Future<HallDraft> start(
    HallEngine engine,
    List<HallForm> forms,
    Map<int, Map<String, dynamic>> prefill, {
    required int appId,
    Map<String, Object?> env = const {},
  }) async {
    final draft = HallDraft._(forms, engine);
    try {
      draft._take(await engine.load([for (final f in forms) f.engineSpec(appId, prefill[f.id] ?? const {})],
          env: env));
      await draft._mount();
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

  /// 队尾：最后排进来的那次引擎操作做完的时刻。
  Future<void> _tail = Future.value();

  /// 用户刚改、引擎还没算完的值，以及这一栏还有几次改动在排队。
  ///
  /// 输入框每敲一个字就改一次。引擎的结果晚到一点：敲了「ab」时，「a」的结果才回
  /// 来，按它重画会把输入框改回「a」。所以这一栏还有改动没算完时，[valueOf] 给的
  /// 是最后键入的值；最后一次算完，再换回引擎的值（规则可能改写它，如清空）。
  final _typed = <(int, String), ({Object? value, int pending})>{};

  /// 打开表单时的须知已经读过、确认了。页面重建或重新挂载时不再弹。
  bool noticesRead = false;

  /// 用户亲手改过的栏，按第一次改的先后。学校带出的、规则算出的不在其中。
  final edited = <(int, String)>{};

  /// 从本机草稿里取出、还没填回去的。
  final restoring = <HallSavedField>[];

  /// 要存进本机草稿的：用户改过、现在有内容的栏。只存用户写的，下次打开时别的照样由
  /// 学校带出、由规则重新算。重复表的行由学校给、不能增删的不存：下次给的可能是另一批。
  ///
  /// 证件号、银行账号这类不写进磁盘，见 [isPrivateField]；下次打开时这几栏空着。
  List<HallSavedField> written() => [
        for (final (formId, key) in edited)
          if (forms.where((f) => f.id == formId).firstOrNull case final form?)
            if (_savedKind(form, key) case final kind?)
              if (_storable(form, key, valueOf(form, key)) case final value?)
                HallSavedField(formId: formId, key: key, kind: kind, value: value),
        for (final s in restoring)
          if (!edited.contains((s.formId, s.key))) s,
      ];

  /// [key] 的 [value] 里能写进磁盘的部分；没有可写的为空。重复表去掉那几列，其余照存。
  static Object? _storable(HallForm form, String key, Object? value) {
    for (final b in form.blocks) {
      if (b is HallFormField && b.key == key) return _isEmpty(value) || isPrivateField(b) ? null : value;
      if (b is FormRepeat && b.key == key && value is List) {
        final hidden = {for (final c in b.columns) if (isPrivateField(c)) c.key};
        final rows = [
          for (final row in value)
            {
              for (final MapEntry(key: column, value: cell) in (row as Map).cast<String, Object?>().entries)
                column: hidden.contains(column) ? b.blankRow[column] : cell,
            },
        ];
        return rows.every((row) => blankRow(b, row)) ? null : rows;
      }
    }
    return null;
  }

  /// 草稿里的 [saved] 现在还能不能填回去：栏还在、还是那一种、显示着、可以改，选的
  /// 选项也还有。
  bool accepts(HallForm form, HallSavedField saved) {
    if (_savedKind(form, saved.key) != saved.kind) return false;
    if (!visible(form, saved.key) || readonly(form, saved.key)) return false;
    final field = form.blocks.whereType<HallFormField>().where((f) => f.key == saved.key).firstOrNull;
    if (field == null || !const {FieldKind.radio, FieldKind.select, FieldKind.checkbox}.contains(field.kind)) return true;
    final known = {for (final o in optionsOf(form, saved.key) ?? field.options) o.value};
    final picked = saved.value is List ? saved.value as List : [saved.value];
    return picked.every((p) => p is Map && known.contains('${p['value']}'));
  }

  static String? _savedKind(HallForm form, String key) {
    for (final b in form.blocks) {
      if (b is HallFormField && b.key == key) return b.kind.name;
      if (b is FormRepeat && b.key == key) return b.access == FieldAccess.readonly ? null : 'repeat';
    }
    return null;
  }

  /// 重复表的这一行还什么都没填（行号不算）。
  static bool blankRow(FormRepeat repeat, Map<String, Object?> row) => row.entries.every((e) =>
      e.key == repeat.numberColumn || _isEmpty(e.value) || '${repeat.blankRow[e.key]}' == '${e.value}');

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

  /// 把 [operation] 排到队尾。它出错只报给它的调用方，不挡住后面排着的。
  Future<T> _queue<T>(Future<T> Function() operation) {
    final result = _tail.then((_) => operation());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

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

  Object? valueOf(HallForm form, String key) {
    if (_typed[(form.id, key)] case (:final value, pending: _)) return value;
    return _settled(form, key);
  }

  /// 引擎算出来的值，不看还在排队的改动。挂载规整只能看它：排着的改动还没交给
  /// 引擎，按它规整会与引擎里的值对不上。
  Object? _settled(HallForm form, String key) => _plugin(form, key)?.data;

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

  /// 重复表第 [row] 行 [column] 列被规则改过的属性（如附件列的按钮文字
  /// `buttontext`），没改过为 null。
  Map<String, Object?>? rowAttr(HallForm form, String table, int row, String column) {
    final rows = _plugin(form, table)?.rows;
    if (rows == null || row >= rows.length) return null;
    final cell = rows[row]?[column];
    if (cell is! Map) return null;
    final attr = cell['attr'];
    return attr is Map ? attr.cast<String, Object?>() : null;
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

  /// 改一栏的值。[valueOf] 立刻给出新值，显示、必填与别的栏等引擎算完才变。
  Future<void> set(HallForm form, String key, Object? value) {
    final id = (form.id, key);
    _typed[id] = (value: value, pending: (_typed[id]?.pending ?? 0) + 1);
    return _queue(() async {
      try {
        _take(await _engine.set(form.id, key, value));
        await _mount();
      } finally {
        final (:value, :pending) = _typed[id]!;
        if (pending == 1) {
          _typed.remove(id);
        } else {
          _typed[id] = (value: value, pending: pending - 1);
        }
      }
    });
  }

  /// 把取回来的数据源结果填回去。
  Future<void> applyDataSource(DataSourceRequest request, Map<String, Object?> response) => _queue(() async {
        _take(await _engine.dataSource(request, response));
        await _mount();
      });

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
  Future<void> _mount() async {
    // 每改一处都交给引擎重算，可能又显示出新的栏；有上限，免得两边来回改。
    for (var round = 0; round < 10; round++) {
      final change = _nextMountChange();
      if (change == null) return;
      _take(await _engine.set(change.form.id, change.key, change.value));
    }
    throw StateError('挂载规整 10 轮仍未稳定');
  }

  ({HallForm form, String key, Object? value})? _nextMountChange() {
    for (final form in forms) {
      for (final repeat in form.blocks.whereType<FormRepeat>()) {
        if (!visible(form, repeat.key)) continue;
        final rows = [
          for (final r in (_settled(form, repeat.key) as List?) ?? const []) (r as Map).cast<String, Object?>(),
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
        final value = _settled(form, field.key);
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
  ///
  /// 排在已有的改动后面：检查的是用户改完以后的表。
  Future<List<DraftProblem>> problems({
    required String Function(String label) missing,
    required String Function(int row, String label) missingInRow,
    required String Function(String label, int count) tooShort,
    required String Function(String label, int count) tooLong,
  }) =>
      _queue(() async {
        final state = await _engine.check();
        _take(state);
        return _describe(state, missing: missing, missingInRow: missingInRow, tooShort: tooShort, tooLong: tooLong);
      });

  List<DraftProblem> _describe(
    HallEngineState state, {
    required String Function(String label) missing,
    required String Function(int row, String label) missingInRow,
    required String Function(String label, int count) tooShort,
    required String Function(String label, int count) tooLong,
  }) {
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
          row: p.row,
          column: p.column,
          missing: p.kind == 'required',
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

  /// 提交数据：表单号 → 控件键 → 值，照网页 `getFormData`，只带 `issave` 的。排在
  /// 已有的改动后面，取的是都算完以后的值。
  Future<Map<int, Map<String, Object?>>> payload() => _queue(() async => {
        for (final form in forms)
          form.id: {
            for (final MapEntry(:key, :value) in _state.forms[form.id]!.entries)
              if (value.saves) key: value.data,
          },
      });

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
