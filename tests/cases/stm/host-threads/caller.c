// Eight host threads call the exports of library.ab at the same time, some of them panicking inside their transaction, while
// two others wait (retry) for y to reach a number only the movers' commits reach: the totals are exact, every panic rolled
// its transaction back, and the waiters wake.
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

typedef int32_t (*export_fn)(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t stm_shift(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t stm_total(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t stm_made(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t stm_note_bytes(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t stm_wait(int64_t, int64_t *, char *, uint64_t, uint64_t *);

#define MOVERS 8
#define ROUNDS 2500
#define NOTE 64

static int failures = 0;
static void expect(int condition, const char *what) {
    if (!condition) {
        fprintf(stderr, "stm host threads: %s\n", what);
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

static int64_t committed[MOVERS];

static void *mover(void *argument) {
    long id = (long)argument;
    for (int round = 0; round < ROUNDS; round++) {
        int mode = (round + id) % 4;
        int32_t status = -1;
        call(stm_shift, mode, &status);
        if (mode == 0) {
            expect(status == 0, "a plain move reported a panic");
            committed[id]++;
        } else {
            expect(status == 1, "a move that panics did not report it");
        }
        if (round % 100 == 0) {
            int32_t read_status = -1;
            int64_t total = call(stm_total, 0, &read_status);
            expect(read_status == 0 && total == 1000, "a read-only transaction saw x + y change");
        }
    }
    return NULL;
}

static int64_t waited[2];

static void *waiter(void *argument) {
    long index = (long)argument;
    int32_t status = -1;
    int64_t seen = call(stm_wait, index == 0 ? 100 : 5000, &status);
    expect(status == 0, "a waiting transaction panicked instead of waiting");
    waited[index] = seen;
    return NULL;
}

int main(void) {
    alarm(120);
    pthread_t waiters[2], movers[MOVERS];
    // The waiters enter first: nothing has changed y yet, and only the host threads that come later can.
    for (long index = 0; index < 2; index++) pthread_create(&waiters[index], NULL, waiter, (void *)index);
    usleep(50000);
    for (long id = 0; id < MOVERS; id++) pthread_create(&movers[id], NULL, mover, (void *)id);
    for (int id = 0; id < MOVERS; id++) pthread_join(movers[id], NULL);
    int64_t good = 0;
    for (int id = 0; id < MOVERS; id++) good += committed[id];
    int32_t status = -1;
    expect(call(stm_total, 0, &status) == 1000 && status == 0, "x + y is not 1000 after the run");
    expect(call(stm_made, 0, &status) == good && status == 0, "y is not the number of committed moves");
    expect(call(stm_note_bytes, 0, &status) == good * NOTE && status == 0, "the notes are not those of the committed moves");
    // The second waiter needs 5000: the committed moves alone are MOVERS * ROUNDS / 4 = 5000.
    pthread_join(waiters[0], NULL);
    pthread_join(waiters[1], NULL);
    expect(waited[0] >= 100 && waited[1] >= 5000, "a waiter woke before its number");
    return failures == 0 ? 42 : 1;
}
