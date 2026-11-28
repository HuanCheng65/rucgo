/// 表单规则里的表达式，如 `{p_Radio_34}==1`、`!{p_Checkbox_241}.includes('1')`。
///
/// 网页的做法是把 `{p_X}` 换成控件值，再交给 JavaScript 的 `eval`（见
/// `getResult`）。所以这里的语义就是 JavaScript 的：`==` 是宽松相等（`'1'==1`
/// 成立），真假按 JavaScript 的规则判断。
///
/// 只实现在全部表单里实际出现过的写法：`== != < > <= >=`、`&& || !`、括号、
/// 数字与字符串字面量、`true`/`false`、`.includes(…)`、`.length`。表单作者手写的
/// 函数（`$selfFunction`）与内置函数（`{f_…}`）不支持——遇到就抛
/// [RuleUnsupported]，由调用方把整张表交给网页，而不是猜一个结果。
library;

/// 表达式用了本求值器不支持的写法。
class RuleUnsupported implements Exception {
  const RuleUnsupported(this.reason);

  final String reason;

  @override
  String toString() => '规则用了不支持的写法：$reason';
}

/// 解析一个表达式。语法不认识抛 [RuleUnsupported]。
RuleExpr parseRule(String source) {
  final text = source.replaceAll('&amp;', '&');
  if (text.contains(r'$selfFunction')) throw const RuleUnsupported('自定义函数');
  if (text.contains('{f_')) throw const RuleUnsupported('内置函数');
  final parser = _Parser(_tokenize(text));
  final expr = parser.or();
  if (!parser.done) throw RuleUnsupported('多余的「${parser.peek}」');
  return expr;
}

/// 控件键 → 在表达式里的值（已按网页的规则换算过，见 [ruleValueOf]）。
typedef RuleScope = Object? Function(String key);

sealed class RuleExpr {
  const RuleExpr();

  Object? eval(RuleScope scope);

  /// 表达式读了哪些控件。
  Set<String> get reads;
}

/// JavaScript 的真假。
bool jsTruthy(Object? v) => switch (v) {
      null => false,
      bool b => b,
      num n => n != 0 && !n.isNaN,
      String s => s.isNotEmpty,
      _ => true,
    };

/// JavaScript 的 `Number(v)`。
num jsNumber(Object? v) => switch (v) {
      null => 0,
      bool b => b ? 1 : 0,
      num n => n,
      String s => s.trim().isEmpty ? 0 : (num.tryParse(s.trim()) ?? double.nan),
      List l => jsNumber(jsString(l)),
      _ => double.nan,
    };

/// JavaScript 的 `String(v)`。
String jsString(Object? v) => switch (v) {
      null => 'null',
      Map() => '[object Object]',
      List l => l.map((e) => e == null ? '' : jsString(e)).join(','),
      num n when n == n.truncate() && n.isFinite => n.toInt().toString(),
      _ => '$v',
    };

/// JavaScript 的宽松相等 `==`。
bool jsLooseEquals(Object? a, Object? b) {
  if (a == null || b == null) return a == null && b == null;
  if (a is num && b is num) return a == b;
  if (a is String && b is String) return a == b;
  if (a is bool && b is bool) return a == b;
  if (a is List && b is List) return identical(a, b);
  if (a is bool) return jsLooseEquals(jsNumber(a), b);
  if (b is bool) return jsLooseEquals(a, jsNumber(b));
  if (a is List) return jsLooseEquals(jsString(a), b);
  if (b is List) return jsLooseEquals(a, jsString(b));
  if (a is num && b is String) return a == jsNumber(b);
  if (a is String && b is num) return jsNumber(a) == b;
  throw RuleUnsupported('比较 ${a.runtimeType} 与 ${b.runtimeType}');
}

class _Literal extends RuleExpr {
  const _Literal(this.value);

  final Object? value;

  @override
  Object? eval(RuleScope scope) => value;

  @override
  Set<String> get reads => const {};
}

class _Var extends RuleExpr {
  const _Var(this.key);

  final String key;

  @override
  Object? eval(RuleScope scope) => scope(key);

  @override
  Set<String> get reads => {key};
}

class _Not extends RuleExpr {
  const _Not(this.inner);

  final RuleExpr inner;

  @override
  Object? eval(RuleScope scope) => !jsTruthy(inner.eval(scope));

  @override
  Set<String> get reads => inner.reads;
}

class _Binary extends RuleExpr {
  const _Binary(this.op, this.left, this.right);

  final String op;
  final RuleExpr left;
  final RuleExpr right;

