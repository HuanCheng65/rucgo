import 'dart:io';

import 'package:rucgo/systems/hall/engine.dart';

/// 从仓库里的资源文件起一个规则引擎。服务器上跑测试要让 QuickJS 的动态库找得到：
/// `FLUTTER_QJS_NEXT_LIBRARY` 指向本机编出的 libflutter_qjs_next.so，见检查脚本。
HallEngineSources testEngineSources() => HallEngineSources(
      moment: File('assets/hall/moment.min.js').readAsStringSync(),
      pinyin: File('assets/hall/pinyin-pro.js').readAsStringSync(),
      engine: File('assets/hall/form_engine.js').readAsStringSync(),
    );

/// 与应用里一样，起在后台 isolate。
Future<HallEngine> startTestEngine() => HallEngine.spawn(testEngineSources());

/// 在当前 isolate 里执行的引擎，给界面测试用：`testWidgets` 的时钟是假的，
/// `pumpAndSettle` 等不到别的 isolate 的回信。
class LocalHallEngine implements HallEngine {
  LocalHallEngine(HallEngineSources sources) : _runtime = HallEngineRuntime.start(sources);

  final HallEngineRuntime _runtime;

  static Future<HallEngine> start(HallEngineSources sources) => Future.sync(() => LocalHallEngine(sources));

  @override
  Future<HallEngineState> load(List<Map<String, Object?>> forms, {Map<String, Object?> env = const {}}) =>
      Future.sync(() => _runtime.load(forms, env: env));

  @override
  Future<HallEngineState> set(int formId, String key, Object? value) =>
      Future.sync(() => _runtime.set(formId, key, value));

  @override
  Future<HallEngineState> dataSource(DataSourceRequest request, Map<String, Object?> response) =>
      Future.sync(() => _runtime.dataSource(request, response));

  @override
  Future<HallEngineState> check() => Future.sync(_runtime.check);

  @override
  void dispose() => _runtime.dispose();
}
