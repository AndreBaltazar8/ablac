// Waves of short-lived pthreads call one export of a library that uses abla/runtime/emutls (foreign-lib.ab), and the
// library's live heap bytes are read before and after (tools/test-emutls.sh, #826):
//   foreign-driver <library> <waves> <threads per wave> <bytes allowed before a reclaim>
// Every thread ends before the next wave starts and the main thread joins it. The first wave warms the library up (the
// key, the counters); the bytes live after the others must be the bytes live before them, once abla_emutls_reclaim has
// swept: on macOS a pthread key's destructor has freed each thread's table as the thread ended (allowed 0 before the sweep);
// on Linux a later thread's registration finds the ended threads by tgkill and frees them, lazily, so a bounded few
// are still there before the sweep. Exits 0 only when every call answered 1, no byte is left after the sweep and no
// more than the allowed bytes before it.
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
// macOS's <ucontext.h> refuses to compile unless _XOPEN_SOURCE is defined ("The deprecated ucontext routines require
// _XOPEN_SOURCE"); _DARWIN_C_SOURCE keeps dladdr and backtrace visible beside it.
#if defined(__APPLE__)
#ifndef _XOPEN_SOURCE
#define _XOPEN_SOURCE 700
#endif
#ifndef _DARWIN_C_SOURCE
#define _DARWIN_C_SOURCE
#endif
#endif
#include <dlfcn.h>
#include <execinfo.h>
#include <signal.h>
#include <string.h>
#include <ucontext.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

typedef int64_t (*export_function)(int64_t);

// A trap in the library ends the process with SIGILL and no word (master CI, Intel macOS, 2026-11-19: "exit 132:"). The handler says
// where: the faulting address and the calls above it, each as an offset into its image (tools/test-emutls.sh turns the
// offsets of the library into symbols with nm), and then lets the signal take its course.
static void *fault_pc(void *context) {
    ucontext_t *uc = context;
#if defined(__APPLE__) && defined(__x86_64__)
    return (void *)uc->uc_mcontext->__ss.__rip;
#elif defined(__APPLE__) && defined(__aarch64__)
    return (void *)uc->uc_mcontext->__ss.__pc;
#elif defined(__linux__) && defined(__x86_64__)
    return (void *)uc->uc_mcontext.gregs[REG_RIP];
#else
    (void)uc;
    return 0;
#endif
}

static void say_address(const char *label, void *address) {
    Dl_info info;
    if (address && dladdr(address, &info) && info.dli_fname) {
        fprintf(stderr, "emutls-trap: %s offset 0x%lx in %s (%s)\n", label, (unsigned long)((char *)address - (char *)info.dli_fbase),
                info.dli_fname, info.dli_sname ? info.dli_sname : "?");
    } else fprintf(stderr, "emutls-trap: %s address %p\n", label, address);
}

static volatile int trapped;

static void on_trap(int signal_number, siginfo_t *info, void *context) {
    (void)info;
    if (__sync_lock_test_and_set(&trapped, 1)) { sleep(30); return; }
    fprintf(stderr, "emutls-trap: signal %d\n", signal_number);
    say_address("at", fault_pc(context));
    void *frames[24];
    int count = backtrace(frames, 24);
    for (int index = 0; index < count; index++) say_address("frame", frames[index]);
    fflush(stderr);
    signal(signal_number, SIG_DFL);
}

struct job {
    export_function function;
    int64_t number;
    int64_t result;
};

static void *run_job(void *argument) {
    struct job *job = argument;
    job->result = job->function(job->number);
    return 0;
}

// Starts a thread. A refusal is the system's: with the limits it says whether the test has room for its threads at all.
static int start(pthread_t *handle, void *(*body)(void *), struct job *job, int index, int threads) {
    int error = pthread_create(handle, 0, body, job);
    if (error == 0) return 0;
    struct rlimit space, stack;
    getrlimit(RLIMIT_AS, &space);
    getrlimit(RLIMIT_STACK, &stack);
    printf("pthread_create, thread %d of %d: %s (limits: address space %lld MB, stack %lld KB; -1 for none)\n", index + 1, threads, strerror(error),
           space.rlim_cur == RLIM_INFINITY ? -1LL : (long long)(space.rlim_cur >> 20), stack.rlim_cur == RLIM_INFINITY ? -1LL : (long long)(stack.rlim_cur >> 10));
    fflush(stdout);
    return error;
}

