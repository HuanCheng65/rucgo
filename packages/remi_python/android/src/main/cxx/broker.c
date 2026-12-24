#define _GNU_SOURCE
#include "broker.h"

#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <stdio.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

#include "wire.h"

enum { MOST_SOCKETS = 64 };

struct broker {
    const struct mount *mounts;
    // 交出去、还没连接的 socket。对方那份与这份是同一个，连上之后这份就关掉。
    int sockets[MOST_SOCKETS];
};

// Python 的路径 → 真实路径。对方已经把 . 和 .. 化掉；再查一遍，也不许经过链接走出去。
static int locate(const struct broker *broker, const char *path, int write, char out[PATH_MAX]) {
    if (path[0] != '/' || strstr(path, "/../") || strstr(path, "/./")) return EACCES;
    size_t length = strlen(path);
    if (length >= 3 && !strcmp(path + length - 3, "/..")) return EACCES;
    for (const struct mount *m = broker->mounts; m->at; m++) {
        size_t at = strlen(m->at);
        if (strncmp(path, m->at, at) || (path[at] && path[at] != '/')) continue;
        if (write && !m->writable) return EROFS;
        if (snprintf(out, PATH_MAX, "%s%s", m->folder, path + at) >= PATH_MAX) return ENAMETOOLONG;
        // 挂载的文件夹里没有链接（建链接的请求不受理），有就是别处放进来的，一律不走。
        for (char *p = out + strlen(m->folder); *p; ) {
            char *next = strchr(p + 1, '/');
            if (next) *next = 0;
            struct stat info;
            int is_link = !lstat(out, &info) && S_ISLNK(info.st_mode);
            if (next) *next = '/';
            if (is_link) return EACCES;
            if (!next) break;
            p = next;
        }
        return 0;
    }
    return ENOENT;
}

// 挂载点的上级（如 /、/apps）：能看、能列，里面只有通往各个挂载点的那一层。返回 [at] 在其中的名字，不在的为空。
static const char *below(const char *path, const char *at) {
    size_t length = strcmp(path, "/") ? strlen(path) : 0;
    return !strncmp(at, path, length) && at[length] == '/' ? at + length + 1 : NULL;
}

static int is_top(const struct broker *broker, const char *path) {
    int top = 0;
    for (const struct mount *m = broker->mounts; m->at; m++) {
        size_t at = strlen(m->at);
        if (!strncmp(path, m->at, at) && (!path[at] || path[at] == '/')) return 0;
        if (below(path, m->at)) top = 1;
    }
    return top;
}

static int list(const struct broker *broker, const char *path, int *handle) {
    char real[PATH_MAX];
    int top = is_top(broker, path), error = top ? 0 : locate(broker, path, 0, real);
    if (error) return error;
    DIR *folder = top ? NULL : opendir(real);
    if (!folder && !top) return errno;
    int out = (int)syscall(SYS_memfd_create, "list", 1 /* MFD_CLOEXEC */);
    if (out < 0) {
        error = errno;
        if (folder) closedir(folder);
        return error;
    }
    FILE *text = fdopen(dup(out), "w");
    if (folder) {
        for (struct dirent *entry; (entry = readdir(folder)); ) {
            fputc(entry->d_type, text);
            fwrite(entry->d_name, 1, strlen(entry->d_name) + 1, text);
        }
        closedir(folder);
    } else {
        for (const struct mount *m = broker->mounts; m->at; m++) {
            const char *name = below(path, m->at);
            if (!name) continue;
            size_t length = strcspn(name, "/");
            int listed = 0;
            for (const struct mount *before = broker->mounts; before != m && !listed; before++) {
                const char *other = below(path, before->at);
                listed = other && strcspn(other, "/") == length && !strncmp(other, name, length);
            }
            if (!listed) fprintf(text, "%c%.*s%c", DT_DIR, (int)length, name, 0);
        }
    }
    fclose(text);
    lseek(out, 0, SEEK_SET);
    *handle = out;
    return 0;
}

// 只许去公网：本机、局域网、校园内网的地址都不替它连。
static int is_public(const struct sockaddr *address) {
    uint32_t ip;
    if (address->sa_family == AF_INET6) {
        const struct in6_addr *six = &((const struct sockaddr_in6 *)address)->sin6_addr;
        if (!IN6_IS_ADDR_V4MAPPED(six)) return (six->s6_addr[0] & 0xe0) == 0x20;  // 2000::/3
        memcpy(&ip, six->s6_addr + 12, 4);
    } else if (address->sa_family == AF_INET) {
        ip = ((const struct sockaddr_in *)address)->sin_addr.s_addr;
    } else {
        return 0;
    }
    ip = ntohl(ip);
    static const struct { uint32_t base; int bits; } closed[] = {
        {0x00000000, 8}, {0x0a000000, 8}, {0x64400000, 10}, {0x7f000000, 8}, {0xa9fe0000, 16}, {0xac100000, 12},
        {0xc0000000, 24}, {0xc0a80000, 16}, {0xc6120000, 15}, {0xe0000000, 3}};
    for (size_t i = 0; i < sizeof closed / sizeof *closed; i++) {
        if ((ip ^ closed[i].base) >> (32 - closed[i].bits) == 0) return 0;
    }
    return 1;
}

