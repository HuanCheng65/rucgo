// 隔离进程里的 python 命令。整个 Python 在 App 那边的 /python 下，这里要来、装进内存再运行，
// 用起来与电脑上的 python 一样：-c、-m、脚本、标准输入输出都是它自己的那一套。
#include "sandbox.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

#include "redirect.h"

enum { LARGEST_FILE = 100 << 20 };

int sandbox_python(int channel, const char *cwd, int count, char **arguments) {
    setenv("PYTHONHOME", "/python", 1);
    setenv("PYTHONUTF8", "1", 1);
    setenv("PYTHONDONTWRITEBYTECODE", "1", 1);
    // 随 Python 带来的库只读，pip 装的放在这里。
    setenv("PYTHONUSERBASE", "/python/user", 1);
    setenv("MPLCONFIGDIR", "/python/user/matplotlib", 1);
    setenv("MPLBACKEND", "Agg", 1);
    setenv("HOME", "/work", 1);
    setenv("TMPDIR", "/tmp", 1);
    setenv("SSL_CERT_FILE", "/python/lib/cacert.pem", 1);
    setenv("REQUESTS_CA_BUNDLE", "/python/lib/cacert.pem", 1);
    setenv("PIP_CERT", "/python/lib/cacert.pem", 1);
    // 这里没有编译器，也不能启动别的程序：只装现成的，不去下源代码。
    setenv("PIP_ONLY_BINARY", ":all:", 1);
    setenv("PIP_DISABLE_PIP_VERSION_CHECK", "1", 1);
    // PyPI 上没有安卓版的几个，由 python.yml 编译好放在这里。
    setenv("PIP_FIND_LINKS", "https://dl.rucgo.rion.moe/pypi/index.html", 1);
    setenv("PIP_NO_CACHE_DIR", "1", 1);
    setenv("PIP_ROOT_USER_ACTION", "ignore", 1);
    // 写文件的是这个进程，上限在这里就管得住，包括标准输出。Python 收到的是「文件太大」。
    struct rlimit most = {LARGEST_FILE, LARGEST_FILE};
    setrlimit(RLIMIT_FSIZE, &most);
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
