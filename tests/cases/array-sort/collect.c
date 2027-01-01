#include <stdint.h>
#include <string.h>

int32_t checked_sort(int64_t, int64_t *, char *, uint64_t, uint64_t *);
int32_t checked_source(int64_t, int64_t *, char *, uint64_t, uint64_t *);

int main(void) {
    char msg[128];
    int64_t result;
    uint64_t length;
    for (int stop = 1; stop >= 0; --stop) {
        int status = checked_sort(stop, &result, msg, sizeof msg, &length);
        if (status != stop) return 1;
        if (stop && (length != 9 || memcmp(msg, "mid-merge", 9))) return 2;
        if (!stop && result != 29) return 3;
        if (checked_source(16, &result, msg, sizeof msg, &length) || result != 16) return 4;
    }
    return 0;
}
