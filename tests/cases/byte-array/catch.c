#include <stdint.h>
#include <stdio.h>
#include <string.h>

int32_t draw_test(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t live_test(int64_t, int64_t *, char *, uint64_t, uint64_t *);

int main(void) {
    const char *errors[] = {
        "", "mid-paint", "index -1 out of bounds for array of size 1440000",
        "index 1440000 out of bounds for array of size 1440000",
        "range 2..1 out of bounds for byte array of size 1440000",
        "index 0 out of bounds for array of size 0",
        "invalid byte array size: -1", "invalid byte: 256"
    };
    int64_t bytes, initial = 0;
    char message[256];
    uint64_t length;
    for (int i = 0; i < 40; ++i) {
        // Warm up, abandon 32 planes mid-draw, then exercise the checked edges.
        int mode = i <= 32 ? (i != 0) : (i - 31) % 8;
        int status = draw_test(mode, &bytes, message, sizeof message, &length);
        size_t expected = strlen(errors[mode]);
        if (status != (mode != 0) || (mode == 0 ? bytes != 383 :
            (length < expected || memcmp(message, errors[mode], expected)))) {
            fprintf(stderr, "mode %d, status %d, message %.*s\n", mode, status, (int)length, message);
            return 1;
        }
        if (live_test(0, &bytes, message, sizeof message, &length)) return 2;
        if (!i) initial = bytes;
        if (bytes - initial >= 1440000) return 3;
    }
    return 0;
}
