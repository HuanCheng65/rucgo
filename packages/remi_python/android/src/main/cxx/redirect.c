#define _GNU_SOURCE
#include "redirect.h"

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <netdb.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>
#ifdef __ANDROID__
#include <android/dlext.h>
#endif

#include "wire.h"

static int channel = -1;
static pthread_mutex_t talking = PTHREAD_MUTEX_INITIALIZER;
static char here[PATH_MAX];
static const char *libraries;

// ---- 一问一答 ----

static int tell(const struct ask *ask, struct answer *answer, int *handle) {
    pthread_mutex_lock(&talking);
    int failed = send_with(channel, ask, sizeof *ask, -1) || receive_with(channel, answer, sizeof *answer, handle);
    pthread_mutex_unlock(&talking);
    if (failed) answer->error = EIO;
    if (answer->error) errno = answer->error;
    return answer->error ? -1 : 0;
}

// ---- 路径 ----

// 打开的文件夹给 Python 的是一个占位的句柄（隔离进程用不了真的），内容就是它的路径，复制过的也认得。
static const char folder_name[] = "/memfd:rucgo-folder";

static int folder_of(int handle, char out[PATH_MAX]) {
    char link[64], name[sizeof folder_name] = {0};
    snprintf(link, sizeof link, "/proc/self/fd/%d", handle);
    if (readlink(link, name, sizeof name - 1) < 0 || strcmp(name, folder_name)) return 0;
    ssize_t size = pread(handle, out, PATH_MAX - 1, 0);
    if (size <= 0) return 0;
    out[size] = 0;
    return 1;
}

static int open_folder(const char *path) {
    int handle = (int)syscall(SYS_memfd_create, "rucgo-folder", 1 /* MFD_CLOEXEC */);
    size_t size = strlen(path);
    if (handle >= 0 && pwrite(handle, path, size, 0) != (ssize_t)size) {
        close(handle);
        return -1;
    }
    return handle;
}

// 系统自己的位置照常访问，其余都问 App。
static int is_system(const char *path) {
    static const char *const roots[] = {"/dev", "/proc", "/sys", "/system", "/apex", "/vendor", "/product", "/data/app"};
    for (size_t i = 0; i < sizeof roots / sizeof *roots; i++) {
        size_t length = strlen(roots[i]);
        if (!strncmp(path, roots[i], length) && (!path[length] || path[length] == '/')) return 1;
    }
    return 0;
}

// 化成绝对路径，去掉 . 与 ..。
static int absolute(int at, const char *path, char out[PATH_MAX]) {
    char whole[PATH_MAX * 2];
    if (!path) { errno = EFAULT; return -1; }
    if (!*path) { errno = ENOENT; return -1; }
    if (*path == '/') {
        if (strlen(path) >= PATH_MAX) { errno = ENAMETOOLONG; return -1; }
        strcpy(whole, path);
    } else {
        char base[PATH_MAX];
        if (at == AT_FDCWD) {
            strcpy(base, here);
        } else if (!folder_of(at, base)) {
            errno = ENOTDIR;
            return -1;
        }
        if (snprintf(whole, sizeof whole, "%s/%s", base, path) >= PATH_MAX) { errno = ENAMETOOLONG; return -1; }
    }
    size_t end = 0;
    char *rest = whole;
    for (char *part; (part = strsep(&rest, "/")); ) {
        if (!*part || !strcmp(part, ".")) continue;
        if (!strcmp(part, "..")) {
            while (end && out[--end] != '/') {}
            continue;
        }
        size_t length = strlen(part);
        out[end++] = '/';
        memcpy(out + end, part, length);
        end += length;
    }
    if (!end) out[end++] = '/';
    out[end] = 0;
    return 0;
}

static int ask_path(int what, int at, const char *path, struct ask *ask, struct answer *answer, int *handle) {
    ask->what = what;
    return absolute(at, path, ask->path) ? -1 : tell(ask, answer, handle);
}

// ---- 文件 ----

