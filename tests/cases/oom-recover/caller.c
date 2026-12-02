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

static int refused(export_fn function, int64_t count, char *message, uint64_t capacity) {
    int64_t result = 0;
    uint64_t length = 0;
    memset(message, 0, capacity);
    limit(64L << 20);
    int32_t status = function(count, &result, message, capacity, &length);
    unlimit();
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

int main(void) {
    alarm(120);
    char message[256];
    int64_t result = 0;
    uint64_t length = 0;
    expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100, "verify before");
    for (int round = 0; round < 6; round++) {
        export_fn function = round % 3 == 0 ? abla_grab_array : round % 3 == 1 ? abla_grab_region : abla_grab_many;
        int64_t count = round % 3 == 2 ? 50000000 : 400000000;
        expect(refused(function, count, message, sizeof message), "a request the system refuses reports out of memory");
        expect(abla_verify(1000, &result, message, sizeof message, &length) == 0 && result == 3890 + 100,
               "the call after a refused request runs and reads back what it wrote");
    }
    int32_t status = -1;
    pthread_t thread;
    pthread_create(&thread, NULL, later, &status);
    pthread_join(thread, NULL);
    expect(status == 0, "a thread the host made allocates after the refusals");
    if (failures != 0) return 1;
    printf("oom recover: ok\n");
    return 0;
}
