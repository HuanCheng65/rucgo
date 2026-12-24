cmake_minimum_required(VERSION 3.18.1)
project(sandbox C)

add_library(sandbox SHARED sandbox.c redirect.c broker.c jni.c)
target_link_options(sandbox PRIVATE -Wl,-z,max-page-size=16384)
