/// 写应用时试跑用的能力：只读的真调（看得到真实数据才写得对），会改东西的一律拦下记一笔。
///
/// 存储（stored 背后的 store.*）换成内存里的一份，试跑不碰正式数据；同一次制作里
/// 多次试跑共用，模拟「上次存下的」。
library;

import 'dart:convert';

import '../../capabilities/capability.dart';
import '../../capabilities/registry.dart';

class StudioSandbox {
  StudioSandbox(this.registry, {required this.appId});

  final CapabilityRegistry registry;
  final String appId;

  final _store = <String, Object?>{};

  /// 试跑存下的数据（看用，不能改）。
  Map<String, Object?> get stored => Map.unmodifiable(_store);

  /// 一次制作里试跑最多调几次模型（工具来回的几轮算一次）。
  static const aiLimit = 10;
  var _aiCalls = 0;

  /// 拦下的调用，`名字 参数`。每次试跑前清空。
  final blocked = <String>[];

  /// 浏览器里录下的回应（见 WebDevtool.replay）：试跑时 fetch 不联网，录到过同一个请求的
  /// 拿它回答。参数是方法、地址、请求体的文本。
  Map<String, Object?>? Function(String method, String url, String? body)? replay;

  late final _caller = _StudioCaller(appId, {for (final c in registry.all) c.scope});

  Future<Object?> call(String name, Object? args) async {
    final map = switch (args) {
      final Map<Object?, Object?> m => m.cast<String, Object?>(),
      _ => const <String, Object?>{},
    };
    switch (name.split('@').first) {
      case 'store.get':
        return _copy(_store[map['key']]);
      case 'store.set':
        final key = map['key']! as String;
        // SDK 记「已经发过哪些通知、交过哪版磁贴和对外数据」的键：试跑时这些都被拦下了，
        // 记下来下一次试跑会以为真发过（多出 notify.cancel 之类）。
        if (_effectKeys.contains(key)) return null;
        _store[key] = _copy(map['value']);
        return null;
      case 'store.delete':
        _store.remove(map['key']);
        return null;
      case 'store.keys':
        return [..._store.keys];
      case 'clock.wake':
        // 试跑不排真的叫醒。
        return null;
      case 'media.pick':
        // 试跑没人选图：当作用户取消。
        blocked.add('media.pick（试跑时当作用户取消）');
        return const [];
      case 'net.fetch':
        // 试跑不联网：不知道请求有没有副作用，又是以用户身份访问学校系统。浏览器里录到过
        // 同一个请求的，拿录下的回应回答。
        final url = '${map['url']}';
        final method = '${map['method'] ?? 'GET'}'.toUpperCase();
        final body = switch (map['body']) {
          final String b64 => _text(b64),
          _ => null,
        };
        if (replay?.call(method, url, body) case final r?) {
          blocked.add('fetch $method $url（用的是浏览器里录下的回应）');
          return r;
        }
        blocked.add('fetch $method $url');
        throw CapabilityError(
          CapabilityError.denied,
          '试跑时不联网（$url）。先用 rucgo web 在网页上走一遍发出同样的请求，试跑就能用录下的回应；装到手机上会真的联网',
        );
      case 'ai.generate':
        if (++_aiCalls > aiLimit) {
          throw const CapabilityError(CapabilityError.limited, '试跑时最多调 $aiLimit 次模型，够看效果了');
        }
    }
    final capability = registry.lookup(name);
    if (capability.consequence == Consequence.read) {
      return registry.call(name, args, _caller);
    }
    var shown = args == null ? '' : ' ${jsonEncode(args)}';
    if (shown.length > 160) shown = '${shown.substring(0, 159)}…';
    blocked.add('${capability.id}$shown');
    return null;
  }

  static const _effectKeys = {r'$notify', r'$tile', r'$views'};

  static String? _text(String b64) {
    try {
      return utf8.decode(base64Decode(b64));
    } on FormatException {
      return null;
    }
  }

  static Object? _copy(Object? v) => v == null ? null : jsonDecode(jsonEncode(v));
}

class _StudioCaller implements CapabilityCaller {
  _StudioCaller(String appId, this.scopes) : id = 'studio:$appId';

  @override
  final String id;

  @override
  String get name => '制作中的应用';

  @override
  final Set<String> scopes;

  /// 只读能力用不到确认；万一走到这里一律不答应。
  @override
  Future<bool> confirm(Capability capability, String summary) async => false;
}
