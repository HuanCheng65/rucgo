#pragma once

// 运行一次 python 命令，返回退出码。一个进程只能运行一次；输入输出用进程的 0、1、2。
int sandbox_python(int channel, const char *cwd, int count, char **arguments);
