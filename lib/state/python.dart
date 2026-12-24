import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../python/python.dart';

final pythonProvider = Provider<Python>((ref) => Python.shared, name: 'python');

/// 这部手机能不能运行 Python。
final pythonSupportedProvider = FutureProvider<bool>(
  (ref) => ref.watch(pythonProvider).process.supported(),
  name: 'pythonSupported',
);

/// Python 与装过的库占多少，每次进页面现量。
final pythonUsageProvider = FutureProvider.autoDispose<PythonUsage>(
  (ref) => ref.watch(pythonProvider).usage(),
  name: 'pythonUsage',
);