  @override
  Object? eval(RuleScope scope) {
    // && 与 || 返回操作数本身，与 JavaScript 一致；短路。
    if (op == '&&') {
      final l = left.eval(scope);
      return jsTruthy(l) ? right.eval(scope) : l;
    }
    if (op == '||') {
      final l = left.eval(scope);
      return jsTruthy(l) ? l : right.eval(scope);
    }
    final l = left.eval(scope);
    final r = right.eval(scope);
    switch (op) {
      case '&':
        final a = jsNumber(l), b = jsNumber(r);
        return (a.isNaN ? 0 : a.toInt()) & (b.isNaN ? 0 : b.toInt());
      case '==':
        return jsLooseEquals(l, r);
      case '!=':
        return !jsLooseEquals(l, r);
    }
    // 两边都是字符串时按字典序比，否则都转成数比，与 JavaScript 一致。
    final int cmp;
    if (l is String && r is String) {
      cmp = l.compareTo(r);
    } else {
      final a = jsNumber(l), b = jsNumber(r);
      if (a.isNaN || b.isNaN) return false;
      cmp = a.compareTo(b);
    }
    return switch (op) {
      '<' => cmp < 0,
      '>' => cmp > 0,
      '<=' => cmp <= 0,
      '>=' => cmp >= 0,
      _ => throw RuleUnsupported('运算符 $op'),
    };
  }

  @override
  Set<String> get reads => {...left.reads, ...right.reads};
}

class _Includes extends RuleExpr {
  const _Includes(this.target, this.arg);

  final RuleExpr target;
  final RuleExpr arg;

  @override
  Object? eval(RuleScope scope) {
    final t = target.eval(scope);
    final a = arg.eval(scope);
    if (t is List) return t.any((e) => e == a || (e is num && a is num && e == a));
    if (t is String) return t.contains(jsString(a));
    throw RuleUnsupported('对 ${t.runtimeType} 调用 includes');
  }

  @override
  Set<String> get reads => {...target.reads, ...arg.reads};
}

/// `a[i]`：数组越界得 undefined，与 JavaScript 一样当作 null。
class _Index extends RuleExpr {
  const _Index(this.target, this.index);

  final RuleExpr target;
  final RuleExpr index;

  @override
  Object? eval(RuleScope scope) {
    final t = target.eval(scope);
    final i = jsNumber(index.eval(scope));
    if (t == null) throw const _Absent();
    if (t is! List) throw RuleUnsupported('对 ${t.runtimeType} 取下标');
    if (i.isNaN || i < 0 || i >= t.length) return null;
    return t[i.toInt()];
  }

  @override
  Set<String> get reads => {...target.reads, ...index.reads};
}

/// `a.value`、`a.name`：选项对象的成员。对 undefined 取成员在 JavaScript 里会
/// 抛错、整条表达式作废；网页的 `getResult` 吞掉异常返回 undefined，条件即不成立。
/// 这里用 [_Absent] 把这件事一路传上去。
class _Member extends RuleExpr {
  const _Member(this.target, this.name);

  final RuleExpr target;
  final String name;

  @override
  Object? eval(RuleScope scope) => switch (target.eval(scope)) {
        final Map m => m[name],
        null => throw const _Absent(),
        final other => throw RuleUnsupported('对 ${other.runtimeType} 取 .$name'),
      };

  @override
  Set<String> get reads => target.reads;
}

/// JavaScript 求值时抛了错（对 undefined 取成员）。网页吞掉它，条件当作不成立。
class _Absent implements Exception {
  const _Absent();
}

/// 求一个条件，与网页一致：求值中途出错（[_Absent]）算不成立。
bool ruleHolds(RuleExpr expr, RuleScope scope) {
  try {
    return jsTruthy(expr.eval(scope));
  } on _Absent {
    return false;
  }
}

class _Length extends RuleExpr {
  const _Length(this.target);

  final RuleExpr target;

  @override
  Object? eval(RuleScope scope) => switch (target.eval(scope)) {
        final String s => s.length,
        final List l => l.length,
        final other => throw RuleUnsupported('对 ${other.runtimeType} 取 length'),
      };

  @override
  Set<String> get reads => target.reads;
}

// ---------------------------------------------------------------------------

sealed class _Token {
  const _Token();
}

class _Op extends _Token {
  const _Op(this.op);
  final String op;
  @override
  String toString() => op;
}

class _Lit extends _Token {
  const _Lit(this.value);
  final Object? value;
  @override
  String toString() => '$value';
}

class _Ref extends _Token {
  const _Ref(this.key);
  final String key;
  @override
  String toString() => '{p_$key}';
}

class _Name extends _Token {
  const _Name(this.name);
  final String name;
  @override
  String toString() => name;
}

const _ops = ['==', '!=', '<=', '>=', '&&', '||', '<', '>', '!', '(', ')', '.', ',', '[', ']', '&'];

