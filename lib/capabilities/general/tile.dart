/// tile.publish：迷你应用交来它的磁贴，各种尺寸各一份界面树。
///
/// 应用跑完一步、磁贴用到的数据变了，SDK 按每种尺寸重算一遍交过来（见 miniapps/sdk
/// 的 tile()）。这里存成文件：「今天」页读的是存下来的那份，不用把应用跑起来；App 没开
/// 着时后台跑出来的也一样存下，下次打开就是新的。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../capability.dart';

/// 存下来的一个应用的磁贴：尺寸（如 `2x2`）对界面树。
class PublishedTile {
  const PublishedTile({required this.sizes, required this.at});

  final Map<String, Map<String, Object?>> sizes;
  final DateTime at;

  /// 这个大小用哪一份：正好有就用它，没有就用放得下的最大一份。
  Map<String, Object?>? forSize(int w, int h) {
    if (sizes['${w}x$h'] case final tree?) return tree;
    Map<String, Object?>? best;
    var area = 0;
    for (final MapEntry(:key, :value) in sizes.entries) {
      final [sw, sh] = key.split('x').map(int.parse).toList();
      if (sw <= w && sh <= h && sw * sh > area) {
        best = value;
        area = sw * sh;
      }
    }
    return best;
  }

  static PublishedTile? decode(String text) {
    final json = jsonDecode(text);
    if (json is! Map<String, Object?>) return null;
    final sizes = json['sizes'];
    final at = DateTime.tryParse(json['at'] as String? ?? '');
    if (sizes is! Map<String, Object?> || at == null) return null;
    return PublishedTile(sizes: sizes.cast<String, Map<String, Object?>>(), at: at);
  }
}

/// 各应用磁贴的文件。改了就在 [changes] 里报一下应用编号，「今天」页跟着重读。
class TileStore {
  TileStore(this._root);

  final Future<Directory> Function() _root;

  /// 同一个进程里有应用交了新磁贴。后台 isolate 里交的这里收不到，靠回到前台时重读。
  static final changes = StreamController<String>.broadcast();

  static String _safe(String id) => id.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

  Future<File> _file(String caller) async {
    final dir = Directory('${(await _root()).path}/tiles');
    await dir.create(recursive: true);
    return File('${dir.path}/${_safe(caller)}.json');
  }

  Future<PublishedTile?> read(String caller) async {
    final file = await _file(caller);
    if (!file.existsSync()) return null;
    try {
      return PublishedTile.decode(await file.readAsString());
    } on FormatException {
      return null;
    }
  }

  Future<void> write(String caller, Map<String, Object?> sizes) async {
    final file = await _file(caller);
    // 同一个应用可能连着交两次：各写各的临时文件，后改名的为准。
    final tmp = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
    await tmp.writeAsString(jsonEncode({'sizes': sizes, 'at': DateTime.now().toIso8601String()}), flush: true);
    await tmp.rename(file.path);
    changes.add(caller);
  }

  /// 删应用时把它交过的磁贴一起删掉。
  Future<void> delete(String caller) async {
    final file = await _file(caller);
    if (file.existsSync()) await file.delete();
    changes.add(caller);
  }
}

/// 一份磁贴最多多大（序列化后）：只是几块字，大了说明写错了。
const tileLimitBytes = 64 * 1024;

List<Capability> tileCapabilities(TileStore store) => [
      Capability(
        name: 'tile.publish',
        version: 1,
        consequence: Consequence.local,
        scope: 'tile',
        description: '交磁贴：sizes 是尺寸（如 "2x2"）对界面树。「今天」页按磁贴的大小挑一份画。',
        run: (caller, args) async {
          final sizes = args.need<Map<String, Object?>>('sizes');
          if (sizes.keys.any((k) => !RegExp(r'^[1-4]x[1-4]$').hasMatch(k))) {
            throw const CapabilityError(CapabilityError.invalid, '尺寸写成 "宽x高"，宽高都在 1 到 4 之间');
          }
          if (jsonEncode(sizes).length > tileLimitBytes) {
            throw const CapabilityError(CapabilityError.limited, '磁贴太大了');
          }
          await store.write(caller.id, sizes);
          return null;
        },
      ),
    ];
