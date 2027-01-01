// The C side of main.ab: functions that take their time, call back, jump over a callback, end the thread, fork and set errno.
#include <errno.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <time.h>
#include <unistd.h>

static void wait_ms(int64_t ms) {
    struct timespec left = { ms / 1000, (ms % 1000) * 1000000 };
    while (nanosleep(&left, &left) != 0 && errno == EINTR) {}
}

int64_t probe_wait(int64_t ms) { wait_ms(ms); return ms; }

// Reads the bytes only after the wait: how many are not the text's own (letters a to h).
int64_t probe_read_late(const char *bytes, int64_t size, int64_t ms) {
    int64_t wrong = 0;
    wait_ms(ms);
    for (int64_t index = 0; index < size; index++) if (bytes[index] < 'a' || bytes[index] > 'h') wrong++;
    return wrong;
}

// The same for texts whose addresses and sizes are in a structure, as an iovec's are.
struct piece { const char *bytes; int64_t size; };
int64_t probe_read_pieces(const struct piece *pieces, int64_t count, int64_t ms) {
    int64_t wrong = 0;
    wait_ms(ms);
    for (int64_t index = 0; index < count; index++) wrong += probe_read_late(pieces[index].bytes, pieces[index].size, 0);
    return wrong;
}

// The same two through an address, as a library looked up at run time is called.
int64_t probe_wait_address(void) { return (int64_t)(intptr_t)probe_wait; }
static int64_t changed;
static void read_late(const char *bytes, int64_t size, int64_t ms, int64_t unused) {
    (void)unused;
    changed = probe_read_late(bytes, size, ms);
}
int64_t probe_read_late_address(void) { return (int64_t)(intptr_t)read_late; }
int64_t probe_changed(void) { return changed; }

int64_t probe_call_back(int64_t (*back)(int64_t), int64_t value, int64_t ms) {
    wait_ms(ms);
    int64_t result = back(value);
    wait_ms(ms);
    return result;
}

// The program's exported functions, by name.
int64_t program_back(int64_t value);
int32_t program_around(int64_t value, int64_t *result, char *message, uint64_t capacity, uint64_t *length);
int64_t probe_exports(int64_t value, int64_t ms) {
    wait_ms(ms);
    int64_t result = program_back(value);
    wait_ms(ms);
    return result;
}
int64_t probe_contained(int64_t value, int64_t ms) {
    char message[64];
    int64_t result = 0;
    uint64_t length = 0;
    int32_t status = program_around(value, &result, message, sizeof message, &length);
    wait_ms(ms);
    return status == 1 && length > 15 && message[0] == 'c';
}

// (sigsetjmp: both of its ends come from the C library, whatever the program itself links as _setjmp.)
static __thread sigjmp_buf place;
void probe_jump(void) { siglongjmp(place, 1); }
int64_t probe_jump_over(int64_t (*back)(int64_t), int64_t value) {
    if (sigsetjmp(place, 0) != 0) return 1;
    back(value);
    return 0;
}

// Ends the calling thread after `ms` milliseconds, by pthread_exit or by pthread_cancel. The destructor of a thread key runs on the same
// stack once the frames of the thread's functions are gone: it writes over where they were and stays there for a while.
static pthread_key_t ending;
static pthread_once_t ending_once = PTHREAD_ONCE_INIT;
static int64_t ended;
__attribute__((noinline)) static void write_over(void *value) {
    (void)value;
    volatile unsigned char where_frames_were[65536];
    for (size_t index = 0; index < sizeof where_frames_were; index++) where_frames_were[index] = 0x5a;
    wait_ms(60);
    __atomic_add_fetch(&ended, where_frames_were[7] == 0x5a, __ATOMIC_SEQ_CST);
}
static void make_ending(void) { pthread_key_create(&ending, write_over); }
void probe_end_thread(int64_t ms, int64_t cancel) {
    pthread_once(&ending_once, make_ending);
    pthread_setspecific(ending, &ended);
    wait_ms(ms);
    if (cancel) {
        pthread_cancel(pthread_self());
        for (;;) pthread_testcancel();
    }
    pthread_exit(NULL);
}
int64_t probe_ended(void) { return __atomic_load_n(&ended, __ATOMIC_SEQ_CST); }

int64_t probe_fork(int64_t ms) { wait_ms(ms); return fork(); }

int64_t probe_fail(int64_t ms) { wait_ms(ms); errno = 1234; return -1; }
int64_t probe_errno(void) { return errno; }

int64_t probe_signal(void (*handler)(int32_t), int64_t ms) {
    signal(SIGUSR1, handler);
    wait_ms(ms);
    raise(SIGUSR1);
    wait_ms(ms);
    return 1;
}
