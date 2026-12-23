/// 写应用时试跑用的能力：只读的真调（看得到真实数据才写得对），会改东西的一律拦下记一笔。
///
/// 存储（stored 背后的 store.*）换成内存里的一份，试跑不碰正式数据；同一次制作里
/// 多次试跑共用，模拟「上次存下的」。
///
/// fetch 照「核对动作，不核对请求」：GET、HEAD 真的发；别的方法只在模型的一步动作里
/// （预览里点按钮、设值、调接口，见 [acting]）、那一步核对通过时才真的发；其余用浏览器里
/// 录下的回应回答，并列出浏览器当时带了、应用没带的请求头。
library;

import 'dart:convert';

import '../../capabilities/permissions.dart';
import '../../capabilities/capability.dart';
import '../../capabilities/general/files.dart';
import '../../capabilities/registry.dart';
import '../../plugins/hook_trial.dart' show HookTrial;
import '../../plugins/miniapp_plugin.dart' show MiniAppHookCalls;
import '../engine.dart' show MiniAppHost;

class StudioSandbox {
  StudioSandbox(this.registry, {required this.appId});

  final CapabilityRegistry registry;
  final String appId;

  final _store = <String, Object?>{};

  /// 试跑存下的数据（看用，不能改）。
  Map<String, Object?> get stored => Map.unmodifiable(_store);

  /// 试跑写下的文件，同样只在内存里。
  final files = MemoryFileArea();
  late final _fileCalls = {for (final c in fileCapabilities((_) => files)) c.name: c};

  /// 一次制作里试跑最多调几次模型（工具来回的几轮算一次）。
  static const aiLimit = 10;
  var _aiCalls = 0;

  /// 拦下的调用，`名字 参数`。每次试跑前清空。
  final blocked = <String>[];

  /// 浏览器里录下的回应（见 WebDevtool.replay）：不能真的发的请求，录到过同一个的拿它
  /// 回答。参数是方法、地址、请求体的文本。
  Replayed? Function(String method, String url, String? body)? replay;

  /// 应用在 app.json 里声明的权限（net:、school: 定了能访问哪些主机）。为空时 fetch 不联网，
  /// 只用录下的回应。
  Iterable<String> Function()? declared;

  /// 为真时 fetch 不联网，只用录下的回应（rucgo run 跑脚本）。
  bool offline = false;

  /// 模型正在做的一步动作（预览里点按钮、设值、调接口）。这一步里 GET 以外的请求先拿它
  /// 核对：交回空是放行，否则是没放行的理由。同一步只核对一次，由设它的那边记住结果。
  Future<String?> Function()? acting;

  late final _caller = _StudioCaller(appId, {for (final c in registry.all) c.scope});

  /// 在 [host] 里试跑应用的 after / before / provide。
  HookTrial trial(MiniAppHost host) => HookTrial(
    app: appId,
    call: (index, args, result) => MiniAppHookCalls.call(
      _caller.id,
      (call) => host.action('hook:$index\n${jsonEncode({'call': call, 'args': args, 'result': result})}'),
    ),
  );

  /// 跑 [body]，跑完把试跑存下的数据恢复成之前的：试跑 after 时应用可能记下一件假设的事。
  Future<T> keepingStore<T>(Future<T> Function() body) async {
    final before = _copy(_store)! as Map;
    final written = files.snapshot();
    try {
      return await body();
    } finally {
      _store
        ..clear()
        ..addAll(before.cast<String, Object?>());
      files.restore(written);
    }
  }

