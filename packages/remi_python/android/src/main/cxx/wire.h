// 隔离进程与 App 之间的一问一答，走一对 SOCK_SEQPACKET 的 socket；打开的文件和连接作为句柄随回答传过去。
#pragma once
#include <limits.h>
#include <netinet/in.h>
#include <stdint.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <time.h>

enum {
    ASK_OPEN = 1,   // path, flag, mode → 句柄
    ASK_STAT,       // path, flag（不跟随链接）→ info
    ASK_ACCESS,     // path, flag
    ASK_LIST,       // path → 句柄，内容是一条条 {类型 1 字节，名字，0}
    ASK_MKDIR,      // path, mode
    ASK_REMOVE,     // path
    ASK_RMDIR,      // path
    ASK_RENAME,     // path, other
    ASK_TRUNCATE,   // path, size
    ASK_TIMES,      // path, times
    ASK_SPACE,      // path → space
    ASK_SOCKET,     // flag（协议族）→ 句柄，value 是它的编号
    ASK_CONNECT,    // size（编号），address
    ASK_RESOLVE,    // path（域名），flag（协议族）→ addresses，value 是个数
};

enum { MOST_ADDRESSES = 16 };

struct ask {
    int32_t what, flag, mode;
    int64_t size;
    struct timespec times[2];
    struct sockaddr_storage address;
    char path[PATH_MAX], other[PATH_MAX];
};

struct answer {
    int32_t error;  // errno，成功为 0
    int64_t value;
    union {
        struct stat info;
        struct statvfs space;
        struct sockaddr_storage addresses[MOST_ADDRESSES];
    };
};

// 发一条，可带一个句柄（没有为 -1）。
static inline int send_with(int to, const void *data, size_t size, int handle) {
    struct iovec part = {(void *)data, size};
    union { char space[CMSG_SPACE(sizeof(int))]; struct cmsghdr align; } control = {0};
    struct msghdr message = {.msg_iov = &part, .msg_iovlen = 1};
    if (handle >= 0) {
        message.msg_control = control.space;
        message.msg_controllen = sizeof control.space;
        struct cmsghdr *head = CMSG_FIRSTHDR(&message);
        head->cmsg_level = SOL_SOCKET;
        head->cmsg_type = SCM_RIGHTS;
        head->cmsg_len = CMSG_LEN(sizeof(int));
        *(int *)CMSG_DATA(head) = handle;
    }
    return sendmsg(to, &message, MSG_NOSIGNAL) == (ssize_t)size ? 0 : -1;
}

static inline int receive_with(int from, void *data, size_t size, int *handle) {
    struct iovec part = {data, size};
    union { char space[CMSG_SPACE(sizeof(int))]; struct cmsghdr align; } control;
    struct msghdr message = {
        .msg_iov = &part, .msg_iovlen = 1, .msg_control = control.space, .msg_controllen = sizeof control.space};
    if (handle) *handle = -1;
    if (recvmsg(from, &message, MSG_CMSG_CLOEXEC) != (ssize_t)size) return -1;
    struct cmsghdr *head = CMSG_FIRSTHDR(&message);
    if (handle && head && head->cmsg_type == SCM_RIGHTS) *handle = *(int *)CMSG_DATA(head);
    return 0;
}
