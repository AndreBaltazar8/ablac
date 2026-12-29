// Training-only Linux x86-64 adapter. The static compiler exits by syscall,
// bypassing compiler-rt's hosted atexit writer. Keep its freestanding API
// and write one complete profile per successful process.
typedef unsigned long Size;
extern Size __llvm_profile_get_size_for_buffer(void);
extern int __llvm_profile_write_buffer(char *);
extern int main(int, char **, char **);
int __llvm_profile_runtime;
static char buffer[8 * 1024 * 1024];

static long call(long number, long a, long b, long c) {
    long result;
    __asm__ volatile ("syscall" : "=a"(result) : "a"(number), "D"(a), "S"(b), "d"(c)
                      : "rcx", "r11", "memory");
    return result;
}

int profile_main(int argc, char **argv, char **env) {
    int status = main(argc, argv, env);
    if (status) return status;

    char path[] = RAW "/0000000000.profraw";
    long pid = call(39, 0, 0, 0); // getpid
    for (int i = 9; i >= 0; --i) {
        path[sizeof(RAW) + i] = '0' + pid % 10;
        pid /= 10;
    }
    Size size = __llvm_profile_get_size_for_buffer();
    if (!size || size > sizeof buffer || __llvm_profile_write_buffer(buffer)) return 121;
    long fd = call(2, (long)path, 193, 0600); // open, O_WRONLY | O_CREAT | O_EXCL
    if (fd < 0) return 122;
    long written = call(1, fd, (long)buffer, size);
    long closed = call(3, fd, 0, 0);
    return written == (long)size && closed == 0 ? 0 : 123;
}
