#define _GNU_SOURCE
#include "alkuplugins.h"
#include <errno.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int statm = -1;
static pid_t client;
static size_t memory_limit;
static _Atomic long long deadline; // 0: no call is running

static long long now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

static long long cpu_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

int alkubox_enter(void) {
    client = getppid();
    // Whatever prints goes to standard error; the messages have a file of their own.
    int output = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3);
    if (output < 0) return -1;
    if (output != 3) { if (dup2(output, 3) < 0) return -1; output = 3; }
    dup2(STDERR_FILENO, STDOUT_FILENO);
    if (syscall(SYS_close_range, 4u, ~0u, 0u) != 0) for (int file = 4; file < 65536; file++) close(file);
    char *keep[] = { "LANG", "TZ" }, *values[2];
    for (int i = 0; i < 2; i++) values[i] = getenv(keep[i]) ? strdup(getenv(keep[i])) : NULL;
    clearenv();
    setenv("LANG", "C.UTF-8", 1); // JavaScriptCore does not expect to find no environment at all
    for (int i = 0; i < 2; i++) if (values[i]) { setenv(keep[i], values[i], 1); free(values[i]); }
    if (chdir("/") != 0) return -1;
    // Killed first when the system runs out of memory; behind the client when it runs out of time.
    int score = open("/proc/self/oom_score_adj", O_WRONLY | O_CLOEXEC);
    if (score >= 0) { ssize_t n = write(score, "1000", 4); (void)n; close(score); }
    setpriority(PRIO_PROCESS, 0, 5);
    return output;
}

static void *watch(void *unused) {
    (void)unused;
    long page = sysconf(_SC_PAGESIZE);
    long long window = now_ms(), used = cpu_ms();
    for (;;) {
        struct timespec pause = { 0, 20 * 1000000 };
        nanosleep(&pause, NULL);
        long long end = atomic_load(&deadline);
        if (end && now_ms() > end) _exit(ALKUBOX_HUNG);
        // Timers that run one after another without a pause are a hang too: half a minute of nothing but computing.
        if (now_ms() - window > 30000) {
            if (cpu_ms() - used > 27000) _exit(ALKUBOX_HUNG);
            window = now_ms(); used = cpu_ms();
        }
        if (getppid() != client) _exit(0);
        char text[128];
        ssize_t count = pread(statm, text, sizeof text - 1, 0);
        if (count <= 0) _exit(ALKUBOX_NO_CAGE);
        text[count] = 0;
        unsigned long whole = 0, resident = 0;
        if (sscanf(text, "%lu %lu", &whole, &resident) == 2 && resident * (size_t)page > memory_limit) _exit(ALKUBOX_MEMORY);
    }
    return NULL;
}

int alkubox_watch(size_t memory) {
    memory_limit = memory;
    statm = open("/proc/self/statm", O_RDONLY | O_CLOEXEC);
    if (statm < 0) return -1;
    pthread_t thread;
    return pthread_create(&thread, NULL, watch, NULL);
}

void alkubox_begin(int milliseconds) { atomic_store(&deadline, now_ms() + milliseconds); }
void alkubox_end(void) { atomic_store(&deadline, 0); }

#if defined(__x86_64__)
#define ARCH AUDIT_ARCH_X86_64
#elif defined(__aarch64__)
#define ARCH AUDIT_ARCH_AARCH64
#else
#error "alkubox: a system call list for this architecture is missing"
#endif

#define LOW(n) (offsetof(struct seccomp_data, args[n])) // little endian
#define HIGH(n) (LOW(n) + 4)
#define LOAD_FIELD(where) BPF_STMT(BPF_LD | BPF_W | BPF_ABS, (where))
#define ANSWER(what) BPF_STMT(BPF_RET | BPF_K, (what))
#define REFUSED (SECCOMP_RET_ERRNO | EPERM)
#define ALLOW(name) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_##name, 0, 1), ANSWER(SECCOMP_RET_ALLOW)