static int my_openat(int at, const char *path, int flags, ...) {
    int mode = 0;
    if (flags & O_CREAT) {
        va_list more;
        va_start(more, flags);
        mode = va_arg(more, int);
        va_end(more);
    }
    struct ask ask = {.flag = flags, .mode = mode};
    if (absolute(at, path, ask.path)) return -1;
    if (is_system(ask.path)) return openat(AT_FDCWD, ask.path, flags, mode);
    struct answer answer;
    int handle;
    if ((flags & O_ACCMODE) == O_RDONLY && !(flags & O_CREAT)) {
        ask.what = ASK_STAT;
        if (tell(&ask, &answer, NULL)) return -1;
        if (S_ISDIR(answer.info.st_mode)) return open_folder(ask.path);
        if (flags & O_DIRECTORY) { errno = ENOTDIR; return -1; }
    }
    ask.what = ASK_OPEN;
    if (tell(&ask, &answer, &handle)) return -1;
    if (!(flags & O_CLOEXEC)) fcntl(handle, F_SETFD, 0);
    return handle;
}

static int my_open(const char *path, int flags, ...) {
    int mode = 0;
    if (flags & O_CREAT) {
        va_list more;
        va_start(more, flags);
        mode = va_arg(more, int);
        va_end(more);
    }
    return my_openat(AT_FDCWD, path, flags, mode);
}

// bionic 开了 FORTIFY 时，没有 mode 的 open 编译成这两个。
static int my_open_2(const char *path, int flags) { return my_openat(AT_FDCWD, path, flags, 0); }
static int my_openat_2(int at, const char *path, int flags) { return my_openat(at, path, flags, 0); }

static FILE *my_fopen(const char *path, const char *mode) {
    int update = strchr(mode, '+') != NULL;
    int flags = *mode == 'r' ? 0 : O_CREAT | (*mode == 'w' ? O_TRUNC : O_APPEND);
    flags |= update ? O_RDWR : *mode == 'r' ? O_RDONLY : O_WRONLY;
    if (strchr(mode, 'x')) flags |= O_EXCL;
    if (strchr(mode, 'e')) flags |= O_CLOEXEC;
    int handle = my_openat(AT_FDCWD, path, flags, 0666);
    if (handle < 0) return NULL;
    FILE *file = fdopen(handle, mode);
    if (!file) close(handle);
    return file;
}

static int my_fstatat(int at, const char *path, struct stat *info, int flags) {
    struct ask ask = {0};
    struct answer answer;
#ifdef AT_EMPTY_PATH
    if (flags & AT_EMPTY_PATH && path && !*path) {
        if (!folder_of(at, ask.path)) return fstat(at, info);
        path = ask.path;
    }
#endif
    if (absolute(at, path, ask.path)) return -1;
    if (is_system(ask.path)) return fstatat(AT_FDCWD, ask.path, info, flags & AT_SYMLINK_NOFOLLOW);
    ask.what = ASK_STAT;
    if (tell(&ask, &answer, NULL)) return -1;
    *info = answer.info;
    return 0;
}

static int my_stat(const char *path, struct stat *info) { return my_fstatat(AT_FDCWD, path, info, 0); }
static int my_lstat(const char *path, struct stat *info) {
    return my_fstatat(AT_FDCWD, path, info, AT_SYMLINK_NOFOLLOW);
}

static int my_fstat(int handle, struct stat *info) {
    char path[PATH_MAX];
    return folder_of(handle, path) ? my_stat(path, info) : fstat(handle, info);
}

static int my_faccessat(int at, const char *path, int mode, int flags) {
    struct ask ask = {.flag = mode};
    struct answer answer;
    if (absolute(at, path, ask.path)) return -1;
    if (is_system(ask.path)) return faccessat(AT_FDCWD, ask.path, mode, 0);
    ask.what = ASK_ACCESS;
    (void)flags;
    return tell(&ask, &answer, NULL);
}

static int my_access(const char *path, int mode) { return my_faccessat(AT_FDCWD, path, mode, 0); }

static int my_mkdirat(int at, const char *path, mode_t mode) {
    struct answer answer;
    return ask_path(ASK_MKDIR, at, path, &(struct ask){.mode = (int)mode}, &answer, NULL);
}
static int my_mkdir(const char *path, mode_t mode) { return my_mkdirat(AT_FDCWD, path, mode); }

static int my_unlinkat(int at, const char *path, int flags) {
    struct answer answer;
    return ask_path(flags & AT_REMOVEDIR ? ASK_RMDIR : ASK_REMOVE, at, path, &(struct ask){0}, &answer, NULL);
}
static int my_unlink(const char *path) { return my_unlinkat(AT_FDCWD, path, 0); }
static int my_rmdir(const char *path) { return my_unlinkat(AT_FDCWD, path, AT_REMOVEDIR); }
static int my_remove(const char *path) {
    if (!my_unlink(path)) return 0;
    return errno == EISDIR || errno == EPERM ? my_rmdir(path) : -1;
}

