#ifdef __linux__
#define _XOPEN_SOURCE 600
#endif
// Leave the master open across exec. Give the test terminal input and
// stderr, but leave stdout redirected so it must check the requested fd.
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    int master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master < 0 || grantpt(master) || unlockpt(master)) return 3;
    char *name = ptsname(master);
    if (!name) return 4;
    int slave = open(name, O_RDWR | O_NOCTTY);
    struct winsize size = { .ws_row = 24, .ws_col = atoi(argv[1]) };
    if (slave < 0 || ioctl(slave, TIOCSWINSZ, &size)) return 5;
    if (dup2(slave, 0) < 0 || dup2(slave, 2) < 0) return 6;
    close(slave);
    alarm(20);
    execvp(argv[2], argv + 2);
    return 7;
}
