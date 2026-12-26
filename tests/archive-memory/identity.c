// Test-only Linux fixture. Give each visit to a sparse regular file its own
// identity, as if each layer contained a separate copy. Never use on a backup.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <sys/stat.h>
static unsigned long long visits;
int fstatat(int fd, const char *path, struct stat *st, int flags) {
    static int (*real_stat)(int, const char *, struct stat *, int);
    if (!real_stat) real_stat = dlsym(RTLD_NEXT, "fstatat");
    int rc = real_stat(fd, path, st, flags);
    if (!rc && S_ISREG(st->st_mode) && path[0] == 'f') {
        st->st_ino = (1ULL << 48) + ++visits;
        if (visits % 40000 == 0) fprintf(stderr, "Synthetic regular file visits: %llu\n", visits);
    }
    return rc;
}

// For the single-root run, each real layer directory opens the same usr
// fixture. The real directory names and parent traversal stay visible to tar.
#include <fcntl.h>
#include <stdarg.h>
#include <string.h>
int openat(int fd, const char *path, int flags, ...) {
    static int (*real_open)(int, const char *, int, ...);
    if (!real_open) real_open = dlsym(RTLD_NEXT, "openat");
    int mode = 0;
    if (flags & O_CREAT) {
        va_list ap;
        va_start(ap, flags);
        mode = va_arg(ap, int);
        va_end(ap);
    }
    if (!strcmp(path, "usr")) return real_open(AT_FDCWD, "base/usr", flags, mode);
    return real_open(fd, path, flags, mode);
}
int __openat_2(int fd, const char *path, int flags) {
    return openat(fd, path, flags);
}
