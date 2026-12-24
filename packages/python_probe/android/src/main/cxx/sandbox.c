// 把 Python 装进内存里跑，见 sandbox/bootstrap.py。一个进程只启动一次。
#include <Python.h>
#include <string.h>

// 3.13 里它不在公开的头文件中，是分两步初始化（PyConfig._init_main）配套的那一步。
PyAPI_FUNC(PyStatus) _Py_InitializeMain(void);

static char failure[4096];

static int failed(PyStatus status) {
    if (!PyStatus_Exception(status)) return 0;
    snprintf(failure, sizeof failure, "%s: %s", status.func ? status.func : "", status.err_msg ? status.err_msg : "");
    return 1;
}

static void keep_error(void) {
    PyObject *error = PyErr_GetRaisedException();
    PyObject *text = error ? PyObject_Repr(error) : NULL;
    const char *utf8 = text ? PyUnicode_AsUTF8(text) : NULL;
    snprintf(failure, sizeof failure, "%s", utf8 ? utf8 : "说不清的错误");
    PyErr_Clear();
    Py_XDECREF(text);
    Py_XDECREF(error);
}

// 启动。成功返回 NULL，失败返回原因。
const char *sandbox_start(const char *bootstrap, const char *bundle, Py_ssize_t size, const char *native) {
    PyPreConfig before;
    PyPreConfig_InitIsolatedConfig(&before);
    before.utf8_mode = 1;
    if (failed(Py_PreInitialize(&before))) return failure;

    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config._init_main = 0;
    config.site_import = 0;
    config.write_bytecode = 0;
    config.module_search_paths_set = 1;
    // 各个路径都给定，它就不去磁盘上找。
    PyConfig_SetString(&config, &config.program_name, L"python");
    PyConfig_SetString(&config, &config.executable, L"/python/python");
    PyConfig_SetString(&config, &config.base_executable, L"/python/python");
    PyConfig_SetString(&config, &config.home, L"/python");
    PyConfig_SetString(&config, &config.prefix, L"/python");
    PyConfig_SetString(&config, &config.exec_prefix, L"/python");
    PyConfig_SetString(&config, &config.base_prefix, L"/python");
    PyConfig_SetString(&config, &config.base_exec_prefix, L"/python");
    PyConfig_SetString(&config, &config.stdlib_dir, L"/python");
    PyStatus status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (failed(status)) return failure;

    PyObject *scope = PyDict_New();
    // 不复制：bootstrap 执行时就全部读成了对象，之后调用方可以放掉这块内存。
    PyObject *bytes = PyMemoryView_FromMemory((char *)bundle, size, PyBUF_READ);
    PyObject *path = PyUnicode_FromString(native);
    PyDict_SetItemString(scope, "__builtins__", PyEval_GetBuiltins());
    PyDict_SetItemString(scope, "__name__", PyUnicode_InternFromString("rucgo_bootstrap"));
    PyDict_SetItemString(scope, "BUNDLE", bytes);
    PyDict_SetItemString(scope, "NATIVE", path);
    Py_DECREF(bytes);
    Py_DECREF(path);
    PyObject *ran = PyRun_String(bootstrap, Py_file_input, scope, scope);
    if (!ran) {
        keep_error();
        return failure;
    }
    Py_DECREF(ran);
    PyDict_DelItemString(scope, "BUNDLE");
    if (failed(_Py_InitializeMain())) return failure;
    PyObject *data = PyDict_GetItemString(scope, "_bundle");
    PyObject *files = PyImport_ImportModule("rucgo_files");
    PyObject *done = files ? PyObject_CallMethod(files, "install", "O", PyDict_GetItemString(data, "data")) : NULL;
    if (!done) {
        keep_error();
        return failure;
    }
    Py_DECREF(done);
    Py_DECREF(files);
    PyEval_SaveThread();
    return NULL;
}

// 执行一段代码，返回变量 result 的文字，用完 free。出错时 *error 置 1，返回原因。
char *sandbox_run(const char *code, const char **names, const char **contents, const Py_ssize_t *sizes, int count, int *error) {
    PyGILState_STATE state = PyGILState_Ensure();
    char *answer = NULL;
    *error = 0;
    PyObject *files = PyImport_ImportModule("rucgo_files");
    for (int i = 0; files && i < count; i++) {
        PyObject *added = PyObject_CallMethod(files, "add", "sy#", names[i], contents[i], sizes[i]);
        if (!added) break;
        Py_DECREF(added);
    }
    PyObject *scope = PyDict_New();
    PyDict_SetItemString(scope, "__builtins__", PyEval_GetBuiltins());
    PyObject *ran = PyErr_Occurred() ? NULL : PyRun_String(code, Py_file_input, scope, scope);
    PyObject *result = ran ? PyDict_GetItemString(scope, "result") : NULL;
    const char *utf8 = result ? PyUnicode_AsUTF8(result) : NULL;
    if (utf8) {
        answer = strdup(utf8);
    } else {
        *error = 1;
        keep_error();
        answer = strdup(failure);
    }
    Py_XDECREF(ran);
    Py_DECREF(scope);
    Py_XDECREF(files);
    PyGILState_Release(state);
    return answer;
}

