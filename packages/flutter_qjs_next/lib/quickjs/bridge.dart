/// RUCGo：插件调用时 Dart 与 JS 之间的数据传递（数据格式见 cxx/bridge.cpp 开头）。
///
/// 一次调用只拷一段连续内存进去；JS 读到哪个字段才造哪个值。交回来时没动过的对象是
/// 一个编号，[JsBridge] 直接给回传进去的那个对象，所以收到的东西要当只读的用。
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'ffi.dart';

const _null = 0, _false = 1, _true = 2, _int = 3, _double = 4, _str8 = 5, _str16 = 6;
const _shaped = 7, _list = 8, _dict = 9, _keyed = 10, _json8 = 11, _json16 = 12, _ref = 16, _ref2 = 17, _patch = 18, _absent = 20;

/// 键的一种排列。同一形状的对象共用键，每份数据只写值。
class _Shape {
  _Shape(this.parent, this.key, this.depth);

  final _Shape? parent;
  final String key;
  final int depth;
  final _children = <String, _Shape>{};

  // 上一次走的那条：一列同样的对象每次都走这里，不查表。
  String? _lastKey;
  _Shape? _last;

  /// 在引擎那边的编号；null 还没登记，-1 登记不了（键表满了）。
  int? native;

  static final root = _Shape(null, '', 0);
  static var _count = 0;

  /// 满了返回 null。
  _Shape? child(String k) {
    if (identical(k, _lastKey)) return _last;
    var c = _children[k];
    if (c == null) {
      if (_count >= 4096) return null;
      _count++;
      c = _children[k] = _Shape(this, k, depth + 1);
    }
    _lastKey = k;
    return _last = c;
  }

  int get id => native ??= _register();

  /// JS 对象把 '12' 这样的键排在最前面；带这种键的不走形状，交给普通对象去排。
  static final _index = RegExp(r'^\d+$');

  int _register() {
    for (_Shape s = this; s.depth > 0; s = s.parent!) {
      if (_index.hasMatch(s.key)) return -1;
    }
    return using((arena) {
      final keys = arena<Uint32>(depth + 1);
      for (_Shape s = this; s.depth > 0; s = s.parent!) {
        final b = utf8.encode(s.key);
        final p = arena<Uint8>(b.length + 1);
        p.asTypedList(b.length).setAll(0, b);
        final k = _bridgeKey(p, b.length);
        if (k < 0) return -1;
        keys[s.depth - 1] = k;
      }
      return _bridgeShape(keys, depth);
    });
  }
}

/// 把一份 JSON 形状的值写成一段字。反复用同一块内存。
class _Writer {
  var _p = malloc<Uint32>(1024);
  late Uint32List _w = _p.asTypedList(1024);
  var _n = 0;
  var _depth = 0;

  /// 按编号排的对象，JS 交回编号时用它找回原物。
  List<Object?> objects = [];

  final _scratch = Float64List(1);
  late final _scratchWords = _scratch.buffer.asUint32List();

  static const _maxDepth = 200;

  // 里面有要靠 toJson 转的对象。
  var _custom = false;

  void write(Object? value) {
    _start(value);
    // JS 没动过的对象会原样交回；里面不能有 JSON 以外的东西，所以先整份转成 JSON 的样子。
    if (_custom) _start(jsonDecode(jsonEncode(value)));
  }

  void _start(Object? value) {
    _n = 2;
    _depth = 0;
    _custom = false;
    objects = [];
    _value(0, value);
  }

  int _take(int words) {
    final at = _n;
    _n += words;
    if (_n > _w.length) {
      var c = _w.length * 2;
      while (c < _n) {
        c *= 2;
      }
      final p = malloc<Uint32>(c);
      _w = p.asTypedList(c)..setRange(0, at, _w);
      malloc.free(_p);
      _p = p;
    }
    return at;
  }

  void _cell(int at, int tag, int payload) {
    _w[at] = tag;
    _w[at + 1] = payload;
  }

