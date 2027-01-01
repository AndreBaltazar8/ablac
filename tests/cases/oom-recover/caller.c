// Calls the checked exports of library.ab under an address-space limit that makes a request of the heap fail: the export
// reports the out-of-memory panic (status 1), and the calls after it, on this thread and on a thread the host makes, run
// at once and read back what they wrote. Before, the heap's lock stayed held by the abandoned request and the next call
// waited for it for ever.
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

typedef int32_t (*export_fn)(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t abla_grab_array(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t abla_grab_region(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t abla_grab_many(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t abla_verify(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t abla_bump(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t abla_keep(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t abla_checkpoints(int64_t, int64_t *, char *, uint64_t, uint64_t *);

static int failures = 0;

static void expect(int condition, const char *what) {
    if (!condition) {
        fprintf(stderr, "oom recover: %s\n", what);
        failures = failures + 1;
    }
}

static long address_space(void) {
    long pages = 0, resident = 0;
    FILE *file = fopen("/proc/self/statm", "r");
    if (file == NULL) return 0;
    if (fscanf(file, "%ld %ld", &pages, &resident) != 2) pages = 0;
    fclose(file);
    return pages * 4096;
}

// Only the soft limit moves, so that it can be lifted again.
static void limit(long extra) {
    struct rlimit rl;
    getrlimit(RLIMIT_AS, &rl);
    rl.rlim_cur = address_space() + extra;
    setrlimit(RLIMIT_AS, &rl);
}

static void unlimit(void) {
    struct rlimit rl;
    getrlimit(RLIMIT_AS, &rl);
    rl.rlim_cur = rl.rlim_max;
    setrlimit(RLIMIT_AS, &rl);
}

static int refused_within(export_fn function, int64_t count, char *message, uint64_t capacity, long extra) {
    int64_t result = 0;
    uint64_t length = 0;
    memset(message, 0, capacity);
    limit(extra);
    int32_t status = function(count, &result, message, capacity, &length);
    unlimit();
    return status == 1 && length > 14 && memcmp(message, "out of memory:", 14) == 0;
}

static int refused(export_fn function, int64_t count, char *message, uint64_t capacity) {
    return refused_within(function, count, message, capacity, 64L << 20);
}

// Takes small tracked objects under a limit with no room for a new mapping until the heap refuses one: what is left of the
// heap's last mapping is then smaller than the next small request, so the call that follows (a shared block, a list that
// grows) has to ask the system, and is refused. That the refused request is the one asked about is not forced: the calls
// after it must run either way.
static int refused_small(export_fn function, int64_t count, char *message, uint64_t capacity) {
    int64_t result = 0;
    uint64_t length = 0;
    // The registry grown first, so that it is the heap's last mapping that runs out, not the registry's room.
    abla_keep(1000000, &result, message, capacity, &length);
    limit(0);
    int taken = 0;
    while (taken < 4000000 && abla_keep(1, &result, message, capacity, &length) == 0) taken++;
    memset(message, 0, capacity);
    int32_t status = function(count, &result, message, capacity, &length);
    unlimit();
    if (getenv("OOM_RECOVER_TRACE") != NULL) fprintf(stderr, "refused_small: %d taken, status %d\n", taken, status);
    return status == 1 && length > 14 && memcmp(message, "out of memory:", 14) == 0;
}

static void *later(void *status) {
    int64_t result = 0;
    char message[128];
    uint64_t length = 0;
    *(int32_t *)status = abla_verify(1000, &result, message, sizeof message, &length);
    if (*(int32_t *)status == 0 && result != 3890 + 100) *(int32_t *)status = 99;
    return NULL;
}

// Refused again and again while other threads are: each time the export reports it.
static void *refusals(void *wrong) {
    char message[128];
    for (int round = 0; round < 300; round++) {
        int64_t result = 0;
        uint64_t length = 0;
        memset(message, 0, sizeof message);
        int32_t status = abla_grab_array(400000000, &result, message, sizeof message, &length);
        if (status != 1 || memcmp(message, "out of memory:", 14) != 0) *(int *)wrong += 1;
    }
    return NULL;
}

int main(void) {
    alarm(120);
    char message[256];
    int64_t result = 0;
    uint64_t length = 0;
    expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100, "verify before");
    // The first transaction: its shared state is a raw allocation made under the global lock.
    refused_small(abla_bump, 1, message, sizeof message);
    expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100, "verify after the transaction");
    expect(abla_bump(1, &result, message, sizeof message, &length) == 0 && (result == 1 || result == 2), "the transaction runs after the refusal");
    for (int round = 0; round < 6; round++) {
        export_fn function = round % 3 == 0 ? abla_grab_array : round % 3 == 1 ? abla_grab_region : abla_grab_many;
        int64_t count = round % 3 == 2 ? 50000000 : 400000000;
        expect(refused(function, count, message, sizeof message), "a request the system refuses reports out of memory");
        expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100,
               "the call after a refused request runs and reads back what it wrote");
    }
    // The registry of tracked allocations is full, and its growth is refused.
    int grown = 0;
    for (int round = 0; round < 200 && !grown; round++) {
        grown = refused_within(abla_keep, 2000, message, sizeof message, 900L << 10);
    }
    expect(grown, "a growth of the registry the system refuses reports out of memory");
    expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100, "verify after the registry");
    expect(abla_keep(2000, &result, message, sizeof message, &length) == 0, "the registry grows after the refusal");
    // The marker list holds sixteen: the seventeenth checkpoint needs it to grow, and the growth is refused.
    expect(abla_checkpoints(16, &result, message, sizeof message, &length) == 0, "sixteen checkpoints");
    refused_small(abla_checkpoints, 1, message, sizeof message);
    expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100, "verify after the checkpoint");
    expect(abla_checkpoints(1, &result, message, sizeof message, &length) == 0, "a checkpoint after the refusal");
    expect(abla_checkpoints(20, &result, message, sizeof message, &length) == 0, "more checkpoints after it");
    expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100, "verify after them");
    int32_t status = -1;
    pthread_t thread;
    pthread_create(&thread, NULL, later, &status);
    pthread_join(thread, NULL);
    expect(status == 0, "a thread the host made allocates after the refusals");
    pthread_t several[4];
    int wrong[4] = {0, 0, 0, 0};
    for (int index = 0; index < 4; index++) pthread_create(&several[index], NULL, refusals, &wrong[index]);
    limit(4L << 20);
    for (int index = 0; index < 4; index++) pthread_join(several[index], NULL);
    unlimit();
    expect(wrong[0] + wrong[1] + wrong[2] + wrong[3] == 0, "threads refused memory at the same time each report it");
    expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100, "verify after the threads");
    if (failures != 0) return 1;
    printf("oom recover: ok\n");
    return 0;
}
