/* Preloaded into the compiler. With ABLA_BORDER_LOG it stands before the C library's _setjmp and _longjmp: it keeps the address of every
   buffer _setjmp is given, and ends the process with 99 when _longjmp is given another one, which would be a buffer some other pair set.
   Each jump writes a byte to the log. Built with -DMIXED it instead replaces _longjmp alone, reading the plain format of the runtime's own
   pair: what compile-time code would meet if its two names bound to different pairs. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <unistd.h>

#ifdef MIXED
__asm__(".text\n.globl _longjmp\n.type _longjmp,@function\n_longjmp:\n"
        "  movq (%rdi), %rbx\n  movq 8(%rdi), %rbp\n  movq 16(%rdi), %r12\n  movq 24(%rdi), %r13\n"
        "  movq 32(%rdi), %r14\n  movq 40(%rdi), %r15\n  movq 48(%rdi), %rdx\n  movq 56(%rdi), %rcx\n"
        "  movl %esi, %eax\n  movq %rdx, %rsp\n  jmp *%rcx\n.size _longjmp, .-_longjmp\n");
#else
#define SLOTS 65536
static _Atomic uintptr_t seen[SLOTS];
__attribute__((visibility("hidden"))) void *border_real_set;
__attribute__((visibility("hidden"))) void *border_real_jump;
static int border_log = -1;

__attribute__((constructor)) static void border_start(void) {
    border_real_set = dlsym(RTLD_NEXT, "_setjmp");
    border_real_jump = dlsym(RTLD_NEXT, "_longjmp");
    const char *path = getenv("ABLA_BORDER_LOG");
    if (path) border_log = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
}

__attribute__((visibility("hidden"), used)) void border_set(uintptr_t buffer) {
    for (uintptr_t at = buffer >> 4, tries = 0; tries < SLOTS; at++, tries++) {
        uintptr_t empty = 0;
        if (atomic_load(&seen[at % SLOTS]) == buffer ||
            atomic_compare_exchange_strong(&seen[at % SLOTS], &empty, buffer) || empty == buffer) return;
    }
    _exit(98);
}

__attribute__((visibility("hidden"), used)) void border_jump(uintptr_t buffer) {
    for (uintptr_t at = buffer >> 4, tries = 0; tries < SLOTS; at++, tries++) {
        uintptr_t found = atomic_load(&seen[at % SLOTS]);
        if (found == buffer) {
            if (border_log >= 0 && write(border_log, "j", 1) != 1) _exit(98);
            return;
        }
        if (found == 0) break;
    }
    static const char text[] = "jump border: _longjmp to a buffer that _setjmp did not set\n";
    if (write(2, text, sizeof text - 1) < 0) _exit(98);
    _exit(99);
}

/* Both leave the caller's registers and stack as they were and go on to the real function with a jump. */
__asm__(".text\n.globl _setjmp\n.type _setjmp,@function\n_setjmp:\n"
        "  pushq %rdi\n  call border_set\n  popq %rdi\n  jmpq *border_real_set(%rip)\n.size _setjmp, .-_setjmp\n"
        ".globl _longjmp\n.type _longjmp,@function\n_longjmp:\n"
        "  pushq %rdi\n  pushq %rsi\n  subq $8, %rsp\n  call border_jump\n  addq $8, %rsp\n  popq %rsi\n  popq %rdi\n"
        "  jmpq *border_real_jump(%rip)\n.size _longjmp, .-_longjmp\n");
#endif