  void _string(int at, String s) {
    final len = s.length;
    // 先按单字节写，碰到放不下的字再整串改成双字节。
    final p = _take(1 + ((len + 3) >> 2));
    final w = _w;
    w[p] = len;
    var word = 0, seen = 0, i = 0, o = p + 1;
    for (; i < len; i++) {
      final c = s.codeUnitAt(i);
      seen |= c;
      if (seen > 0xff) break;
      word |= c << ((i & 3) << 3);
      if (i & 3 == 3) {
        w[o++] = word;
        word = 0;
      }
    }
    if (i == len) {
      if (i & 3 != 0) w[o] = word;
      _cell(at, _str8, p);
      return;
    }
    _n = p;
    _take(1 + ((len + 1) >> 1));
    final v = _w;
    v[p] = len;
    o = p + 1;
    for (i = 0; i + 1 < len; i += 2) {
      v[o++] = s.codeUnitAt(i) | s.codeUnitAt(i + 1) << 16;
    }
    if (i < len) v[o] = s.codeUnitAt(i);
    _cell(at, _str16, p);
  }

  void _value(int at, Object? v) {
    if (v == null) {
      _cell(at, _null, 0);
    } else if (v is String) {
      _string(at, v);
    } else if (v is int) {
      if (v >= -0x80000000 && v <= 0x7fffffff) {
        _cell(at, _int, v);
      } else {
        _number(at, v.toDouble());
      }
    } else if (v is bool) {
      _cell(at, v ? _true : _false, 0);
    } else if (v is double) {
      _number(at, v);
    } else {
      if (++_depth > _maxDepth) throw JsonCyclicError(v);
      if (v is Map) {
        _map(at, v);
      } else if (v is List) {
        final n = v.length;
        final p = _take(1 + n * 2);
        _w[p] = n;
        _cell(at, _list, p);
        for (var i = 0; i < n; i++) {
          _value(p + 1 + i * 2, v[i]);
        }
      } else {
        _custom = true;
        // 与 jsonEncode 一样，认得 toJson 的对象。
        final Object? json;
        try {
          json = (v as dynamic).toJson();
        } on NoSuchMethodError catch (e) {
          throw JsonUnsupportedObjectError(v, cause: e);
        }
        _value(at, json);
      }
      _depth--;
    }
  }

  void _number(int at, double v) {
    _scratch[0] = v;
    final p = _take(2);
    _w[p] = _scratchWords[0];
    _w[p + 1] = _scratchWords[1];
    _cell(at, _double, p);
  }

  void _map(int at, Map<dynamic, dynamic> m) {
    final n = m.length;
    if (n <= 32) {
      final before = _n, known = objects.length;
      final p = _take(2 + n * 2);
      objects.add(m);
      _Shape? s = _Shape.root;
      var c = p + 2;
      for (final e in m.entries) {
        s = s!.child(e.key as String);
        if (s == null) break;
        _value(c, e.value);
        c += 2;
      }
      final id = s?.id ?? -1;
      if (id >= 0) {
        _w[p] = id;
        _w[p + 1] = known;
        _cell(at, _shaped, p);
        return;
      }
      _n = before;
      objects.length = known;
    }
    // 键多的多半是按编号存的表，键写在数据里。
    final p = _take(1 + n * 4);
    _w[p] = n;
    _cell(at, _dict, p);
    var c = p + 1;
    for (final e in m.entries) {
      _string(c, e.key as String);
      _value(c + 2, e.value);
      c += 4;
    }
  }
}

/// 一次调用读过什么：根对象的字段名（[args] 为 null 表示读过全部）、有没有读里面一层的结果、
/// 有没有读时间或随机数。
class JsReads {
  const JsReads({required this.args, required this.result, required this.pure});

  final List<String>? args;
  final bool result;
  final bool pure;
}

/// 同步的一次调用给出的东西；异步的 [done] 为假，结果从 [JsBridge.poll] 来。
typedef JsBridgeReply = ({bool done, Object? value, JsReads? reads});

sealed class JsBridgeMessage {
  const JsBridgeMessage(this.call);

  final int call;
}

class JsBridgeDone extends JsBridgeMessage {
  const JsBridgeDone(super.call, this.value, this.reads);

  final Object? value;
  final JsReads reads;
}

class JsBridgeFailed extends JsBridgeMessage {
  const JsBridgeFailed(super.call, this.error);

  final String error;
}

/// 处理函数调了 next。
class JsBridgeNext extends JsBridgeMessage {
  const JsBridgeNext(super.call, this.args);

  final Object? args;
}

/// 处理函数抛了错（或超时被中断）。
class JsBridgeException implements Exception {
  const JsBridgeException(this.message);

  final String message;

  @override
  String toString() => message;
}

final class _Message extends Struct {
  @Int32()
  external int kind;
  @Uint32()
  external int call;
  external Pointer<Uint32> data;
  @Uint32()
  external int words;
  @Uint32()
  external int read;
  @Uint32()
  external int all;
  @Uint32()
  external int touched;
  @Uint32()
  external int pure;
}

