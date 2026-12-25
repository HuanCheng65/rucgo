/// store.*：每个调用方一份本机键值库，值是任意 JSON。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../capability.dart';

/// 按调用方分开的 JSON 文件。写入先写临时文件再改名，断电不会留下半个文件。
class CallerStores {
  CallerStores(this._root);

  /// 放各调用方文件夹的目录，如应用支持目录下的 capabilities/。
  final Future<Directory> Function() _root;
  final _cache = <String, Map<String, Object?>>{};
  final _loading = <String, Future<Map<String, Object?>>>{};

  /// 本 isolate 里每次写（改完内存里那份、写盘之前）：哪个调用方、改完的整个库。
  /// 应用改 App 的那份（只画 wrap，见 lib/plugins/miniapp_plugin.dart）靠它跟上后台那份存的数据。
  static final changes = StreamController<(String caller, Map<String, Object?> data)>.broadcast();
  final _writing = <String, Future<void>>{};

  /// 编号当文件夹名用。
  static String safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

  Future<File> _file(String caller) async {
    final dir = Directory('${(await _root()).path}/${safe(caller)}');
    await dir.create(recursive: true);
    return File('${dir.path}/store.json');
  }

  /// 头一次读盘时几个请求常常同时来，都等同一次：各读各的话，读得慢的那个会拿旧内容盖掉已经写进去的。
  Future<Map<String, Object?>> read(String caller) async => _cache[caller] ?? await (_loading[caller] ??= _load(caller));

  Future<Map<String, Object?>> _load(String caller) async {
    try {
      final file = await _file(caller);
      return _cache[caller] = file.existsSync() ? (jsonDecode(await file.readAsString()) as Map<String, Object?>) : <String, Object?>{};
    } finally {
      _loading.remove(caller)?.ignore();
    }
  }

  Future<void> write(String caller, void Function(Map<String, Object?> map) change) async {
    final map = await read(caller);
    change(map);
    changes.add((caller, map));
    final text = jsonEncode(map);
    // 同一个调用方的写入排队，后一次覆盖前一次。
    final previous = _writing[caller] ?? Future.value();
    final next = previous.then((_) async {
      final file = await _file(caller);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(file.path);
    });
    _writing[caller] = next;
    await next;
  }
}

/// 每个调用方最多存多少字节（序列化后）。
const storeLimitBytes = 2 * 1024 * 1024;

List<Capability> storeCapabilities(CallerStores stores) => [
      Capability(
        name: 'store.get',
        version: 1,
        consequence: Consequence.read,
        scope: 'store',
        description: '读一个键的值，没有就是 null。',
        run: (caller, args) async => (await stores.read(caller.id))[args.need<String>('key')],
      ),
      Capability(
        name: 'store.set',
        version: 1,
        consequence: Consequence.local,
        scope: 'store',
        description: '写一个键，值是任意 JSON。',
        run: (caller, args) async {
          final key = args.need<String>('key');
          final value = args['value'];
          final size = jsonEncode(await stores.read(caller.id)).length + jsonEncode(value).length;
          if (size > storeLimitBytes) throw const CapabilityError(CapabilityError.limited, '存储超过 2 MB');
          await stores.write(caller.id, (m) => m[key] = value);
          return null;
        },
      ),
      Capability(
        name: 'store.delete',
        version: 1,
        consequence: Consequence.local,
        scope: 'store',
        description: '删一个键。',
        run: (caller, args) async {
          final key = args.need<String>('key');
          await stores.write(caller.id, (m) => m.remove(key));
          return null;
        },
      ),
      Capability(
        name: 'store.keys',
        version: 1,
        consequence: Consequence.read,
        scope: 'store',
        description: '列出全部键。',
        run: (caller, args) async => (await stores.read(caller.id)).keys.toList(),
      ),
    ];