  Future<Object?> call(String name, Object? args) async {
    final map = switch (args) {
      final Map<Object?, Object?> m => m.cast<String, Object?>(),
      _ => const <String, Object?>{},
    };
    if (_fileCalls[name.split('@').first] case final file?) return file.run(_caller, map);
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
      case 'plugin.return':
        MiniAppHookCalls.answer(_caller.id, (map['call']! as num).toInt(), map['ok'] == true, map['value']);
        return null;
      case 'clock.wake':
        // 试跑不排真的叫醒。
        return null;
      case 'media.pick':
        // 试跑没人选图：当作用户取消。
        blocked.add('media.pick（试跑时当作用户取消）');
        return const [];
      case 'net.fetch':
        return _fetch(name, map);
      case 'ai.generate':
        if (++_aiCalls > aiLimit) {
          throw const CapabilityError(CapabilityError.limited, '试跑时最多调 $aiLimit 次模型，够看效果了');
        }
    }
    final capability = registry.lookup(name);
    // 权限没写进 app.json 的，试跑时就报出来。别的声明交付前核对。
    final own = {...?declared?.call()};
    if (own.contains(DeclaredPermissions.strict) && permissionOf(capability.name) != null) {
      if (undeclared(capability, null, own) case final why?) throw CapabilityError(CapabilityError.denied, why);
    }
    // 用户在哪不拿来试跑，免得交给写应用的模型。
    if (_sampleLocation(capability.name, map) case final sample?) {
      blocked.add('${capability.id}（试跑时用样例位置：立德楼旁边）');
      return sample;
    }
    if (capability.consequence == Consequence.read) {
      return registry.call(name, args, _caller);
    }
    var shown = args == null ? '' : ' ${jsonEncode(args)}';
    if (shown.length > 160) shown = '${shown.substring(0, 159)}…';
    blocked.add('${capability.id}$shown');
    return null;
  }

  static Map<String, Object?>? _sampleLocation(String name, Map<String, Object?> args) {
    const here = {'id': 'lide', 'name': '立德楼', 'category': '教学楼', 'meters': 50};
    return switch (name) {
      'location.here' => {'onCampus': true, 'place': here, 'nearby': [here], 'precise': true},
      'location.distance' => {
        'place': {'id': 'sample', 'name': '${args['to']}', 'category': '教学楼'},
        'meters': 450,
        'minutes': 8,
      },
      'location.coordinates' => {'lng': 116.3105, 'lat': 39.9705, 'accuracy': 20},
      _ => null,
    };
  }

  static const _effectKeys = {r'$notify', r'$tile', r'$views'};

  Future<Object?> _fetch(String id, Map<String, Object?> map) async {
    final url = '${map['url']}';
    final method = '${map['method'] ?? 'GET'}'.toUpperCase();
    String? refused;
    final declared = this.declared;
    if (!offline && declared != null) {
      // 只读的直接发；会改东西的，只有模型的一步动作核对通过了才发。
      if (method == 'GET' || method == 'HEAD') return _real(id, map, declared());
      if (acting case final acting?) {
        refused = await acting();
        if (refused == null) return _real(id, map, declared());
      }
    }
    final body = switch (map['body']) {
      final String b64 => _text(b64),
      _ => null,
    };
    final why = offline
        ? 'rucgo run 不联网'
        : refused ?? '这个请求不是在你点、设值、调接口的那一步里发的，$method 请求试跑时不联网';
    if (replay?.call(method, url, body) case final r?) {
      final missing = missingHeaders(r.headers, (map['headers'] as List<Object?>?) ?? const []);
      blocked.add('fetch $method $url（$why，用的是浏览器里录下的回应'
          '${missing.isEmpty ? '' : '；浏览器当时还带了 ${missing.join('、')}，应用没带，装到手机上服务器可能不认'}）');
      return r.response;
    }
    blocked.add('fetch $method $url（$why）');
    throw CapabilityError(
      CapabilityError.denied,
      '$why（$url）。要看回应：在预览里点那个按钮让请求在核对过的那一步里发，或者先用 rucgo web 在网页上走一遍发出同样的请求，'
      '试跑就能用录下的回应；装到手机上会真的联网',
    );
  }

  /// 以应用自己的身份（app.json 里声明的主机）真的发。
  Future<Object?> _real(String id, Map<String, Object?> map, Iterable<String> declared) =>
      registry.call(id, map, _StudioCaller(appId, {..._caller.scopes, ...declared}));

  /// 浏览器带了、应用没带的请求头（`名字: 值`），以及两边不一样的 Content-Type。系统自己
  /// 会加的（Cookie、User-Agent、连接层的）不算。
  static List<String> missingHeaders(Map<String, String> browser, List<Object?> sent) {
    final mine = <String, String>{
      for (final pair in sent)
        if (pair case [final String name, final String value]) name.toLowerCase(): value,
    };
    final out = <String>[];
    for (final MapEntry(:key, :value) in browser.entries) {
      final name = key.toLowerCase();
      if (_automatic.contains(name) || name.startsWith('sec-') || name.startsWith(':')) continue;
      // Android 的 WebView 自己在页面请求上带包名，不是网页要的。
      if (name == 'x-requested-with' && value.toLowerCase() != 'xmlhttprequest') continue;
      // 浏览器默认的 Accept 不算；接口要 JSON 时才有用。
      if (name == 'accept' && !value.contains('json')) continue;
      final shown = '$key: ${_short(name, value)}';
      if (!mine.containsKey(name)) {
        out.add(shown);
      } else if (name == 'content-type' && mine[name]!.split(';').first.trim() != value.split(';').first.trim()) {
        out.add('$shown（应用发的是 ${mine[name]}）');
      }
    }
    return out;
  }

  /// 系统自己会加、应用不用管的请求头。
  static const _automatic = {
    'cookie', 'cookie2', 'user-agent', 'accept-encoding', 'accept-language', 'connection', 'keep-alive', 'host',
    'content-length', 'upgrade-insecure-requests', 'cache-control', 'pragma', 'priority', 'dnt',
  };

  /// 看着像凭据的头只露个开头。
  static String _short(String name, String value) {
    if (RegExp('auth|token|key|session|secret').hasMatch(name)) {
      return value.length <= 8 ? '…' : '${value.substring(0, 6)}…';
    }
    return value.length <= 80 ? value : '${value.substring(0, 79)}…';
  }

  static String? _text(String b64) {
    try {
      return utf8.decode(base64Decode(b64));
    } on FormatException {
      return null;
    }
  }

  static Object? _copy(Object? v) => v == null ? null : jsonDecode(jsonEncode(v));
}

/// app.json 的文本里声明的，交给能力层核对的样子；写错或没写时为空。
List<String> appScopes(String? appJson) {
  if (appJson == null) return const [];
  try {
    return switch (jsonDecode(appJson)) {
      final Map<String, Object?> json => [...DeclaredPermissions.of(json).granted],
      _ => const [],
    };
  } on FormatException {
    return const [];
  }
}

/// 浏览器里录下的一次请求：回应（net.fetch 交给应用的样子）和浏览器当时带的请求头。
typedef Replayed = ({Map<String, Object?> response, Map<String, String> headers});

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
