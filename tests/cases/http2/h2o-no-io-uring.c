// Preloaded into h2o by tools/run-h2o.sh. h2o makes an io_uring for each thread when it starts and stops if it can't,
// but uses it only for files served with `file.io_uring: ON`, which tools/run-h2o.sh refuses. The rings of all of a user's
// processes share one allowance of locked memory (8 MiB by default), so other programs could keep h2o from starting.
// This ring is an eventfd that is never ready: h2o polls it and nothing arrives.
#include <errno.h>
#include <string.h>
#include <sys/eventfd.h>

// struct io_uring of liburing.so.2 (216 bytes; its layout is part of that library's ABI).
struct io_uring {
    char queues[196];
    int ring_fd;
    char rest[16];
};
_Static_assert(sizeof(struct io_uring) == 216, "struct io_uring");

int io_uring_queue_init(unsigned entries, struct io_uring *ring, unsigned flags) {
    (void)entries;
    (void)flags;
    memset(ring, 0, sizeof *ring);
    ring->ring_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    return ring->ring_fd < 0 ? -errno : 0;
}
