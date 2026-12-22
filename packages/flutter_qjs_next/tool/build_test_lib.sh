#!/usr/bin/env bash
# 编一份给 flutter test 用的 Linux 动态库（QuickJS + ffi 桥接），放在 build-test/。
# 用法：bash packages/flutter_qjs_next/tool/build_test_lib.sh
#      LD_LIBRARY_PATH=packages/flutter_qjs_next/build-test flutter test
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
out="$here/build-test"
mkdir -p "$out/obj"
version="$(cat "$here/cxx/quickjs/VERSION.txt")"
for f in cutils libregexp libunicode quickjs dtoa; do
  cc -O2 -fPIC -c "$here/cxx/quickjs/$f.c" -DCONFIG_VERSION="\"$version\"" -o "$out/obj/$f.o"
done
c++ -O2 -fPIC -std=c++17 -shared "$here/cxx/ffi.cpp" "$here/cxx/bridge.cpp" "$out"/obj/*.o -I"$here/cxx/quickjs" \
  -o "$out/libflutter_qjs_next_plugin.so" -lm -lpthread
echo "$out/libflutter_qjs_next_plugin.so"
