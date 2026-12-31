// Calls the checked exports of lazy-library.ab: a `by lazy` body that panics while the reader's region is left (the
// first read is inside a region) and the panic is contained. The export that read it comes back with status 1 and the
// body's message, a later read of the value reports the panic that a body reading its own value gets, and calls that
// open a region of their own work after both, on this thread and on a thread the host made.
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

int32_t abla_read_broken(int64_t value, int64_t *result, char *message, uint64_t capacity, uint64_t *length);
int32_t abla_collections(int64_t value, int64_t *result, char *message, uint64_t capacity, uint64_t *length);
int32_t abla_plain(int64_t value, int64_t *result, char *message, uint64_t capacity, uint64_t *length);

static int failures = 0;

static void expect(int condition, const char *what) {
    if (!condition) {
        fprintf(stderr, "lazy checked export: %s\n", what);
        failures = failures + 1;
    }
}

static int has(const char *message, uint64_t length, const char *text) {
    return length == strlen(text) && memcmp(message, text, length) == 0;
}

static void *reader(void *status) {
    int64_t result = 0;
    char message[128];
    uint64_t length = 0;
    *(int32_t *)status = abla_read_broken(1, &result, message, sizeof message, &length);
    return NULL;
}

int main(void) {
    int64_t result = 0;
    char message[128];
    uint64_t length = 0;

    expect(abla_read_broken(1, &result, message, sizeof message, &length) == 1, "the first read reports the body's panic");
    expect(has(message, length, "lazy body failed"), "the body's message is copied");
    expect(abla_read_broken(1, &result, message, sizeof message, &length) == 1, "a read after the panic panics too");
    expect(has(message, length, "a `by lazy` value was read while its body was computing it"),
           "a read after the panic reports the value as still computing");
    expect(abla_collections(0, &result, message, sizeof message, &length) == 0 && result == 2,
           "the heap is collected again after the panic");
    for (int round = 0; round < 3; round++) {
        expect(abla_plain(500, &result, message, sizeof message, &length) == 0 && result == 1890 && length == 0,
               "a region of the export's own works after the panic");
    }
    int32_t status = 0;
    pthread_t thread;
    pthread_create(&thread, NULL, reader, &status);
    pthread_join(thread, NULL);
    expect(status == 1, "a thread the host made gets a panic, not a wait");
    expect(abla_plain(500, &result, message, sizeof message, &length) == 0 && result == 1890, "and a region still works");
    if (failures != 0) return 1;
    printf("lazy checked export: ok\n");
    return 0;
}