static int my_renameat(int from_at, const char *from, int to_at, const char *to) {
    struct ask ask = {0};
    struct answer answer;
    if (absolute(to_at, to, ask.other)) return -1;
    return ask_path(ASK_RENAME, from_at, from, &ask, &answer, NULL);
}
static int my_rename(const char *from, const char *to) { return my_renameat(AT_FDCWD, from, AT_FDCWD, to); }

static int my_truncate(const char *path, off_t size) {
    struct answer answer;
    return ask_path(ASK_TRUNCATE, AT_FDCWD, path, &(struct ask){.size = size}, &answer, NULL);
}

static int my_utimensat(int at, const char *path, const struct timespec times[2], int flags) {
    struct ask ask = {.times = {{.tv_nsec = UTIME_NOW}, {.tv_nsec = UTIME_NOW}}};
    struct answer answer;
    (void)flags;
    if (times) memcpy(ask.times, times, sizeof ask.times);
    return ask_path(ASK_TIMES, at, path, &ask, &answer, NULL);
}

static int my_statvfs(const char *path, struct statvfs *space) {
    struct answer answer;
    if (ask_path(ASK_SPACE, AT_FDCWD, path, &(struct ask){0}, &answer, NULL)) return -1;
    *space = answer.space;
    return 0;
}

// 权限由 App 定，改了也不报错：不少库写完文件会顺手 chmod。
static int my_chmod(const char *path, mode_t mode) { (void)mode; return my_access(path, F_OK); }
static int my_fchmod(int handle, mode_t mode) { (void)handle, (void)mode; return 0; }
static int my_fchmodat(int at, const char *path, mode_t mode, int flags) {
    (void)mode;
    return my_faccessat(at, path, F_OK, flags);
}

// 没有链接。
static ssize_t my_readlinkat(int at, const char *path, char *out, size_t size) {
    char whole[PATH_MAX];
    struct stat info;
    if (absolute(at, path, whole)) return -1;
    if (is_system(whole)) return readlinkat(AT_FDCWD, whole, out, size);
    if (my_stat(whole, &info)) return -1;
    errno = EINVAL;
    return -1;
}
static ssize_t my_readlink(const char *path, char *out, size_t size) { return my_readlinkat(AT_FDCWD, path, out, size); }
static int my_linkat(int a, const char *from, int b, const char *to, int flags) {
    (void)a, (void)from, (void)b, (void)to, (void)flags;
    errno = EPERM;
    return -1;
}
static int my_link(const char *from, const char *to) { return my_linkat(0, from, 0, to, 0); }
static int my_symlinkat(const char *to, int at, const char *path) { return my_linkat(at, to, at, path, 0); }

static char *my_realpath(const char *path, char *out) {
    char whole[PATH_MAX];
    struct stat info;
    if (absolute(AT_FDCWD, path, whole) || my_stat(whole, &info)) return NULL;
    return out ? strcpy(out, whole) : strdup(whole);
}

static char *my_getcwd(char *out, size_t size) {
    size_t need = strlen(here) + 1;
    if (!out) return strdup(here);
    if (size < need) { errno = ERANGE; return NULL; }
    return memcpy(out, here, need);
}

static int my_chdir(const char *path) {
    char whole[PATH_MAX];
    struct stat info;
    if (absolute(AT_FDCWD, path, whole) || my_stat(whole, &info)) return -1;
    if (!S_ISDIR(info.st_mode)) { errno = ENOTDIR; return -1; }
    strcpy(here, whole);
    return 0;
}

static int my_fchdir(int handle) {
    char path[PATH_MAX];
    if (!folder_of(handle, path)) { errno = ENOTDIR; return -1; }
    return my_chdir(path);
}

// ---- 列文件夹 ----

struct listing {
    char *names, *at, *end;
    int handle;
    struct dirent entry;
};

static DIR *list_folder(const char *path, int handle) {
    struct ask ask = {.what = ASK_LIST};
    struct answer answer;
    struct stat info;
    int names;
    strcpy(ask.path, path);
    if (tell(&ask, &answer, &names)) return NULL;
    struct listing *listing = calloc(1, sizeof *listing);
    fstat(names, &info);
    listing->names = listing->at = malloc((size_t)info.st_size + 1);
    listing->end = listing->names;
    for (ssize_t got; (got = read(names, listing->end, (size_t)(listing->names + info.st_size - listing->end))) > 0; ) {
        listing->end += got;
    }
    close(names);
    listing->handle = handle;
    return (DIR *)listing;
}