List<_Token> _tokenize(String s) {
  final out = <_Token>[];
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    if (c.trim().isEmpty) {
      i++;
      continue;
    }
    if (c == '{') {
      final end = s.indexOf('}', i);
      if (end < 0) throw const RuleUnsupported('没有闭合的 {');
      final inner = s.substring(i + 1, end);
      if (!inner.startsWith('p_')) throw RuleUnsupported('引用 {$inner}');
      out.add(_Ref(inner.substring(2)));
      i = end + 1;
      continue;
    }
    if (c == "'" || c == '"') {
      final end = s.indexOf(c, i + 1);
      if (end < 0) throw const RuleUnsupported('没有闭合的引号');
      out.add(_Lit(s.substring(i + 1, end)));
      i = end + 1;
      continue;
    }
    final number = RegExp(r'\d+(\.\d+)?').matchAsPrefix(s, i);
    if (number != null) {
      out.add(_Lit(num.parse(number[0]!)));
      i = number.end;
      continue;
    }
    final word = RegExp(r'[A-Za-z_][A-Za-z0-9_]*').matchAsPrefix(s, i);
    if (word != null) {
      final w = word[0]!;
      out.add(switch (w) {
        'true' => const _Lit(true),
        'false' => const _Lit(false),
        'null' => const _Lit(null),
        _ => _Name(w),
      });
      i = word.end;
      continue;
    }
    // === 与 !== 先认，免得被拆成 == 加 =。
    if (s.startsWith('===', i) || s.startsWith('!==', i)) {
      out.add(_Op(s.substring(i, i + 3)));
      i += 3;
      continue;
    }
    final op = _ops.where((o) => s.startsWith(o, i)).firstOrNull;
    if (op == null) throw RuleUnsupported('字符「$c」');
    out.add(_Op(op));
    i += op.length;
  }
  return out;
}

class _Parser {
  _Parser(this.tokens);

  final List<_Token> tokens;
  var _i = 0;

  bool get done => _i >= tokens.length;
  _Token? get peek => done ? null : tokens[_i];

  bool _eat(String op) {
    if (peek case _Op(op: final o) when o == op) {
      _i++;
      return true;
    }
    return false;
  }

  void _expect(String op) {
    if (!_eat(op)) throw RuleUnsupported('缺少「$op」，遇到「$peek」');
  }

  RuleExpr or() {
    var e = and();
    while (_eat('||')) {
      e = _Binary('||', e, and());
    }
    return e;
  }

  RuleExpr and() {
    var e = bitAnd();
    while (_eat('&&')) {
      e = _Binary('&&', e, bitAnd());
    }
    return e;
  }

  /// 按位与。实测有一条把 `&&` 写成了 `&`，在 JavaScript 里照样能跑：两边的
  /// 比较结果转成 0／1 再按位与。优先级在 `&&` 与 `==` 之间。
  RuleExpr bitAnd() {
    var e = equality();
    while (_eat('&')) {
      e = _Binary('&', e, equality());
    }
    return e;
  }

  RuleExpr equality() {
    var e = relational();
    while (true) {
      if (_eat('==')) {
        e = _Binary('==', e, relational());
      } else if (_eat('!=')) {
        e = _Binary('!=', e, relational());
      } else if (peek case _Op(op: '===' || '!==')) {
        throw const RuleUnsupported('严格相等');
      } else {
        return e;
      }
    }
  }

  RuleExpr relational() {
    var e = unary();
    while (true) {
      final op = switch (peek) {
        _Op(op: final o) when ['<', '>', '<=', '>='].contains(o) => o,
        _ => null,
      };
      if (op == null) return e;
      _i++;
      e = _Binary(op, e, unary());
    }
  }

  RuleExpr unary() => _eat('!') ? _Not(unary()) : postfix();

  RuleExpr postfix() {
    var e = primary();
    while (true) {
      if (_eat('[')) {
        final index = or();
        _expect(']');
        e = _Index(e, index);
        continue;
      }
      if (!_eat('.')) return e;
      final name = peek;
      _i++;
      switch (name) {
        case _Name(name: 'includes'):
          _expect('(');
          final arg = or();
          _expect(')');
          e = _Includes(e, arg);
        case _Name(name: 'length'):
          e = _Length(e);
        case _Name(name: 'value' || 'name'):
          e = _Member(e, name.name);
        default:
          throw RuleUnsupported('成员 .$name');
      }
    }
  }

  RuleExpr primary() {
    final t = peek;
    _i++;
    return switch (t) {
      _Lit(:final value) => _Literal(value),
      _Ref(:final key) => _Var(key),
      _Op(op: '(') => () {
          final e = or();
          _expect(')');
          return e;
        }(),
      null => throw const RuleUnsupported('表达式不完整'),
      _ => throw RuleUnsupported('「$t」'),
    };
  }
}

