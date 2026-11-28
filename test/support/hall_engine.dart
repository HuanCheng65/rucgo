import 'dart:io';

import 'package:rucgo/systems/hall/engine.dart';

/// 从仓库里的资源文件起一个规则引擎。服务器上跑测试要让 QuickJS 的动态库找得到：
/// `LD_LIBRARY_PATH` 指向 flutter_js 包里的 `linux/shared`，见检查脚本。
HallEngineSources testEngineSources() => HallEngineSources(
      moment: File('assets/hall/moment.min.js').readAsStringSync(),
      pinyin: File('assets/hall/pinyin-pro.js').readAsStringSync(),
      engine: File('assets/hall/form_engine.js').readAsStringSync(),
    );

HallEngine startTestEngine() => HallEngine.start(testEngineSources());
