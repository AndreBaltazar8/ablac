#include <stdint.h>
#include <stdio.h>
#include <string.h>

extern void retained_keep(const char *data, uint64_t length);
extern void retained_keep_part(const char *data, uint64_t length);
extern int32_t retained_keep_checked(const char *data, uint64_t length, uint8_t *error,
                                     uint64_t capacity, uint64_t *error_length);
extern void *retained_get(int64_t index);
extern void *retained_note(void);
extern void *retained_join(const char *first, uint64_t first_length,
                           const char *second, uint64_t second_length);
extern int64_t retained_churn(void);
extern const char *abla_owned_bytes_data(void *handle);
extern uint64_t abla_owned_bytes_length(void *handle);
extern void abla_owned_bytes_release(void *handle);

static int is(void *handle, const char *expected) {
    uint64_t length = abla_owned_bytes_length(handle);
    int same = length == strlen(expected) &&
        memcmp(abla_owned_bytes_data(handle), expected, length) == 0;
    if (!same) fprintf(stderr, "expected '%s', got '%.*s'\n", expected, (int)length,
                       abla_owned_bytes_data(handle));
    abla_owned_bytes_release(handle);
    return same;
}

int main(void) {
    char buffer[16];
    uint8_t error[8];
    uint64_t error_length = 0;
    int okay = 1;
    /* One buffer, reused for every call, as a caller is free to do. */
    memcpy(buffer, "first", 5);
    retained_keep(buffer, 5);
    memcpy(buffer, "xsecond", 7);
    retained_keep_part(buffer, 7);
    memcpy(buffer, "checked", 7);
    okay &= retained_keep_checked(buffer, 7, error, sizeof error, &error_length) == 0;
    retained_keep(NULL, 0);
    memset(buffer, '#', sizeof buffer);
    okay &= retained_churn() > 0;
    okay &= is(retained_get(0), "first");
    okay &= is(retained_get(1), "second");
    okay &= is(retained_get(2), "");
    okay &= is(retained_note(), "checked");
    okay &= is(retained_join("left ", 5, "right ", 6), "left right filler");
    return okay ? 0 : 1;
}