/// 控件值在表达式里的样子，抄自网页 `getResult` 的换算：单选、下拉（Select）、
/// 运算取 `value`；复选取各项的 `value`；国家地区取各项的 `name`；别的原样。
Object? ruleValueOf(String key, Object? raw) {
  switch (key.split('_').first) {
    case 'Checkbox':
      return raw is List ? [for (final e in raw) e is Map ? e['value'] : e] : <Object?>[];
    case 'Count' || 'Select' || 'Radio':
      // JavaScript 里数组也是对象，取 `.value` 得 undefined，换成空串。
      if (raw is Map) return raw['value'] ?? '';
      if (raw is List) return '';
      return raw ?? '';
    case 'CountryV2':
      return raw is List ? [for (final e in raw) e is Map ? e['name'] : e] : <Object?>[];
    default:
      return raw;
  }
}

/// 一条显隐规则（`dShowHide`）：若干条件，每个条件配一组动作。
///
/// 网页的执行方式（`countResult`／`setStatus`）：按 `controls` 的顺序逐个看，
/// 条件成立的就把它的动作套到所列控件上——`isShow`、`isRequired` 为 2 表示不改，
/// `isEmpty` 为 1 表示清空为初始值；同一个控件被后面成立的条件再改，以后面的
/// 为准。「默认」条件的表达式是 `true`，排在最前，相当于初始状态。
///
/// 规则控件自己只读时（查看已提交的表单）网页不执行规则；见 [HallFormParse]。
class ShowHideRule {
  ShowHideRule._(this.key, this._steps);

  final String key;
  final List<_Step> _steps;

  /// 解析规则控件的 `attr.data`。表达式用了不支持的写法抛 [RuleUnsupported]。
  factory ShowHideRule.parse(String key, Map<String, dynamic> data) {
    final raw = data['conditions'];
    // 条件表有时是对象（键是 conkey），有时是数组（下标即 conkey）。
    final conditions = <String, String>{
      if (raw is Map)
        for (final MapEntry(:key, :value) in raw.entries) '$key': '${(value as Map)['expression'] ?? ''}'
      else if (raw is List)
        for (final (i, value) in raw.indexed) '$i': '${(value as Map)['expression'] ?? ''}',
    };
    final steps = <_Step>[];
    for (final c in data['controls'] as List) {
      final control = c as Map;
      final expression = conditions['${control['conkey']}'] ?? '';
      // 网页对没有表达式的条件直接跳过。
      if (expression.trim().isEmpty) continue;
      // 没有动作的条件，`setInfo` 是空数组（PHP 把空对象编成了 `[]`）。
      final set = switch (control['setInfo']) {
        final Map map => map,
        List(isEmpty: true) => null,
        final other => throw FormatException('显隐规则 $key 的 setInfo 是 ${other.runtimeType}'),
      };
      if (set == null) continue;
      // 网页写的是 `2!=t.isShow&&(status.isshow=!!t.isShow)`：只有 2 表示不改，
      // 缺省（undefined）等于「否」。
      int? flag(String name) => switch (set[name]) {
            2 || '2' => null,
            null => 0,
            final v => jsNumber(v).toInt(),
          };
      steps.add(_Step(
        when: parseRule(expression),
        show: switch (flag('isShow')) { null => null, final v => v == 1 },
        required: switch (flag('isRequired')) { null => null, final v => v == 1 },
        clear: '${set['isEmpty']}' == '1',
        targets: [for (final p in set['plugins'] as List) '$p'],
      ));
    }
    return ShowHideRule._(key, steps);
  }

  /// 读了哪些控件：这些变了才需要重算。
  Set<String> get reads => {for (final s in _steps) ...s.when.reads};

  /// 在 [scope] 下套用，结果写进 [effects]（同一张表的多条规则共用一份，后套用的
  /// 覆盖先套用的）。
  void apply(RuleScope scope, Map<String, FieldEffect> effects) {
    for (final step in _steps) {
      if (!ruleHolds(step.when, scope)) continue;
      for (final target in step.targets) {
        final before = effects[target] ?? const FieldEffect();
        effects[target] = FieldEffect(
          show: step.show ?? before.show,
          required: step.required ?? before.required,
          // 清空跟着最后一个成立的条件走：先被「默认」隐藏并清空、又被后面的条件
          // 显示出来的栏，不该再清空。
          clear: step.clear,
        );
      }
    }
  }
}

class _Step {
  const _Step({required this.when, required this.show, required this.required, required this.clear, required this.targets});

  final RuleExpr when;
  final bool? show;
  final bool? required;
  final bool clear;
  final List<String> targets;
}

/// 规则对一个控件的作用。null 表示规则没有改这一项。
class FieldEffect {
  const FieldEffect({this.show, this.required, this.clear = false});

  final bool? show;
  final bool? required;

  /// 隐藏时要清空成初始值（`isEmpty`）。
  final bool clear;
}
