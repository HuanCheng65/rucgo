/// 哪些插件被用户停用了、哪些可选的被启用了：所有插件共用这一处，前台和后台都从它读。
///
/// 存在 `<支持目录>/plugins.json`：`{"插件编号": true / false / {"failed": 时间, "error": 原因}}`，只记
/// 动过的；带 failed 的是连续出错被停用的（写成 "failed" 的是旧的记法）。界面 isolate 启动时、后台
/// isolate 被叫醒时各读一次（跟着 `UserApps.load`），只在界面 isolate 改。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 连续出错停用的那一次。
typedef PluginFailure = ({DateTime? at, String? error});

abstract final class PluginSwitches {
  static Directory? _root;
  static var _set = <String, bool>{};

  /// 停用的里面，因为出错停的。
  static var _failed = <String, PluginFailure>{};
  static Future<void> _writing = Future.value();

  /// 开关变了加一。
  static final changes = ValueNotifier<int>(0);

  /// 换一个目录，清空已读的。测试用（跟着 `UserApps.useRoot`）。
  static void useRoot(Directory dir) {
    _root = dir;
    _set = {};
    _failed = {};
    _writing = Future.value();
  }

  static Future<File> _file() async =>
      File('${(_root ??= await getApplicationSupportDirectory()).path}/plugins.json');

  static Future<void> load() async {
    var read = <String, bool>{};
    var failed = <String, PluginFailure>{};
    try {
      final file = await _file();
      if (await file.exists()) {
        final saved = jsonDecode(await file.readAsString()) as Map<String, Object?>;
        read = {
          for (final MapEntry(:key, :value) in saved.entries)
            if (value is bool) key: value else if (value == 'failed' || value is Map) key: false,
        };
        failed = {
          for (final MapEntry(:key, :value) in saved.entries)
            if (value is Map)
              key: (at: DateTime.tryParse('${value['failed']}'), error: value['error'] as String?)
            else if (value == 'failed')
              key: (at: null, error: null),
        };
      }
    } on Object catch (e) {
      debugPrint('读插件开关失败：$e');
    }
    if (mapEquals(read, _set) && mapEquals(failed, _failed)) return;
    _set = read;
    _failed = failed;
    changes.value++;
  }

  /// [id] 开着没有。用户没动过的照 [byDefault]。
  static bool isOn(String id, {bool byDefault = true}) => _set[id] ?? byDefault;

  /// 因为连续出错停用的，用户还没重新启用。
  static bool failed(String id) => _failed.containsKey(id);
  static PluginFailure? failure(String id) => _failed[id];

  static Future<void> set(String id, bool on) {
    _failed = {..._failed}..remove(id);
    return _change({..._set, id: on});
  }

  /// 连续出错，停用，直到用户重新启用或装上新的一版。
  static Future<void> fail(String id, {Object? error}) {
    final text = error?.toString();
    _failed = {
      ..._failed,
      id: (at: DateTime.now(), error: text != null && text.length > 2000 ? text.substring(0, 2000) : text),
    };
    return _change({..._set, id: false});
  }

  /// 插件删了，它的开关不留。
  static Future<void> forget(String id) {
    if (!_set.containsKey(id)) return Future.value();
    _failed = {..._failed}..remove(id);
    return _change({..._set}..remove(id));
  }

  static Future<void> _change(Map<String, bool> next) {
    _set = next;
    changes.value++;
    return _writing = _writing.then((_) async {
      final file = await _file();
      await file.parent.create(recursive: true);
      // 先写旁边再换名：写到一半被关掉也不会留下半个文件。
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode({
        ..._set,
        for (final MapEntry(key: id, value: (:at, :error)) in _failed.entries)
          id: {'failed': at?.toIso8601String(), 'error': ?error},
      }), flush: true);
      await temp.rename(file.path);
      // 这次没写成不能挡住以后的。
    }).catchError((Object e) => debugPrint('存插件开关失败：$e'));
  }
}