static int make_socket(struct broker *broker, const struct ask *ask, struct answer *answer, int *handle) {
    if (ask->flag != AF_INET && ask->flag != AF_INET6) return EAFNOSUPPORT;
    int made = socket(ask->flag, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (made < 0) return errno;
    struct stat info;
    fstat(made, &info);
    int slot = 0;
    while (slot < MOST_SOCKETS && broker->sockets[slot] >= 0) slot++;
    if (slot == MOST_SOCKETS) {  // 建了不连的攒满了，最早的不要了。
        close(broker->sockets[0]);
        memmove(broker->sockets, broker->sockets + 1, sizeof(int) * (MOST_SOCKETS - 1));
        slot = MOST_SOCKETS - 1;
    }
    broker->sockets[slot] = made;
    answer->value = (int64_t)info.st_ino;
    *handle = dup(made);
    return 0;
}

static int connect_socket(struct broker *broker, const struct ask *ask) {
    const struct sockaddr *address = (const struct sockaddr *)&ask->address;
    for (int i = 0; i < MOST_SOCKETS; i++) {
        struct stat info;
        if (broker->sockets[i] < 0 || fstat(broker->sockets[i], &info) || (int64_t)info.st_ino != ask->size) continue;
        if (!is_public(address)) return EACCES;
        socklen_t size = address->sa_family == AF_INET ? sizeof(struct sockaddr_in) : sizeof(struct sockaddr_in6);
        int error = connect(broker->sockets[i], address, size) ? errno : 0;
        close(broker->sockets[i]);
        broker->sockets[i] = -1;
        return error;
    }
    return EISCONN;
}

// 出错时 value 是 getaddrinfo 的错误码。
static int resolve(const struct ask *ask, struct answer *answer) {
    struct addrinfo want = {.ai_family = ask->flag, .ai_socktype = SOCK_STREAM}, *found = NULL;
    int code = getaddrinfo(ask->path, NULL, &want, &found);
    if (code) {
        answer->value = code;
        return EHOSTUNREACH;
    }
    for (struct addrinfo *one = found; one && answer->value < MOST_ADDRESSES; one = one->ai_next) {
        memcpy(&answer->addresses[answer->value++], one->ai_addr, one->ai_addrlen);
    }
    freeaddrinfo(found);
    return 0;
}

static int act(struct broker *broker, const struct ask *ask, struct answer *answer, int *handle) {
    char real[PATH_MAX], other[PATH_MAX];
    int error;
#define LOCATE(write) if ((error = locate(broker, ask->path, write, real))) return error
#define DONE(call) return (call) ? errno : 0
    switch (ask->what) {
        case ASK_OPEN:
            LOCATE((ask->flag & O_ACCMODE) != O_RDONLY || ask->flag & (O_CREAT | O_TRUNC));
            // 管道、设备会让 open 一直等着；挂载的文件夹里只该有文件和文件夹。
            *handle = open(real, (ask->flag & (O_ACCMODE | O_CREAT | O_TRUNC | O_EXCL | O_APPEND | O_DIRECTORY)) |
                                     O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
            if (*handle < 0) return errno;
            fcntl(*handle, F_SETFL, ask->flag & O_APPEND);
            return 0;
        case ASK_STAT:
            if (is_top(broker, ask->path)) {
                answer->info = (struct stat){.st_mode = S_IFDIR | 0555, .st_nlink = 1};
                return 0;
            }
            LOCATE(0);
            DONE(lstat(real, &answer->info));
        case ASK_ACCESS:
            if (is_top(broker, ask->path)) return ask->flag & W_OK ? EROFS : 0;
            LOCATE(ask->flag & W_OK);
            DONE(access(real, ask->flag & ~X_OK));
        case ASK_LIST: return list(broker, ask->path, handle);
        case ASK_MKDIR: LOCATE(1); DONE(mkdir(real, 0700));
        case ASK_REMOVE: LOCATE(1); DONE(unlink(real));
        case ASK_RMDIR: LOCATE(1); DONE(rmdir(real));
        case ASK_RENAME:
            LOCATE(1);
            if ((error = locate(broker, ask->other, 1, other))) return error;
            DONE(rename(real, other));
        case ASK_TRUNCATE: LOCATE(1); DONE(truncate(real, ask->size));
        case ASK_TIMES: LOCATE(1); DONE(utimensat(AT_FDCWD, real, ask->times, AT_SYMLINK_NOFOLLOW));
        case ASK_SPACE: LOCATE(0); DONE(statvfs(real, &answer->space));
        case ASK_SOCKET: return make_socket(broker, ask, answer, handle);
        case ASK_CONNECT: return connect_socket(broker, ask);
        case ASK_RESOLVE: return resolve(ask, answer);
        default: return ENOSYS;
    }
#undef LOCATE
#undef DONE
}

void broker_serve(int channel, const struct mount *mounts) {
    struct broker broker = {.mounts = mounts};
    for (int i = 0; i < MOST_SOCKETS; i++) broker.sockets[i] = -1;
    struct ask ask;
    while (!receive_with(channel, &ask, sizeof ask, NULL)) {
        ask.path[PATH_MAX - 1] = ask.other[PATH_MAX - 1] = 0;
        struct answer answer = {0};
        int handle = -1;
        answer.error = act(&broker, &ask, &answer, &handle);
        int sent = send_with(channel, &answer, sizeof answer, handle);
        if (handle >= 0) close(handle);
        if (sent) break;
    }
    for (int i = 0; i < MOST_SOCKETS; i++) if (broker.sockets[i] >= 0) close(broker.sockets[i]);
    close(channel);
}
