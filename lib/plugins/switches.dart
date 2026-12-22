/// 哪些插件被用户停用了、哪些可选的被启用了：所有插件共用这一处，前台和后台都从它读。
///
/// 存在 `<支持目录>/plugins.json`：`{"插件编号": true / false}`，只记用户动过的。界面 isolate
/// 启动时、后台 isolate 被叫醒时各读一次（跟着 `UserApps.load`），只在界面 isolate 改。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

abstract final class PluginSwitches {
  static Directory? _root;
  static var _set = <String, bool>{};
  static Future<void> _writing = Future.value();

  /// 开关变了加一。
  static final changes = ValueNotifier<int>(0);

  /// 换一个目录，清空已读的。测试用（跟着 `UserApps.useRoot`）。
  static void useRoot(Directory dir) {
    _root = dir;
    _set = {};
  }

  static Future<File> _file() async =>
      File('${(_root ??= await getApplicationSupportDirectory()).path}/plugins.json');

  static Future<void> load() async {
    var read = <String, bool>{};
    try {
      final file = await _file();
      if (await file.exists()) {
        read = {
          for (final e in (jsonDecode(await file.readAsString()) as Map<String, Object?>).entries)
            if (e.value case final bool on) e.key: on,
        };
      }
    } on Object catch (e) {
      debugPrint('读插件开关失败：$e');
    }
    if (mapEquals(read, _set)) return;
    _set = read;
    changes.value++;
  }

  /// [id] 开着没有。用户没动过的照 [byDefault]。
  static bool isOn(String id, {bool byDefault = true}) => _set[id] ?? byDefault;

  static Future<void> set(String id, bool on) => _change({..._set, id: on});

  /// 插件删了，它的开关不留。
  static Future<void> forget(String id) => _set.containsKey(id) ? _change({..._set}..remove(id)) : Future.value();

  static Future<void> _change(Map<String, bool> next) {
    _set = next;
    changes.value++;
    return _writing = _writing.then((_) async {
      final file = await _file();
      await file.parent.create(recursive: true);
      // 先写旁边再换名：写到一半被关掉也不会留下半个文件。
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode(_set), flush: true);
      await temp.rename(file.path);
    });
  }
}