static int wave(export_function touch, int threads, int64_t first) {
    struct job *jobs = calloc(threads, sizeof *jobs);
    pthread_t *handles = calloc(threads, sizeof *handles);
    int failed = 0;
    for (int index = 0; index < threads; index++) {
        jobs[index].function = touch;
        jobs[index].number = first + index;
        if (start(&handles[index], run_job, &jobs[index], index, threads) != 0) return 1;
    }
    for (int index = 0; index < threads; index++) {
        pthread_join(handles[index], 0);
        if (jobs[index].result != 1) failed = 1;
    }
    free(jobs);
    free(handles);
    return failed;
}

// First use: a process that has just loaded the library, and threads that all make their first call at the same moment
// (they wait on a flag, then touch): the pthread key of the macOS build is made by whichever thread gets there first while the
// others have to wait for it (a thread that saw the key "being made" once used the key -2: pthread_setspecific EINVAL, master CI
// on macOS Intel, intermittent). One fresh process per round, so the library's key does not exist yet.
static volatile int go;

static void *run_job_after_go(void *argument) {
    while (!go) { }
    return run_job(argument);
}

static int first_use_round(const char *path, int threads) {
    void *library = dlopen(path, RTLD_NOW);
    if (!library) return 3;
    export_function setup = (export_function)dlsym(library, "abla_emutls_setup");
    export_function touch = (export_function)dlsym(library, "abla_emutls_touch");
    if (!setup || !touch) return 3;
    setup(0);
    struct job *jobs = calloc(threads, sizeof *jobs);
    pthread_t *handles = calloc(threads, sizeof *handles);
    for (int index = 0; index < threads; index++) {
        jobs[index].function = touch;
        jobs[index].number = 1 + index;
        if (start(&handles[index], run_job_after_go, &jobs[index], index, threads) != 0) return 4;
    }
    usleep(2000);
    go = 1;
    int failed = 0;
    for (int index = 0; index < threads; index++) {
        pthread_join(handles[index], 0);
        if (jobs[index].result != 1) failed = 1;
    }
    return failed;
}

static int first_use_rounds(const char *path, int rounds, int threads) {
    for (int round = 0; round < rounds; round++) {
        pid_t child = fork();
        if (child < 0) return 5;
        if (child == 0) _exit(first_use_round(path, threads));
        int status = 0;
        waitpid(child, &status, 0);
        if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
            printf("first use, round %d: child status %d\n", round, status);
            return 1;
        }
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 5) return 2;
    struct sigaction trap;
    memset(&trap, 0, sizeof trap);
    trap.sa_sigaction = on_trap;
    trap.sa_flags = SA_SIGINFO | SA_NODEFER;
    sigaction(SIGILL, &trap, 0);
    sigaction(SIGSEGV, &trap, 0);
    sigaction(SIGBUS, &trap, 0);
    long long allowed = atoll(argv[4]);
    if (first_use_rounds(argv[1], 40, 16) != 0) return 6;
    void *library = dlopen(argv[1], RTLD_NOW);
    if (!library) { printf("dlopen: %s\n", dlerror()); return 3; }
    export_function setup = (export_function)dlsym(library, "abla_emutls_setup");
    export_function touch = (export_function)dlsym(library, "abla_emutls_touch");
    export_function live = (export_function)dlsym(library, "abla_emutls_live");
    export_function reclaim = (export_function)dlsym(library, "abla_emutls_reclaim");
    if (!setup || !touch || !live || !reclaim) { printf("dlsym: %s\n", dlerror()); return 3; }
    int waves = atoi(argv[2]), threads = atoi(argv[3]);
    setup(0);
    int failed = wave(touch, threads, 1);
    // A joined thread can still answer tgkill for a moment (the kernel wakes the joiner before it is gone for good): a sweep
    // leaves that one for the next, so the sweeps repeat, a few milliseconds apart, until the bytes live stop falling.
    reclaim(0); // the warm-up wave's ended threads: the baseline is what is live with none waiting
    usleep(50000);
    reclaim(0);
    int64_t before = live(0);
    for (int round = 0; round < waves; round++) failed |= wave(touch, threads, 1 + round);
    int64_t pending = live(0) - before;
    int64_t found = reclaim(0);
    int64_t left = live(0) - before;
    for (int again = 0; again < 200 && left != 0; again++) {
        usleep(5000);
        found += reclaim(0);
        left = live(0) - before;
    }
    printf("emutls foreign threads: %d threads, %lld bytes waiting before a reclaim (%lld threads found), %lld bytes left after (%lld live before)%s\n",
           waves * threads, (long long)pending, (long long)found, (long long)left, (long long)before, failed ? ", a call failed" : "");
    return failed || left != 0 || pending > allowed;
}