static DIR *my_opendir(const char *path) {
    char whole[PATH_MAX];
    return absolute(AT_FDCWD, path, whole) ? NULL : list_folder(whole, -1);
}

static DIR *my_fdopendir(int handle) {
    char path[PATH_MAX];
    if (!folder_of(handle, path)) { errno = ENOTDIR; return NULL; }
    return list_folder(path, handle);
}

static struct dirent *my_readdir(DIR *folder) {
    struct listing *listing = (struct listing *)folder;
    if (listing->at >= listing->end) return NULL;
    listing->entry.d_type = (unsigned char)*listing->at++;
    listing->entry.d_ino = 1;
    strncpy(listing->entry.d_name, listing->at, sizeof listing->entry.d_name - 1);
    listing->at += strlen(listing->at) + 1;
    return &listing->entry;
}

static void my_rewinddir(DIR *folder) { ((struct listing *)folder)->at = ((struct listing *)folder)->names; }

static int my_dirfd(DIR *folder) { return ((struct listing *)folder)->handle; }

static int my_closedir(DIR *folder) {
    struct listing *listing = (struct listing *)folder;
    if (listing->handle >= 0) close(listing->handle);
    free(listing->names);
    free(listing);
    return 0;
}

// ---- 联网 ----

// App 建好 socket 交过来，两边是同一个，所以超时、非阻塞这些设置照常有效；连接由 App 发起。
static int my_socket(int family, int type, int protocol) {
    if (family != AF_INET && family != AF_INET6) return socket(family, type, protocol);
    if ((type & 0xf) != SOCK_STREAM) { errno = EACCES; return -1; }
    struct ask ask = {.what = ASK_SOCKET, .flag = family};
    struct answer answer;
    int handle;
    if (tell(&ask, &answer, &handle)) return -1;
    if (type & SOCK_NONBLOCK) fcntl(handle, F_SETFL, fcntl(handle, F_GETFL) | O_NONBLOCK);
    if (!(type & SOCK_CLOEXEC)) fcntl(handle, F_SETFD, 0);
    return handle;
}

static int my_connect(int handle, const struct sockaddr *address, socklen_t size) {
    if (address->sa_family != AF_INET && address->sa_family != AF_INET6) return connect(handle, address, size);
    struct stat info;
    struct ask ask = {.what = ASK_CONNECT};
    struct answer answer;
    if (size > sizeof ask.address) { errno = EINVAL; return -1; }
    if (fstat(handle, &info)) return -1;
    ask.size = (int64_t)info.st_ino;
    memcpy(&ask.address, address, size);
    if (!tell(&ask, &answer, NULL)) return 0;
    if (errno == EISCONN) return connect(handle, address, size);  // 非阻塞的连接，再问一次连上没有。
    return -1;
}

static int my_getaddrinfo(const char *host, const char *service, const struct addrinfo *want, struct addrinfo **out) {
    struct ask ask = {.what = ASK_RESOLVE, .flag = want ? want->ai_family : AF_UNSPEC};
    struct answer answer;
    if (!host || strlen(host) >= PATH_MAX) return EAI_NONAME;
    strcpy(ask.path, host);
    if (tell(&ask, &answer, NULL)) return answer.error == EHOSTUNREACH ? (int)answer.value : EAI_FAIL;
    // 端口在这边解，不必问 App。
    struct addrinfo numeric = {.ai_family = AF_INET, .ai_socktype = SOCK_STREAM, .ai_flags = AI_NUMERICHOST}, *port = NULL;
    in_port_t number = 0;
    if (service) {
        int code = getaddrinfo("0.0.0.0", service, &numeric, &port);
        if (code) return code;
        number = ((struct sockaddr_in *)port->ai_addr)->sin_port;
        freeaddrinfo(port);
    }
    *out = NULL;
    for (int i = (int)answer.value - 1; i >= 0; i--) {
        struct { struct addrinfo info; struct sockaddr_storage address; } *one = calloc(1, sizeof *one);
        one->address = answer.addresses[i];
        int six = one->address.ss_family == AF_INET6;
        if (six) ((struct sockaddr_in6 *)&one->address)->sin6_port = number;
        else ((struct sockaddr_in *)&one->address)->sin_port = number;
        one->info = (struct addrinfo){
            .ai_family = one->address.ss_family,
            .ai_socktype = SOCK_STREAM,
            .ai_protocol = IPPROTO_TCP,
            .ai_addrlen = six ? sizeof(struct sockaddr_in6) : sizeof(struct sockaddr_in),
            .ai_addr = (struct sockaddr *)&one->address,
            .ai_next = *out,
        };
        if (i == 0 && want && want->ai_flags & AI_CANONNAME) one->info.ai_canonname = strdup(host);
        *out = &one->info;
    }
    return *out ? 0 : EAI_NONAME;
}

