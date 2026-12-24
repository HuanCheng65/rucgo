import 'package:flutter/services.dart';

/// 挂给 Python 的一个文件夹。
typedef PythonMount = ({String at, String folder, bool writable});

/// 运行一次的结果：正常结束时有退出码，否则 [ended] 是 stopped、timeout 或 crashed。
typedef PythonOutcome = ({int? code, String? ended});

/// 安卓那边的隔离进程。
class RemiPython {
  const RemiPython();

  static const _channel = MethodChannel('rucgo/python');

  /// 只有 64 位的 arm 手机能运行。
  Future<bool> supported() async => (await _channel.invokeMethod<bool>('supported'))!;

  /// 把 [zip] 解到文件夹 [to]。
  Future<void> unpack({required String zip, required String to}) =>
      _channel.invokeMethod('unpack', {'zip': zip, 'to': to});

  /// 运行 `python [arguments]`。[mounts] 里靠前的先认，所以内层的文件夹要排在外层前面。[input] 是标准
  /// 输入的文件，没有时为空；标准输出和错误输出写到 [output] 和 [errors]。[id] 给 [stop] 用。
  Future<PythonOutcome> run({
    required String id,
    required List<PythonMount> mounts,
    required String cwd,
    required List<String> arguments,
    required Map<String, String> environment,
    required String? input,
    required String output,
    required String errors,
    required Duration limit,
  }) async {
    final r = (await _channel.invokeMapMethod<String, Object?>('run', {
      'id': id,
      'mounts': [
        for (final m in mounts) {'at': m.at, 'folder': m.folder, 'writable': m.writable},
      ],
      'cwd': cwd,
      'arguments': arguments,
      'environment': environment,
      'input': input,
      'output': output,
      'errors': errors,
      'seconds': limit.inSeconds,
    }))!;
    return (code: r['code'] as int?, ended: r['ended'] as String?);
  }

  Future<void> stop(String id) => _channel.invokeMethod('stop', {'id': id});
}
