/// 列表服务（[ListMethod]）开放给迷你应用：往里加自己的几项（provide）、改别人给的（after）。
///
/// 列表是当场读的，应用的函数却在后台那份里跑、过一会儿才有结果。所以这里替它存着上一次的结果：
/// 读列表时先给手上有的，同时叫应用算新的，算好了通知读的地方重读。
///
/// 应用算出错，那一份输入就不再叫它；之后每读一次报一次错，由内核照常计数、停用。
library;

import 'dart:async';
import 'dart:convert';

import 'js_plugin.dart';
import 'kernel.dart';

class JsListCodec<A, T> implements JsHookCodec {
  JsListCodec({required this.method, required this.encodeArgs, required this.encodeItem, required this.decodeItem});

  @override
  final ListMethod<A, T> method;

  final Object? Function(A args) encodeArgs;

  /// 一项编成 JSON。`id` 由这里填成 [ListMethod.id]，不用写。
  final Map<String, Object?> Function(T item) encodeItem;

  /// 应用交回的一项。[app] 是哪个应用（`app:编号`）。
  ///
  /// [original] 是被改的那一项：不许应用改的字段照它写回去，要注明是谁改的也在这里填。
  /// 为空时是应用自己加的，编号前缀与来源由这里写，不收应用写的。
  final T Function(Map<String, Object?> json, T? original, String app) decodeItem;

  @override
  bool get kept => true;

  /// 一个应用一次最多加几项。
  static const maxProvided = 200;

  final _running = <Future<void>>{};

  /// 等正在算的都算完，再读就是最新的。只读一次、等不了下一次通知的地方用；[limit] 到了不再等。
  Future<void> settled({Duration limit = const Duration(seconds: 3)}) async {
    if (_running.isNotEmpty) await Future.wait([..._running]).timeout(limit, onTimeout: () => const []);
  }

  final _waiting = Expando<bool>();

  /// [given] 是应用给的一份（[Kernel.given] 读出来的）：应用正在算新的，这是上一次的，或者还没有。
  bool waiting(List<T> given) => _waiting[given] ?? false;

  Map<String, Object?> _encode(T item) => {...encodeItem(item), 'id': method.id(item)};

  @override
  void Function() registerRemote(PluginScope scope, String kind, String app, JsRemoteCall call) {
    final cache = _Snapshots(() => scope.changed(method), _running);
    switch (kind) {
      case 'provide':
        scope.contribute<A, T>(method, (a) {
          final args = encodeArgs(a);
          final got = cache.read(jsonEncode(args), '', () async {
            final items = [for (final item in _items(await call(args, null))) decodeItem(item, null, app)];
            if (items.length > maxProvided) throw FormatException('${method.name} 一次最多给 $maxProvided 项');
            return items;
          });
          final given = got == null ? <T>[] : got.value.cast<T>() as List<T>;
          if (got == null || !got.fresh) _waiting[given] = true;
          return given;
        });
      case 'after':
        scope.interceptSync<A, List<T>>(method, (a, next) {
          final inner = next(a);
          final args = encodeArgs(a);
          final json = {for (final item in inner) method.id(item): _encode(item)};
          final texts = {for (final e in json.entries) e.key: jsonEncode(e.value)};
          final got = cache.read(jsonEncode(args), jsonEncode([...texts.values]), () async {
            final byId = {for (final item in inner) method.id(item): item};
            final out = <T>[];
            final seen = <String>{};
            for (final item in _items(await call(args, [...json.values]))) {
              final id = item['id'];
              final original = byId[id];
              if (original == null) throw FormatException('${method.name} 里没有 id 是 $id 的一项；要加新的用 provide');
              if (!seen.add(id! as String)) throw FormatException('${method.name} 交回了两项 $id');
              out.add(jsonEncode(item) == texts[id] ? original : decodeItem(item, original, app));
            }
            return _Changed<T>(texts, {for (final item in out) method.id(item): item}, out);
          });
          if (got == null) return inner;
          final changed = got.value as _Changed<T>;
          if (got.fresh) return changed.items;
          // 列表刚变过、应用还没算完：没变的几项照它上次改的，新的、变了的先照原样。
          return [
            for (final item in inner)
              if (changed.input[method.id(item)] != texts[method.id(item)])
                item
              else
                ?changed.output[method.id(item)],
          ];
        });
      default:
        throw PolicyError('${method.name} 只能用 provide / after（$kind）');
    }
    return cache.expire;
  }

  static Iterable<Map<String, Object?>> _items(Object? json) =>
      (json! as List<Object?>).map((x) => (x! as Map).cast<String, Object?>());
}

/// after 一次的结果：给它的每一项（编号 → 那时的 JSON）、交回的每一项。
class _Changed<T> {
  _Changed(this.input, this.output, this.items);

  final Map<String, String> input;
  final Map<String, T> output;
  final List<T> items;
}

/// 按参数各存一份上次的结果。
class _Snapshots {
  _Snapshots(this.onChanged, this.computing);

  /// 正在算的，见 [JsListCodec.settled]。
  final Set<Future<void>> computing;

  /// 参数各种各样（翻到哪周问哪周），只留最近用到的几份。
  static const _capacity = 16;

  final void Function() onChanged;
  final _slots = <String, _Slot>{};

  /// 每过期一次加一：之前算的都不算数了。
  var _epoch = 0;

  /// 应用存的东西变了：手上的结果先用着，下次读时重算。
  void expire() => _epoch++;

  /// 手上的结果，还没有过是 null。[input] 与算它时不同、或者过期了，就叫 [compute] 重算。
  ({dynamic value, bool fresh})? read(String key, String input, Future<Object?> Function() compute) {
    final slot = _slots[key] = _slots.remove(key) ?? _Slot();
    if (_slots.length > _capacity) _slots.remove(_slots.keys.first);
    final want = (input, _epoch);
    if (slot.done != want && slot.running == null) {
      slot.running = want;
      late final Future<void> run;
      run = _compute(slot, want, compute).whenComplete(() => computing.remove(run));
      computing.add(run);
    }
    final fresh = slot.done == want;
    if (fresh) {
      if (slot.error case final error?) throw error;
    }
    return switch (slot.value) {
      (final value,) => (value: value, fresh: fresh),
      null => null,
    };
  }

  Future<void> _compute(_Slot slot, (String, int) want, Future<Object?> Function() compute) async {
    try {
      slot.value = (await compute(),);
      slot.error = null;
    } on Object catch (e) {
      slot.error = e;
    }
    slot
      ..done = want
      ..running = null;
    onChanged();
  }
}

class _Slot {
  (Object?,)? value;
  Object? error;
  (String, int)? done;
  (String, int)? running;
}
