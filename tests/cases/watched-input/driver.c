// Feed a pipe and a real terminal. The PTY runs raw except for the EOF
// case, where the line discipline must recognise Ctrl-D.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

#define check(x) do { if (!(x)) { fprintf(stderr, "failed %s\n", #x); exit(1); } } while (0)

static void send_text(int fd, const char *s) {
    check(write(fd, s, strlen(s)) == (ssize_t)strlen(s));
}
static void expect(int fd, const char *s) {
    char ch;
    for (; *s; ++s) {
        if (read(fd, &ch, 1) != 1 || ch != *s) {
            fprintf(stderr, "expected output ending in %s", s);
            exit(1);
        }
    }
}

int main(int argc, char **argv) {
    check(argc == 4);
    alarm(8);
    int input[2], output[2];
    int tty = !strcmp(argv[2], "tty");
    const char *mode = argv[3];
    int eof = !strcmp(mode, "eof"), buffered = !strcmp(mode, "buffered");
    int partial = !strcmp(mode, "partial") || !strcmp(mode, "limit");
    int closed = !strcmp(mode, "closed"), eintr = !strcmp(mode, "eintr");
    if (tty) {
        int master = posix_openpt(O_RDWR | O_NOCTTY);
        check(master >= 0 && !grantpt(master) && !unlockpt(master));
        input[1] = master;
        input[0] = open(ptsname(master), O_RDWR | O_NOCTTY);
        struct termios t;
        check(!tcgetattr(input[0], &t));
        if (!eof) cfmakeraw(&t);
        else t.c_lflag &= ~ECHO;
        check(!tcsetattr(input[0], TCSANOW, &t));
    } else check(!pipe(input));
    check(!pipe(output));
    if (buffered) send_text(input[1], "first\nintact\nlast\n");
    if (closed) send_text(input[1], "intact\n");
    if (partial) send_text(input[1], "int");
    if (eof && tty) send_text(input[1], "\004");
    pid_t pid = fork();
    check(pid >= 0);
    if (!pid) {
        alarm(7);
        check(dup2(input[0], 0) == 0 && dup2(output[1], 1) == 1);
        close(input[0]); close(input[1]); close(output[0]); close(output[1]);
        execl(argv[1], argv[1], mode, (char *)0);
        _exit(127);
    }
    close(output[1]);
    if (eof && !tty) close(input[1]);
    if (!closed) expect(output[0], "ready\n");
    if (partial || buffered) {
        // Wait until even the partial bytes have left the kernel queue.
        int n;
        do {
            usleep(1000);
            check(!ioctl(input[0], FIONREAD, &n));
        } while (n);
    }
    if (eintr) {
        for (int i = 0; i < 10; ++i) {
            usleep(5000);
            check(!kill(pid, SIGUSR1));
        }
        send_text(input[1], "intact\n");
    } else if (!closed) {
        if (!buffered && !eof) {
            usleep(20000);
            check(!kill(pid, SIGINT));
        }
        expect(output[0], "signal\n");
        if (!eof && !buffered) send_text(input[1], partial ? "act\n" : "intact\n");
    }
    int status;
    check(waitpid(pid, &status, 0) == pid);
    if (status) fprintf(stderr, "%s %s: wait status %d\n", argv[2], mode, status);
    return status != 0;
}
