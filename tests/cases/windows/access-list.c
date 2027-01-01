/* Prints the access list of each path given, as SDDL: "<path> <list>" a line (tools/test-windows-syscalls.sh, under Wine).
 * "@file" is a self-relative security descriptor in a file instead (tests/cases/windows/private-descriptor.ab writes the runtime's). No
 * C library or the Windows headers; Abla programs do not import advapi32, which has these functions. */
typedef void *handle;
__declspec(dllimport) handle GetStdHandle(unsigned);
__declspec(dllimport) int WriteFile(handle, const void *, unsigned, unsigned *, void *);
__declspec(dllimport) handle CreateFileW(const unsigned short *, unsigned, unsigned, void *, unsigned, unsigned, handle);
__declspec(dllimport) int ReadFile(handle, void *, unsigned, unsigned *, void *);
__declspec(dllimport) int WideCharToMultiByte(unsigned, unsigned, const unsigned short *, int, char *, int, const char *, int *);
__declspec(dllimport) const unsigned short *GetCommandLineW(void);
__declspec(dllimport) __declspec(noreturn) void ExitProcess(unsigned);
__declspec(dllimport) unsigned short **CommandLineToArgvW(const unsigned short *, int *);
__declspec(dllimport) int GetFileSecurityW(const unsigned short *, unsigned, void *, unsigned, unsigned *);
__declspec(dllimport) int ConvertSecurityDescriptorToStringSecurityDescriptorW(void *, unsigned, unsigned, unsigned short **, unsigned *);

static void put(const unsigned short *text, const char *end) {
    static char bytes[65536];
    unsigned written;
    int length = WideCharToMultiByte(65001, 0, text, -1, bytes, sizeof bytes, 0, 0);
    handle output = GetStdHandle((unsigned)-11);
    if (length > 1) WriteFile(output, bytes, (unsigned)length - 1, &written, 0);
    WriteFile(output, end, 1, &written, 0);
}

void start(void) {
    static long long descriptor[8192];
    unsigned needed;
    int count = 0;
    unsigned short **arguments = CommandLineToArgvW(GetCommandLineW(), &count);
    for (int index = 1; index < count; index++) {
        unsigned short *list;
        /* DACL_SECURITY_INFORMATION; SDDL_REVISION_1. */
        if (arguments[index][0] == '@') {
            handle input = CreateFileW(arguments[index] + 1, 0x80000000, 7, 0, 3, 0, 0);
            if (!ReadFile(input, descriptor, sizeof descriptor, &needed, 0) || needed != 92) ExitProcess(4);
        } else if (!GetFileSecurityW(arguments[index], 4, descriptor, sizeof descriptor, &needed)) ExitProcess(2);
        if (!ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, 1, 4, &list, 0)) ExitProcess(3);
        put(arguments[index], " ");
        put(list, "\n");
    }
    ExitProcess(0);
}