static void my_freeaddrinfo(struct addrinfo *one) {
    while (one) {
        struct addrinfo *next = one->ai_next;
        free(one->ai_canonname);
        free(one);
        one = next;
    }
}

// ---- 替换 ----

static void *my_dlopen(const char *path, int flags);

#ifndef __ANDROID__
// 在电脑上测：旧的包里用的是这几个名字。
static int my_xstat(int version, const char *path, struct stat *info) { (void)version; return my_stat(path, info); }
static int my_lxstat(int version, const char *path, struct stat *info) { (void)version; return my_lstat(path, info); }
static int my_fxstatat(int version, int at, const char *path, struct stat *info, int flags) {
    (void)version;
    return my_fstatat(at, path, info, flags);
}
static int my_fxstat(int version, int handle, struct stat *info) { (void)version; return my_fstat(handle, info); }
#endif

static const struct { const char *name; void *ours; } table[] = {
#define SAME(name) {#name, (void *)my_##name}
    SAME(open), SAME(openat), {"__open_2", (void *)my_open_2}, {"__openat_2", (void *)my_openat_2}, SAME(fopen),
    SAME(stat), SAME(lstat), SAME(fstat), SAME(fstatat), SAME(access), SAME(faccessat), SAME(mkdir), SAME(mkdirat),
    SAME(unlink), SAME(unlinkat), SAME(rmdir), SAME(remove), SAME(rename), SAME(renameat), SAME(truncate),
    SAME(utimensat), SAME(statvfs), SAME(chmod), SAME(fchmod), SAME(fchmodat), SAME(readlink), SAME(readlinkat), SAME(link),
    SAME(linkat), {"symlink", (void *)my_link}, SAME(symlinkat), SAME(realpath), SAME(getcwd), SAME(chdir), SAME(fchdir),
    SAME(opendir), SAME(fdopendir), SAME(readdir), SAME(rewinddir), SAME(dirfd), SAME(closedir),
    SAME(socket), SAME(connect), SAME(getaddrinfo), SAME(freeaddrinfo), SAME(dlopen),
#ifndef __ANDROID__
    {"open64", (void *)my_open}, {"openat64", (void *)my_openat}, {"__open64_2", (void *)my_open_2},
    {"fopen64", (void *)my_fopen}, {"stat64", (void *)my_stat}, {"lstat64", (void *)my_lstat},
    {"fstat64", (void *)my_fstat}, {"fstatat64", (void *)my_fstatat}, {"__xstat", (void *)my_xstat},
    {"__xstat64", (void *)my_xstat}, {"__lxstat", (void *)my_lxstat}, {"__lxstat64", (void *)my_lxstat},
    {"__fxstat", (void *)my_fxstat}, {"__fxstat64", (void *)my_fxstat}, {"__fxstatat64", (void *)my_fxstatat}, {"truncate64", (void *)my_truncate},
    {"statvfs64", (void *)my_statvfs}, {"readdir64", (void *)my_readdir},
#endif
};

static void *ours(const char *name) {
    for (size_t i = 0; i < sizeof table / sizeof *table; i++) if (!strcmp(table[i].name, name)) return table[i].ours;
    return NULL;
}

// 系统的库不动：它们自己要用真的，何况别的进程也在用同一份内存。
static int is_ours_to_patch(const struct dl_phdr_info *info) {
    static const char *const skip[] = {"/system/", "/apex/", "/vendor/", "/product/", "libc.so", "libm.so", "libdl.so",
        "ld-linux", "ld-musl", "linux-vdso", "libresolv", "libpthread", "libsandbox.so"};
    if (!info->dlpi_name || !*info->dlpi_name) return 0;
    for (size_t i = 0; i < sizeof skip / sizeof *skip; i++) if (strstr(info->dlpi_name, skip[i])) return 0;
    return 1;
}

