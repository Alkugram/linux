#define _GNU_SOURCE
#include "alkucloud.h"
#include <execinfo.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// AlkuGramCrashReporter's handler on the Mac. Inside it only calls that are safe in a signal handler: all it writes is ready.
static char *report_path, *report_header;
static size_t header_length;
static int handling;
// The recovery window's mark (alkucloud_mark_crashes): says nothing but the signal and how long the program ran.
static char *marker_path;
static struct timespec marker_start;
static int marker_on;

static void put(int fd, const char *text, size_t length) {
    while (length > 0) {
        ssize_t count = write(fd, text, length);
        if (count <= 0) return;
        text += count; length -= (size_t)count;
    }
}
static void put_number(int fd, long value) {
    char digits[24];
    size_t at = sizeof digits;
    do { digits[--at] = (char)('0' + value % 10); value /= 10; } while (value > 0);
    put(fd, digits + at, sizeof digits - at);
}
static void put_name(int fd, int number) {
    switch (number) {
    case SIGSEGV: put(fd, "SIGSEGV", 7); break;
    case SIGBUS: put(fd, "SIGBUS", 6); break;
    case SIGILL: put(fd, "SIGILL", 6); break;
    case SIGFPE: put(fd, "SIGFPE", 6); break;
    case SIGTRAP: put(fd, "SIGTRAP", 7); break;
    case SIGABRT: put(fd, "SIGABRT", 7); break;
    default: put(fd, "SIGNAL", 6);
    }
}

static void crashed(int number) {
    int expected = 0;
    // Only the first crashing thread writes.
    if (__atomic_compare_exchange_n(&handling, &expected, 1, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
        if (__atomic_load_n(&marker_on, __ATOMIC_SEQ_CST)) {
            struct timespec now;
            clock_gettime(CLOCK_MONOTONIC, &now);
            int mark = open(marker_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
            if (mark >= 0) {
                put_number(mark, number); put(mark, " ", 1);
                put_number(mark, (now.tv_sec - marker_start.tv_sec) * 1000 + (now.tv_nsec - marker_start.tv_nsec) / 1000000);
                put(mark, "\n", 1);
                close(mark);
            }
        }
        int fd = !report_path ? -1 : open(report_path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
        if (fd >= 0) {
            put(fd, "kind=", 5); put_name(fd, number);
            put(fd, "\ntime=", 6); put_number(fd, (long)time(NULL));
            put(fd, "\n", 1); put(fd, report_header, header_length);
            put(fd, "reason=Signal ", 14); put_number(fd, number);
            put(fd, "\n--stack--\n", 11);
            void *frames[128];
            backtrace_symbols_fd(frames, backtrace(frames, 128), fd);
            close(fd);
        }
    }
    signal(number, SIG_DFL);
    raise(number);
}

static void watch(void) {
    static int watching;
    if (watching) return;
    watching = 1;
    // A stack of its own for the main thread's handler: an overflowed one has no room left.
    static char spare[65536];
    stack_t other = { .ss_sp = spare, .ss_size = sizeof spare };
    sigaltstack(&other, NULL);
    static const int signals[] = { SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP, SIGABRT };
    struct sigaction action;
    memset(&action, 0, sizeof action);
    action.sa_handler = crashed;
    action.sa_flags = SA_ONSTACK;
    sigemptyset(&action.sa_mask);
    for (size_t i = 0; i < sizeof signals / sizeof *signals; i++) sigaction(signals[i], &action, NULL);
}

int alkucloud_mark_crashes(const char *path) {
    __atomic_store_n(&marker_on, 0, __ATOMIC_SEQ_CST);
    if (!path) return 0;
    // The path before is kept: a handler may be reading it.
    char *copy = strdup(path);
    if (!copy) return -1;
    marker_path = copy;
    clock_gettime(CLOCK_MONOTONIC, &marker_start);
    __atomic_store_n(&marker_on, 1, __ATOMIC_SEQ_CST);
    watch();
    return 0;
}

int alkucloud_catch_crashes(const char *path, const char *header) {
    if (report_path) return 0;
    report_header = strdup(header);
    char *copy = strdup(path);
    if (!copy || !report_header) return -1;
    header_length = strlen(report_header);
    report_path = copy;
    // The first call loads libgcc, which a handler must not do.
    void *frames[2];
    backtrace(frames, 2);
    watch();
    return 0;
}
