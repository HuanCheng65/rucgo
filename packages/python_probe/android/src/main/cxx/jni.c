#include <errno.h>
#include <jni.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "broker.h"
#include "sandbox.h"

static char *text(JNIEnv *env, jobjectArray from, int i) {
    jstring one = (*env)->GetObjectArrayElement(env, from, i);
    const char *utf8 = (*env)->GetStringUTFChars(env, one, NULL);
    char *copy = strdup(utf8);
    (*env)->ReleaseStringUTFChars(env, one, utf8);
    (*env)->DeleteLocalRef(env, one);
    return copy;
}

struct serving { int channel; struct mount *mounts; };

static void *serve(void *argument) {
    struct serving *serving = argument;
    broker_serve(serving->channel, serving->mounts);
    for (struct mount *m = serving->mounts; m->at; m++) {
        free((char *)m->at);
        free((char *)m->folder);
    }
    free(serving->mounts);
    free(serving);
    return NULL;
}

// App 里：开始替隔离进程开文件、建连接，返回要交给它的那一头。对方关掉时自己结束。
JNIEXPORT jint JNICALL Java_me_starrydream_python_1probe_Native_serve(
    JNIEnv *env, jobject self, jobjectArray at, jobjectArray folders, jbooleanArray writable) {
    int ends[2];
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, ends)) return -errno;
    int count = (*env)->GetArrayLength(env, at);
    struct serving *serving = malloc(sizeof *serving);
    *serving = (struct serving){ends[0], calloc((size_t)count + 1, sizeof(struct mount))};
    jboolean *can = (*env)->GetBooleanArrayElements(env, writable, NULL);
    for (int i = 0; i < count; i++) serving->mounts[i] = (struct mount){text(env, at, i), text(env, folders, i), can[i]};
    (*env)->ReleaseBooleanArrayElements(env, writable, can, JNI_ABORT);
    pthread_t thread;
    pthread_create(&thread, NULL, serve, serving);
    pthread_detach(thread);
    return ends[1];
}

// 隔离进程里：运行一次 python，输出写进 [output]，返回退出码。
JNIEXPORT jint JNICALL Java_me_starrydream_python_1probe_Native_python(
    JNIEnv *env, jobject self, jint channel, jint output, jobjectArray arguments) {
    dup2(output, 1);
    dup2(output, 2);
    int count = (*env)->GetArrayLength(env, arguments);
    char **all = calloc((size_t)count + 1, sizeof *all);
    for (int i = 0; i < count; i++) all[i] = text(env, arguments, i);
    return sandbox_python(channel, "/work", count, all);
}