int alkubox_lock(void) {
    unsigned self = (unsigned)getpid();
    struct sock_filter filter[] = {
        LOAD_FIELD(offsetof(struct seccomp_data, arch)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, ARCH, 1, 0),
        ANSWER(SECCOMP_RET_KILL_PROCESS),
        LOAD_FIELD(offsetof(struct seccomp_data, nr)),
        // Files that are open: the pipe to and from the client, standard error, this process's memory counter.
        ALLOW(read), ALLOW(write), ALLOW(writev), ALLOW(pread64), ALLOW(close), ALLOW(lseek), ALLOW(ppoll),
#ifdef SYS_poll
        ALLOW(poll),
#endif
        // Memory, threads, time.
        ALLOW(munmap), ALLOW(mremap), ALLOW(madvise), ALLOW(brk), ALLOW(futex), ALLOW(membarrier), ALLOW(rseq), ALLOW(set_robust_list),
        ALLOW(sched_yield), ALLOW(sched_getaffinity), ALLOW(sched_getparam), ALLOW(sched_getscheduler), ALLOW(getpriority),
        ALLOW(clock_gettime), ALLOW(clock_getres), ALLOW(clock_nanosleep), ALLOW(nanosleep), ALLOW(gettimeofday), ALLOW(restart_syscall),
        ALLOW(rt_sigaction), ALLOW(rt_sigprocmask), ALLOW(rt_sigreturn), ALLOW(rt_sigsuspend), ALLOW(sigaltstack),
        ALLOW(getpid), ALLOW(getppid), ALLOW(gettid), ALLOW(getuid), ALLOW(geteuid), ALLOW(getgid), ALLOW(getegid),
        ALLOW(getrandom), ALLOW(getrusage), ALLOW(sysinfo), ALLOW(uname), ALLOW(exit), ALLOW(exit_group),
        // Memory that is not executable.
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_mmap, 1, 0),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_mprotect, 0, 4),
        LOAD_FIELD(LOW(2)),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, PROT_EXEC, 1, 0),
        ANSWER(SECCOMP_RET_ALLOW),
        ANSWER(REFUSED),
        // Signals to its own threads (the garbage collector stops them so).
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_tgkill, 0, 4),
        LOAD_FIELD(LOW(0)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, self, 0, 1),
        ANSWER(SECCOMP_RET_ALLOW),
        ANSWER(REFUSED),
        // Threads, not processes. clone3 hides its flags behind a pointer: glibc takes clone when there is none.
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_clone3, 0, 1),
        ANSWER(SECCOMP_RET_ERRNO | ENOSYS),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_clone, 0, 4),
        LOAD_FIELD(LOW(0)),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, CLONE_THREAD, 0, 1),
        ANSWER(SECCOMP_RET_ALLOW),
        ANSWER(REFUSED),
        // A thread's name and a memory area's.
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_prctl, 0, 5),
        LOAD_FIELD(LOW(0)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, PR_SET_NAME, 1, 0),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0x53564d41 /* PR_SET_VMA */, 0, 1),
        ANSWER(SECCOMP_RET_ALLOW),
        ANSWER(REFUSED),
        // open, socket, connect, execve, fork, kill, ptrace, ioctl, io_uring, mount … and whatever comes to be later. (x86-64's other
        // numbers, 0x40000000 and up, are among them.)
        ANSWER(REFUSED),
    };
    struct sock_fprog program = { sizeof filter / sizeof *filter, filter };
    struct rlimit none = { 0, 0 };
    setrlimit(RLIMIT_CORE, &none);
    setrlimit(RLIMIT_FSIZE, &none);
    // The process's memory is not for others of the same user, nor its own through /proc.
    if (prctl(PR_SET_DUMPABLE, 0, 0, 0, 0) != 0 || prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) return -1;
    // For the threads there are already too.
    if (syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, SECCOMP_FILTER_FLAG_TSYNC, &program) != 0) return -1;
    return *alkubox_probe() ? -1 : 0;
}

const char *alkubox_probe(void) {
    static char through[256];
    through[0] = 0;
#define TRY(name, works) do { if (works) { strcat(through, name " "); } } while (0)
    TRY("open", open("/etc/passwd", O_RDONLY) >= 0);
    TRY("create", open("/tmp/alkugram-plugin-probe", O_WRONLY | O_CREAT, 0600) >= 0);
    TRY("stat", access("/etc/passwd", F_OK) == 0);
    TRY("socket", socket(AF_INET, SOCK_STREAM, 0) >= 0);
    TRY("unix", socket(AF_UNIX, SOCK_STREAM, 0) >= 0);
    TRY("signal", kill(getppid(), 0) == 0);
    TRY("exec", mmap(NULL, 4096, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0) != MAP_FAILED);
    TRY("run", execl("/bin/true", "true", (char *)NULL) == 0);
    pid_t child = (pid_t)syscall(SYS_clone, SIGCHLD, 0, 0, 0, 0);
    if (child == 0) _exit(0);
    TRY("fork", child > 0);
#undef TRY
    return through;
}
