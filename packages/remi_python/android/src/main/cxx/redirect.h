// 隔离进程这一侧：把动态库里对 open、stat、connect 等 C 函数的调用接到这里，再向 App 要。
#pragma once

// 开始替换。[channel] 通到 App（见 broker.h），[cwd] 是起始的当前目录，[libraries] 是放公用动态库的文件夹。
void redirect_start(int channel, const char *cwd, const char *libraries);

// 装载 App 那边的一个动态库，用法同 dlopen。
void *redirect_load(const char *path, int flags);