/// 处理函数的四种接法，与 JS 那边 `__run` 的 kind 对应。
abstract final class JsHookKind {
  static const intercept = 0, after = 1, before = 2, wrap = 3;
}

class _Pending {
  _Pending(this.args, this.first, this.second);

  final Object? args;
  List<Object?> first, second;
}

/// 一个 context 上的通道。JS 那边要有 `__run(call, handle, kind, args, result)`（同步的结果
/// 交回 `[结果]`，异步交回 `true`，之后调 `__post`）和 `__next(call, ok, value)`。
class JsBridge {
  JsBridge(Pointer<JSContext> context) : _b = _bridgeNew(context) {
    if (_b == nullptr) throw StateError('建不了 JS 数据通道');
  }

  final Pointer<Void> _b;
  final _out = calloc<_Message>();
  final _pending = <int, _Pending>{};

  static final _writer = _Writer();
  static final _keyNames = <int, String>{};

  /// 载入入口之后调一次。
  void bind() {
    if (_bridgeBind(_b) == 0) throw StateError('JS 入口没有载入');
  }

  void dispose() {
    _bridgeFree(_b);
    calloc.free(_out);
  }

  List<Object?> _input(int slot, Object? value) {
    final w = _writer..write(value);
    if (_bridgeInput(_b, slot, w._p, w._n) == 0) throw OutOfMemoryError();
    final objects = w.objects;
    w.objects = const [];
    return objects;
  }

  /// 调一次。[hasResult] 为真时把 [result]（里面一层的结果）也传进去。
  JsBridgeReply call(int id, int handle, int kind, Object? args, {bool hasResult = false, Object? result}) {
    final first = _input(0, args);
    final second = hasResult ? _input(1, result) : const <Object?>[];
    final status = _bridgeCall(_b, id, handle, kind, _out);
    final m = _out.ref;
    if (status == 0) {
      _pending[id] = _Pending(args, first, second);
      return (done: false, value: null, reads: null);
    }
    final value = _Reader(m.data, m.words, first, second).root();
    if (status == 2) throw JsBridgeException('${value ?? '出错了'}');
    return (done: true, value: value, reads: _reads(m, args));
  }

  /// next 给出了结果（[ok] 为假时 [value] 是出错说明）。
  void next(int id, bool ok, Object? value) {
    final p = _pending[id];
    if (p == null) return;
    p.second = _input(1, value);
    _bridgeNext(_b, id, ok ? 1 : 0);
  }

  /// 不再等 [id] 的结果。
  void forget(int id) => _pending.remove(id);

  /// 取一条异步的消息，没有就是 null。
  JsBridgeMessage? poll() {
    while (_bridgePoll(_b, _out) != 0) {
      final m = _out.ref;
      final data = m.data;
      try {
        final id = m.call;
        final p = m.kind == 3 ? _pending[id] : _pending.remove(id);
        if (p == null) continue;
        final value = _Reader(data, m.words, p.first, p.second).root();
        return switch (m.kind) {
          1 => JsBridgeDone(id, value, _reads(m, p.args)),
          2 => JsBridgeFailed(id, '${value ?? '出错了'}'),
          _ => JsBridgeNext(id, value),
        };
      } finally {
        _bridgeRelease(data);
      }
    }
    return null;
  }

  static JsReads _reads(_Message m, Object? args) {
    List<String>? keys;
    if (m.all == 0 && args is Map) {
      keys = [];
      final read = m.read;
      var i = 0;
      for (final k in args.keys) {
        if (read & (1 << i++) != 0) keys.add(k as String);
      }
    }
    return JsReads(args: keys, result: m.touched != 0, pure: m.pure != 0);
  }

  static String _keyName(int id) => _keyNames[id] ??= () {
    final len = calloc<Uint32>();
    final p = _bridgeKeyName(id, len);
    final s = utf8.decode(p.asTypedList(len.value));
    calloc.free(len);
    return s;
  }();
}

class _Reader {
  _Reader(Pointer<Uint32> data, int words, this.first, this.second) : w = data.asTypedList(words);

  final Uint32List w;
  final List<Object?> first, second;
  late final Uint8List _bytes = w.buffer.asUint8List(w.offsetInBytes, w.lengthInBytes);
  late final Uint16List _units = w.buffer.asUint16List(w.offsetInBytes, w.lengthInBytes >> 1);
  late final Float64List _doubles = Float64List(1);
  late final Uint32List _doubleWords = _doubles.buffer.asUint32List();

