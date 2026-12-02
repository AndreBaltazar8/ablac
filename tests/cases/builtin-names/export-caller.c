// Calls the exports of export.ab, functions named `move` and `filledArray` (names of built-ins).
#include <stdint.h>
#include <stdio.h>

int64_t names_move(int64_t);
int64_t names_filled(int64_t, int64_t);

int main(void) {
    if (names_move(4) != 5 || names_filled(2, 3) != 6) {
        fprintf(stderr, "builtin names exported: %lld %lld\n", (long long)names_move(4), (long long)names_filled(2, 3));
        return 1;
    }
    return 42;
}
