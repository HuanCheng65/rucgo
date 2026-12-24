// 隔离进程里的 python 命令。整个 Python 在 App 那边的 /python 下，这里要来、装进内存再运行，
// 用起来与电脑上的 python 一样：-c、-m、脚本、标准输入输出都是它自己的那一套。
#include "sandbox.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "redirect.h"

int sandbox_python(int channel, const char *cwd, int count, char **arguments) {
    setenv("PYTHONHOME", "/python", 1);
    setenv("PYTHONUTF8", "1", 1);
    setenv("HOME", cwd, 1);
    setenv("TMPDIR", "/tmp", 1);
    setenv("SSL_CERT_FILE", "/python/lib/cacert.pem", 1);
    setenv("REQUESTS_CA_BUNDLE", "/python/lib/cacert.pem", 1);
    setenv("PIP_CERT", "/python/lib/cacert.pem", 1);
    // 这里没有编译器，也不能启动别的程序：只装现成的，不去下源代码。
    setenv("PIP_ONLY_BINARY", ":all:", 1);
    setenv("PIP_DISABLE_PIP_VERSION_CHECK", "1", 1);
    setenv("PIP_NO_CACHE_DIR", "1", 1);
    setenv("PIP_ROOT_USER_ACTION", "ignore", 1);
    redirect_start(channel, cwd, "/python/lib");
    void *python = redirect_load("/python/lib/libpython3.13.so", RTLD_NOW | RTLD_GLOBAL);
    int (*run)(int, char **) = python ? (int (*)(int, char **))dlsym(python, "Py_BytesMain") : NULL;
    if (!run) {
        fprintf(stderr, "Python 没有装载成功：%s\n", dlerror());
        return 127;
    }
    char **all = calloc((size_t)count + 2, sizeof *all);
    all[0] = "/python/bin/python3";
    memcpy(all + 1, arguments, (size_t)count * sizeof *all);
    int code = run(count + 1, all);
    fflush(NULL);
    return code;
}
