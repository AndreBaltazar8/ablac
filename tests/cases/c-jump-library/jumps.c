/* The C library's jump pairs in an archive the program links: each sets its buffer and jumps back to it from a call down. */
#include <setjmp.h>

static jmp_buf plain;
static jmp_buf bare;
static sigjmp_buf masked;

__attribute__((noinline)) static void leave(int which, int value) {
    if (which == 0) longjmp(plain, value);
    if (which == 1) _longjmp(bare, value);
    siglongjmp(masked, value);
}

/* A bit for each pair that came back with its value. */
long long c_jumps(void) {
    volatile long long seen = 0;
    int back = setjmp(plain);
    if (back == 0) leave(0, 5);
    if (back == 5) seen |= 1;
    back = _setjmp(bare);
    if (back == 0) leave(1, 6);
    if (back == 6) seen |= 2;
    back = sigsetjmp(masked, 1);
    if (back == 0) leave(2, 7);
    if (back == 7) seen |= 4;
    return seen;
}
