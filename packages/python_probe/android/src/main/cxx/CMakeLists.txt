cmake_minimum_required(VERSION 3.18.1)
project(sandbox C)

add_library(sandbox SHARED sandbox.c)
target_include_directories(sandbox PRIVATE ${PYTHON_TARGET}/include/python3.13)
# 用 -L/-l 写：给出文件路径的话，Gradle 会把 libpython 再打包一次，与 Chaquopy 放的那份冲突。
target_link_options(sandbox PRIVATE -L${PYTHON_TARGET}/jniLibs/${ANDROID_ABI} -Wl,-z,max-page-size=16384)
target_link_libraries(sandbox PRIVATE -lpython3.13)