  Object? root() => _value(0);

  String _string(int tag, int p) {
    final len = w[p];
    if (tag == _str8 || tag == _json8) {
      final at = (p + 1) << 2;
      return String.fromCharCodes(_bytes, at, at + len);
    }
    final at = (p + 1) << 1;
    return String.fromCharCodes(_units, at, at + len);
  }

  Object? _value(int at) {
    final tag = w[at], p = w[at + 1];
    switch (tag) {
      case _null:
        return null;
      case _false:
        return false;
      case _true:
        return true;
      case _int:
        return p.toSigned(32);
      case _double:
        _doubleWords[0] = w[p];
        _doubleWords[1] = w[p + 1];
        final d = _doubles[0];
        // JS 不分整数和小数，整数值照 JSON 的写法当整数（1e21 起 JSON 写成指数，是小数）。
        return d.abs() < 1e18 && d == d.truncateToDouble() ? d.toInt() : d;
      case _str8 || _str16:
        return _string(tag, p);
      case _list:
        final n = w[p];
        return List<dynamic>.generate(n, (i) => _value(p + 1 + i * 2));
      case _keyed:
        final m = <String, dynamic>{};
        for (var c = p + 1, end = c + w[p] * 3; c < end; c += 3) {
          m[JsBridge._keyName(w[c])] = _value(c + 1);
        }
        return m;
      case _dict:
        final m = <String, dynamic>{};
        for (var c = p + 1, end = c + w[p] * 4; c < end; c += 4) {
          m[_string(w[c], w[c + 1])] = _value(c + 2);
        }
        return m;
      case _json8 || _json16:
        return jsonDecode(_string(tag == _json8 ? _str8 : _str16, p));
      case _ref:
        return first[p];
      case _ref2:
        return second[p];
      default:
        final base = (tag == _patch ? first : second)[w[p]]! as Map;
        final m = <String, dynamic>{for (final e in base.entries) e.key as String: e.value};
        for (var c = p + 2, end = c + w[p + 1] * 3; c < end; c += 3) {
          final k = JsBridge._keyName(w[c]);
          if (w[c + 1] == _absent) {
            m.remove(k);
          } else {
            m[k] = _value(c + 1);
          }
        }
        return m;
    }
  }
}

final _bridgeKey = qjsLibrary
    .lookupFunction<Int32 Function(Pointer<Uint8>, Uint32), int Function(Pointer<Uint8>, int)>('jsBridgeKey');
final _bridgeShape = qjsLibrary
    .lookupFunction<Int32 Function(Pointer<Uint32>, Uint32), int Function(Pointer<Uint32>, int)>('jsBridgeShape');
final _bridgeKeyName = qjsLibrary
    .lookupFunction<
      Pointer<Uint8> Function(Uint32, Pointer<Uint32>),
      Pointer<Uint8> Function(int, Pointer<Uint32>)
    >('jsBridgeKeyName');
final _bridgeNew = qjsLibrary
    .lookupFunction<Pointer<Void> Function(Pointer<JSContext>), Pointer<Void> Function(Pointer<JSContext>)>(
      'jsBridgeNew',
    );
final _bridgeBind = qjsLibrary.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
  'jsBridgeBind',
);
final _bridgeFree = qjsLibrary.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
  'jsBridgeFree',
);
final _bridgeInput = qjsLibrary
    .lookupFunction<
      Int32 Function(Pointer<Void>, Int32, Pointer<Uint32>, Uint32),
      int Function(Pointer<Void>, int, Pointer<Uint32>, int)
    >('jsBridgeInput', isLeaf: true);
final _bridgeCall = qjsLibrary
    .lookupFunction<
      Int32 Function(Pointer<Void>, Uint32, Int32, Int32, Pointer<_Message>),
      int Function(Pointer<Void>, int, int, int, Pointer<_Message>)
    >('jsBridgeCall');
final _bridgeNext = qjsLibrary
    .lookupFunction<Void Function(Pointer<Void>, Uint32, Int32), void Function(Pointer<Void>, int, int)>(
      'jsBridgeNext',
    );
final _bridgePoll = qjsLibrary
    .lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<_Message>),
      int Function(Pointer<Void>, Pointer<_Message>)
    >('jsBridgePoll', isLeaf: true);
final _bridgeRelease = qjsLibrary
    .lookupFunction<Void Function(Pointer<Uint32>), void Function(Pointer<Uint32>)>('jsBridgeRelease', isLeaf: true);
