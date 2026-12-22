import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// 每个测试文件开头跑一次：系统的安全存储换成内存里的一份空的。
///
/// 对话开始时会读里面有没有接邮箱，没有插件的测试环境里那一读永远不回来。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  await testMain();
}