static void patch_slot(void **slot, void *to) {
    if (*slot == to) return;
    // 装载后这一页通常已设为只读。
    size_t page = (size_t)sysconf(_SC_PAGESIZE);
    void *start = (void *)((uintptr_t)slot & ~(page - 1));
    if (mprotect(start, page, PROT_READ | PROT_WRITE)) return;
    *slot = to;
}

static int patch_library(struct dl_phdr_info *info, size_t size, void *unused) {
    (void)size, (void)unused;
    if (!is_ours_to_patch(info)) return 0;
    const ElfW(Dyn) *dynamic = NULL;
    for (int i = 0; i < info->dlpi_phnum; i++) {
        if (info->dlpi_phdr[i].p_type == PT_DYNAMIC) dynamic = (void *)(info->dlpi_addr + info->dlpi_phdr[i].p_vaddr);
    }
    const ElfW(Sym) *symbols = NULL;
    const char *names = NULL;
    const ElfW(Rela) *relocations[2] = {0};
    size_t sizes[2] = {0};
    for (const ElfW(Dyn) *d = dynamic; d && d->d_tag != DT_NULL; d++) {
        // glibc 把这里改成了真实地址，bionic 留着相对的。
        uintptr_t at = d->d_un.d_ptr < info->dlpi_addr ? d->d_un.d_ptr + info->dlpi_addr : d->d_un.d_ptr;
        switch (d->d_tag) {
            case DT_SYMTAB: symbols = (void *)at; break;
            case DT_STRTAB: names = (void *)at; break;
            case DT_RELA: relocations[0] = (void *)at; break;
            case DT_RELASZ: sizes[0] = d->d_un.d_val; break;
            case DT_JMPREL: relocations[1] = (void *)at; break;
            case DT_PLTRELSZ: sizes[1] = d->d_un.d_val; break;
        }
    }
    if (!symbols || !names) return 0;
    for (int kind = 0; kind < 2; kind++) {
        for (size_t i = 0; relocations[kind] && i < sizes[kind] / sizeof(ElfW(Rela)); i++) {
            const ElfW(Rela) *one = &relocations[kind][i];
            const ElfW(Sym) *symbol = &symbols[ELF64_R_SYM(one->r_info)];
            if (symbol->st_shndx != SHN_UNDEF || !symbol->st_name) continue;
            void *to = ours(names + symbol->st_name);
            if (to) patch_slot((void **)(info->dlpi_addr + one->r_offset), to);
        }
    }
    return 0;
}

// ---- 装载动态库 ----

// 装过的不再装：每次放进内存的都是新的一份，系统认不出是同一个。
static struct loaded { char *path; void *library; struct loaded *next; } *loaded;

static void *load_file(const char *path, int flags);

// 文件里的虚拟地址 → 内容里的位置，越界为空。
static const char *at_address(const char *content, size_t size, ElfW(Addr) address) {
    const ElfW(Ehdr) *head = (const void *)content;
    const ElfW(Phdr) *parts = (const void *)(content + head->e_phoff);
    for (int i = 0; i < head->e_phnum; i++) {
        if (parts[i].p_type != PT_LOAD || address < parts[i].p_vaddr) continue;
        size_t offset = address - parts[i].p_vaddr;
        if (offset < parts[i].p_filesz && parts[i].p_offset + offset < size) return content + parts[i].p_offset + offset;
    }
    return NULL;
}

enum { DEEPEST = 16 };

