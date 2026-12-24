/// 测速用，不进正式版。
library;

import 'package:flutter/services.dart';

const _channel = MethodChannel('rucgo/python_probe');

/// 原生 Python，在单独的进程里从头启动。各项都是毫秒，`memory` 是 MB；失败时有 `error`。
Future<Map<String, String>> probeNative() => _ask('native');

/// 系统隔离的进程里能做什么。
Future<Map<String, String>> probeIsolated() => _ask('isolated');

/// 在隔离进程里运行整个 Python：每一步的名字和结果。失败时有 `error`。
Future<Map<String, String>> probeSandbox() => _ask('sandbox');

Future<Map<String, String>> _ask(String method) async =>
    (await _channel.invokeMapMethod<String, String>(method))!;
