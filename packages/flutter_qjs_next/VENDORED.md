# 来源与审计（2026-12-12）

拷自 pub.dev 上的 flutter_qjs_next 1.5.2（https://github.com/NanCunChild/flutter_qjs_next，MIT），
它是 ekibun/flutter_qjs 的延续。替换掉原来的 flutter_js 0.8.7（安卓端 QuickJS 是 2020-11-08 版）。

去掉了 windows/、macos/、example/、doc/、benchmark*（用不到）。其余未改。

## 审计结论

- 全部从源码编译，包里没有预编译的 .so/.a/.jar。
- `cxx/quickjs/` 与 bellard/quickjs 上游提交 42d08be（2026-06-13，比 VERSION.txt 写的
  2026-06-04 发布版晚几个优化提交）逐行比对：差别只有 MSVC 兼容（宏、#if _MSC_VER）和新增的
  `JS_IsPromise`、`JS_IsMap` 两个导出函数，解释器本身没有私改。
- `cxx/ffi.cpp`（桥接）：没有联网、文件、子进程、getenv；dlsym 只用来找 mallopt。超时用
  QuickJS 的中断回调实现，按单次调用（evaluate、一个 pending job）计时。
  小问题：jsFreeRuntime 先删 opaque 再释放 runtime，释放时 Dart 对象的回收通知被跳过，
  只在往 JS 里放 Dart 对象时会漏；我们不这样用。
- Dart 层：fetch / http 默认不装（要显式传 JsWebApis），默认只有 core（计时器、console）。
  `FLUTTER_QJS_NEXT_LIBRARY` 环境变量可指定加载别的动态库，只在桌面与测试有意义。

## 升级 QuickJS

把上游的 quickjs.c 等文件拷进 cxx/quickjs/ 和 ios/ 下的同名副本，再补回 JS_IsPromise、JS_IsMap
和下面几个字符串函数（见 quickjs.h 末尾）。改完跑 `tool/build_test_lib.sh` 和全量测试。

## 本仓库的改动

- 2026-12-12：`ffi.cpp`/`ffi.h`（cxx 与 ios 两份）加 `jsSetTimeout`，Dart 侧 `QuickJsRuntime2.setTimeout`：
  建好引擎后改中断时限（插件先用宽时限载入，再按每段几毫秒跑）。
- 2026-12-22：加 `cxx/bridge.cpp`（ios 下有同样一份）与 `lib/quickjs/bridge.dart`：插件调用时传数据的通道，
  参数写成一段连续内存拷进来，JS 读到哪个字段才造哪个值，没动过的对象交回编号。为此在 `quickjs.c`/`quickjs.h`
  加了三个导出函数 `JS_NewStringLatin1`、`JS_NewStringUTF16`、`JS_GetStringUnits`（字符串不经 UTF-8 进出），
  升级 QuickJS 时一起补回。bridge.cpp 还用到一处内部约定：整数键的 JSAtom 最高位是 1。