#ifdef __ANDROID__
#include <android/dlext.h>
#include <dlfcn.h>
#include <errno.h>
#include <jni.h>
#include <stdlib.h>
#include <sys/syscall.h>
#include <unistd.h>

static jobject text_of(JNIEnv *env, const char *text) {
    // NewStringUTF 要的是改过的 UTF-8，直接给字节，由那边解。
    jsize size = (jsize)strlen(text);
    jbyteArray out = (*env)->NewByteArray(env, size);
    (*env)->SetByteArrayRegion(env, out, 0, size, (const jbyte *)text);
    return out;
}

JNIEXPORT jobject JNICALL Java_me_starrydream_python_1probe_Sandbox_start(
    JNIEnv *env, jobject self, jbyteArray bootstrap, jbyteArray bundle, jstring native) {
    // 启动脚本以 0 结尾，由 Kotlin 那边补好。
    jbyte *script = (*env)->GetByteArrayElements(env, bootstrap, NULL);
    jbyte *data = (*env)->GetByteArrayElements(env, bundle, NULL);
    const char *path = (*env)->GetStringUTFChars(env, native, NULL);
    const char *error = sandbox_start((const char *)script, (const char *)data, (*env)->GetArrayLength(env, bundle), path);
    (*env)->ReleaseStringUTFChars(env, native, path);
    (*env)->ReleaseByteArrayElements(env, bundle, data, JNI_ABORT);
    (*env)->ReleaseByteArrayElements(env, bootstrap, script, JNI_ABORT);
    return error ? text_of(env, error) : NULL;
}

// 把一个动态库只放在内存里装载，磁盘上没有它：运行时下载的库能不能用就看这一步。
// 成功返回 NULL，失败返回卡在哪一步。
static const char *load_from_memory(const char *content, size_t size) {
    int fd = (int)syscall(__NR_memfd_create, "library", 0);
    if (fd < 0) {
        snprintf(failure, sizeof failure, "memfd_create: %s", strerror(errno));
        return failure;
    }
    for (size_t done = 0; done < size;) {
        ssize_t wrote = write(fd, content + done, size - done);
        if (wrote <= 0) {
            snprintf(failure, sizeof failure, "write: %s", strerror(errno));
            close(fd);
            return failure;
        }
        done += (size_t)wrote;
    }
    android_dlextinfo info = {.flags = ANDROID_DLEXT_USE_LIBRARY_FD, .library_fd = fd};
    void *library = android_dlopen_ext("libdownloaded.so", RTLD_NOW | RTLD_LOCAL, &info);
    if (!library) snprintf(failure, sizeof failure, "dlopen: %s", dlerror());
    close(fd);
    return library ? NULL : failure;
}

JNIEXPORT jobject JNICALL Java_me_starrydream_python_1probe_Sandbox_load(JNIEnv *env, jobject self, jbyteArray library) {
    jbyte *content = (*env)->GetByteArrayElements(env, library, NULL);
    const char *error = load_from_memory((const char *)content, (size_t)(*env)->GetArrayLength(env, library));
    (*env)->ReleaseByteArrayElements(env, library, content, JNI_ABORT);
    return error ? text_of(env, error) : NULL;
}

JNIEXPORT jobject JNICALL Java_me_starrydream_python_1probe_Sandbox_run(
    JNIEnv *env, jobject self, jbyteArray code, jobjectArray names, jobjectArray contents) {
    int count = (*env)->GetArrayLength(env, names);
    const char **paths = calloc(count + 1, sizeof *paths);
    const char **bytes = calloc(count + 1, sizeof *bytes);
    Py_ssize_t *sizes = calloc(count + 1, sizeof *sizes);
    for (int i = 0; i < count; i++) {
        paths[i] = (*env)->GetStringUTFChars(env, (*env)->GetObjectArrayElement(env, names, i), NULL);
        jbyteArray content = (*env)->GetObjectArrayElement(env, contents, i);
        bytes[i] = (const char *)(*env)->GetByteArrayElements(env, content, NULL);
        sizes[i] = (*env)->GetArrayLength(env, content);
    }
    jbyte *script = (*env)->GetByteArrayElements(env, code, NULL);
    int error = 0;
    char *answer = sandbox_run((const char *)script, paths, bytes, sizes, count, &error);
    (*env)->ReleaseByteArrayElements(env, code, script, JNI_ABORT);
    jobject out = NULL;
    if (error) {
        jclass type = (*env)->FindClass(env, "java/lang/IllegalStateException");
        (*env)->ThrowNew(env, type, answer);
    } else {
        out = text_of(env, answer);
    }
    free(answer);
    for (int i = 0; i < count; i++) {
        (*env)->ReleaseStringUTFChars(env, (*env)->GetObjectArrayElement(env, names, i), paths[i]);
        (*env)->ReleaseByteArrayElements(env, (*env)->GetObjectArrayElement(env, contents, i), (jbyte *)bytes[i], JNI_ABORT);
    }
    free(paths);
    free(bytes);
    free(sizes);
    return out;
}
#endif
