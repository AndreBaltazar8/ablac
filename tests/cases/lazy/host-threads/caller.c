// Host threads read the `by lazy` values of library.ab at the same time: every body runs once and every reader sees its value;
// and a body whose panic was contained leaves the value failed for the readers that waited for it and for those after them.
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef int32_t (*export_fn)(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t lazy_read_table(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t lazy_runs(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t lazy_read_broken(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t lazy_expected(int64_t, int64_t *, char *, uint64_t, uint64_t *);

#define READERS 8
#define TABLES 32

static int failures = 0;
static void expect(int condition, const char *what) {
    if (!condition) {
        fprintf(stderr, "lazy host threads: %s\n", what);
        __sync_fetch_and_add(&failures, 1);
    }
}

static int64_t call(export_fn function, int64_t argument, int32_t *status) {
    int64_t result = 0;
    char message[256];
    uint64_t length = 0;
    *status = function(argument, &result, message, sizeof message, &length);
    return result;
}

static int64_t expected[TABLES];

static void *reader(void *argument) {
    long id = (long)argument;
    for (int step = 0; step < TABLES; step++) {
        int index = (step + id * 4) % TABLES;
        int32_t status = -1;
        int64_t value = call(lazy_read_table, index, &status);
        expect(status == 0 && value == expected[index], "a first reader saw another value than the body's");
    }
    return NULL;
}

static int32_t broken_status[3];

static void *broken_reader(void *argument) {
    long id = (long)argument;
    // The first starts the body; the others come while it runs and wait.
    if (id > 0) usleep(20000);
    int32_t status = -1;
    call(lazy_read_broken, 0, &status);
    broken_status[id] = status;
    return NULL;
}

// Large stacks (ulimit -s) can exhaust the test's address-space limit: say so instead of joining a thread that never started.
static void start(pthread_t *thread, void *(*body)(void *), long id) {
    int error = pthread_create(thread, NULL, body, (void *)id);
    if (error != 0) {
        fprintf(stderr, "lazy host threads: cannot start thread %ld: %s\n", id, strerror(error));
        exit(1);
    }
}

int main(void) {
    alarm(100);
    for (int index = 0; index < TABLES; index++) {
        int32_t status = -1;
        expected[index] = call(lazy_expected, index, &status);
    }
    pthread_t readers[READERS];
    for (long id = 0; id < READERS; id++) start(&readers[id], reader, id);
    for (int id = 0; id < READERS; id++) pthread_join(readers[id], NULL);
    int32_t status = -1;
    expect(call(lazy_runs, 0, &status) == TABLES && status == 0, "a body ran more than once, or not at all");

    pthread_t brokens[3];
    for (long id = 0; id < 3; id++) start(&brokens[id], broken_reader, id);
    for (int id = 0; id < 3; id++) pthread_join(brokens[id], NULL);
    expect(broken_status[0] == 1, "the first reader did not get the body's panic");
    expect(broken_status[1] == 1 && broken_status[2] == 1, "a reader that waited for the failed body did not get a panic");
    call(lazy_read_broken, 0, &status);
    expect(status == 1, "a reader after the failure did not get a panic");
    return failures == 0 ? 42 : 1;
}