// 依赖的库先装好：系统只在磁盘上找，找不到我们的。随库带来的按 RUNPATH 找（numpy 的在旁边的
// numpy.libs 里），公用的在 [libraries] 里，都没有的是系统自己的。
// 两个库互相依赖时没有先后可言，到 [DEEPEST] 层为止，由系统报缺了谁。
static void load_needed(const char *path, const char *content, size_t size, int flags) {
    static int depth;
    const ElfW(Ehdr) *head = (const void *)content;
    if (depth == DEEPEST) return;
    if (size < sizeof *head || memcmp(head->e_ident, ELFMAG, SELFMAG) ||
        head->e_phoff + (size_t)head->e_phnum * sizeof(ElfW(Phdr)) > size) return;
    const ElfW(Phdr) *parts = (const void *)(content + head->e_phoff);
    const ElfW(Dyn) *dynamic = NULL;
    size_t count = 0;
    for (int i = 0; i < head->e_phnum; i++) {
        if (parts[i].p_type != PT_DYNAMIC || parts[i].p_offset + parts[i].p_filesz > size) continue;
        dynamic = (const void *)(content + parts[i].p_offset);
        count = parts[i].p_filesz / sizeof *dynamic;
    }
    const char *names = NULL, *folders = NULL;
    for (size_t i = 0; i < count; i++) {
        if (dynamic[i].d_tag == DT_STRTAB) names = at_address(content, size, dynamic[i].d_un.d_ptr);
    }
    if (!names) return;
    for (size_t i = 0; i < count; i++) {
        if (dynamic[i].d_tag == DT_RUNPATH || dynamic[i].d_tag == DT_RPATH) folders = names + dynamic[i].d_un.d_val;
    }
    static const char origin[] = "$ORIGIN";
    int folder_length = (int)(strrchr(path, '/') - path);
    for (size_t i = 0; i < count; i++) {
        if (dynamic[i].d_tag != DT_NEEDED) continue;
        const char *name = names + dynamic[i].d_un.d_val;
        int found = 0;
        for (const char *folder = folders; folder && !found; folder = strchr(folder, ':') ? strchr(folder, ':') + 1 : NULL) {
            if (strncmp(folder, origin, sizeof origin - 1)) continue;
            const char *rest = folder + sizeof origin - 1;
            char near[PATH_MAX], whole[PATH_MAX];
            if (snprintf(near, sizeof near, "%.*s%.*s/%s", folder_length, path, (int)strcspn(rest, ":"), rest,
                         name) >= PATH_MAX) continue;
            if (absolute(AT_FDCWD, near, whole) || my_access(whole, R_OK)) continue;
            depth++;
            found = load_file(whole, flags) != NULL;
            depth--;
        }
        char common[PATH_MAX];
        if (found || snprintf(common, sizeof common, "%s/%s", libraries, name) >= PATH_MAX || my_access(common, R_OK)) continue;
        depth++;
        load_file(common, flags);
        depth--;
    }
}

// 文件在 App 那边的：要来内容放进内存，再从内存装载。
static void *load_file(const char *path, int flags) {
    for (struct loaded *one = loaded; one; one = one->next) if (!strcmp(one->path, path)) return one->library;
    struct stat info;
    int from = my_open(path, O_RDONLY | O_CLOEXEC);
    if (from < 0 || fstat(from, &info)) return dlopen(path, flags);  // 让它留下找不到的说明。
    size_t size = (size_t)info.st_size, got = 0;
    int memory = (int)syscall(SYS_memfd_create, "library", 1 /* MFD_CLOEXEC */);
    char *content = MAP_FAILED;
    if (memory >= 0 && !ftruncate(memory, info.st_size)) {
        content = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, memory, 0);
    }
    if (content != MAP_FAILED) {
        for (ssize_t some; got < size && (some = read(from, content + got, size - got)) > 0; ) got += (size_t)some;
        load_needed(path, content, size, flags);
        munmap(content, size);
    }
    close(from);
    void *library;
#ifdef __ANDROID__
    android_dlextinfo how = {.flags = ANDROID_DLEXT_USE_LIBRARY_FD, .library_fd = memory};
    library = android_dlopen_ext(strrchr(path, '/') + 1, flags, &how);
    close(memory);
#else
    // glibc 按路径认库，句柄关掉后编号会重用，所以留着不关。
    char link[64];
    snprintf(link, sizeof link, "/proc/self/fd/%d", memory);
    library = dlopen(link, flags);
#endif
    if (library) {
        struct loaded *one = malloc(sizeof *one);
        *one = (struct loaded){strdup(path), library, loaded};
        loaded = one;
    }
    return library;
}

// Python 装载扩展走这里（有 GIL，不会同时进来两个）；装完把新来的库也替换掉。
static void *my_dlopen(const char *path, int flags) {
    char whole[PATH_MAX];
    int theirs = path && strchr(path, '/') && !absolute(AT_FDCWD, path, whole) && !is_system(whole);
    void *library = theirs ? load_file(whole, flags) : dlopen(path, flags);
    if (library) dl_iterate_phdr(patch_library, NULL);
    return library;
}

void *redirect_load(const char *path, int flags) { return my_dlopen(path, flags); }

void redirect_start(int to, const char *cwd, const char *shared) {
    channel = to;
    libraries = shared;
    strcpy(here, cwd);
    dl_iterate_phdr(patch_library, NULL);
}
