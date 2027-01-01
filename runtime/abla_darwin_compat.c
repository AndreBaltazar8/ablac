#define _DARWIN_C_SOURCE

// On macOS the cases marked "#if !ABLA_DARWIN_SYSCALLS" below are served by the Abla
// dispatcher over BSD system calls (__ablaRuntimeDarwinSyscall in
// stdlib/abla/runtime/platform/host.ab) when the compiler building the program passes
// -DABLA_DARWIN_SYSCALLS=1 (a compiler that does not, an older bootstrap, calls this
// adapter for every number); they stay here for iOS and for those compilers (#811).

// Abla exposes one stable Linux-style syscall surface to its portable hosted
// standard library. Darwin does not share Linux syscall numbers, socket
// layouts, or epoll, so Mach-O programs link this deliberately small adapter.
// It returns Linux-style negative errno values and contains no Abla runtime.

#include <TargetConditionals.h>
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <malloc/malloc.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/uio.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

// LLVM lowers llvm.roundeven.f64 to a libcall on baseline Intel Macs,
// whose libSystem does not export roundeven. Unlike nearbyint this must not
// depend on the caller's floating-point rounding mode.
#if defined(__x86_64__)
double roundeven(double value) {
  if (!isfinite(value) || fabs(value) >= 0x1p52 || value == 0.0)
    return value;
  double lower = floor(value);
  double fraction = value - lower;
  double rounded = lower;
  // lower is an integer below 2^52 in magnitude: its parity is its int64_t's (no fmod, #811).
  if (fraction > 0.5 || (fraction == 0.5 && ((int64_t)lower & 1) != 0))
    rounded = lower + 1.0;
  return copysign(rounded == 0.0 ? 0.0 : fabs(rounded), value);
}
#endif

static int linux_errno(int value) {
  switch (value) {
  case EAGAIN:
    return 11;
  case EDQUOT:
    return 122;
  case ENOTSUP:
#if EOPNOTSUPP != ENOTSUP
  case EOPNOTSUPP:
#endif
    return 95;
  case EINPROGRESS:
    return 115;
  case EALREADY:
    return 114;
  case ENOSYS:
    return 38;
  case EADDRINUSE:
    return 98;
  case EAFNOSUPPORT:
    return 97;
  case ENAMETOOLONG:
    return 36;
  case ENETUNREACH:
    return 101;
  case ECONNRESET:
    return 104;
  case ENOBUFS:
    return 105;
  case ENOTCONN:
    return 107;
  case ETIMEDOUT:
    return 110;
  case ECONNREFUSED:
    return 111;
  case EHOSTUNREACH:
    return 113;
  default:
    break;
  }
  return value;
}

static int darwin_open_flags(int64_t flags) {
  int result = 0;
  if ((flags & 3) == 1)
    result |= O_WRONLY;
  if ((flags & 3) == 2)
    result |= O_RDWR;
  if ((flags & 64) != 0)
    result |= O_CREAT;
  if ((flags & 128) != 0)
    result |= O_EXCL;
  if ((flags & 512) != 0)
    result |= O_TRUNC;
  if ((flags & 1024) != 0)
    result |= O_APPEND;
  if ((flags & 256) != 0)
    result |= O_NOCTTY;
  if ((flags & 2048) != 0)
    result |= O_NONBLOCK;
  if ((flags & 65536) != 0)
    result |= O_DIRECTORY;
  if ((flags & 131072) != 0)
    result |= O_NOFOLLOW;
  if ((flags & 524288) != 0)
    result |= O_CLOEXEC;
  return result;
}

// F_GETFL returns native status bits; callers of the stable syscall surface
// must see the Linux bits that F_SETFL/open accept.
static int linux_open_flags(int flags) {
  int result = flags & O_ACCMODE;
  if (flags & O_CREAT) result |= 64;
  if (flags & O_EXCL) result |= 128;
  if (flags & O_NOCTTY) result |= 256;
  if (flags & O_TRUNC) result |= 512;
  if (flags & O_APPEND) result |= 1024;
  if (flags & O_NONBLOCK) result |= 2048;
  if (flags & O_DIRECTORY) result |= 65536;
  return result;
}

// Darwin poll(2) does not support character devices. DeviceConnection waits
// on one descriptor; use the driver's select hook for that case, leaving the
// existing socket/multi-descriptor poll path unchanged. _DARWIN_C_SOURCE
// selects the unlimited select entry point. Size masks for the actual fd, not
// FD_SETSIZE, so a valid high-numbered descriptor is supported as well.
static int darwin_poll(struct pollfd *fds, nfds_t count, int timeout) {
  int result = poll(fds, count, timeout);
  struct stat information;
  // Only inspect descriptors that poll rejected. In particular, sockets keep
  // the existing single poll call without an extra fstat on every wait.
  if (result <= 0 || count != 1 || !(fds[0].revents & POLLNVAL) || fds[0].fd < 0 ||
      (fds[0].events & ~(POLLIN | POLLOUT)) != 0 ||
      fstat(fds[0].fd, &information) != 0 || !S_ISCHR(information.st_mode))
    return result;
  const int descriptor = fds[0].fd;
  if (descriptor == INT_MAX) {
    errno = EINVAL;
    return -1;
  }
  size_t words = (size_t)descriptor / 32 + 1;
  size_t bytes = words * sizeof(uint32_t);
  fd_set local[2];
  uint32_t *masks = (uint32_t *)local;
  int allocated = bytes > sizeof(fd_set);
  if (allocated) {
    masks = calloc(2, bytes);
    if (masks == NULL) return -1;
  } else {
    bytes = sizeof(fd_set);
    words = bytes / sizeof(uint32_t);
    memset(local, 0, sizeof(local));
  }
  uint32_t *reads = masks, *writes = masks + words;
  size_t index = (size_t)descriptor / 32;
  uint32_t bit = UINT32_C(1) << (descriptor % 32);
  if (fds[0].events & POLLIN) reads[index] = bit;
  if (fds[0].events & POLLOUT) writes[index] = bit;
  struct timeval duration = {timeout / 1000, (timeout % 1000) * 1000};
  // select's exceptional set denotes priority data, not POLLERR. Some
  // character drivers (including /dev/null) report every select operation
  // ready. A disconnected device is diagnosed by the subsequent I/O call.
  result = select(descriptor + 1, (fd_set *)reads, (fd_set *)writes,
                      NULL, timeout < 0 ? NULL : &duration);
  int saved_errno = errno;
  if (result >= 0) {
    fds[0].revents = 0;
    if (reads[index] & bit) fds[0].revents |= POLLIN;
    if (writes[index] & bit) fds[0].revents |= POLLOUT;
    result = fds[0].revents != 0;
  }
  if (allocated) free(masks);
  errno = saved_errno;
  return result;
}

static int darwin_socket_type(int64_t type) {
  int result = (int)(type & 15);
  if (result == 1)
    result = SOCK_STREAM;
  if (result == 2)
    result = SOCK_DGRAM;
  return result;
}

static int darwin_socket_domain(int64_t domain) {
  if (domain == 1)
    return AF_UNIX;
  if (domain == 2)
    return AF_INET;
  if (domain == 10)
    return AF_INET6;
  return (int)domain;
}

static void configure_descriptor(int descriptor, int64_t flags) {
  if (descriptor < 0)
    return;
  const int no_signal = 1;
  (void)setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &no_signal,
                   sizeof(no_signal));
  if ((flags & 524288) != 0)
    (void)fcntl(descriptor, F_SETFD, FD_CLOEXEC);
  if ((flags & 2048) != 0) {
    const int current = fcntl(descriptor, F_GETFL, 0);
    if (current >= 0)
      (void)fcntl(descriptor, F_SETFL, current | O_NONBLOCK);
  }
}

static int darwin_message_flags(int64_t flags) {
  // Darwin uses SO_NOSIGPIPE rather than Linux MSG_NOSIGNAL (0x4000).
  return (int)(flags & ~INT64_C(16384));
}

// Private abla/serial request. Keep SDK layouts and errno entirely inside
// the native adapter; the public library sees only six integer settings.
static long darwin_serial_configure(int descriptor, const int64_t *settings) {
  if (settings == NULL) { errno = EINVAL; return -1; }
  const int64_t baud = settings[0];
  switch (baud) {
  case 50: case 75: case 110: case 134: case 150: case 200:
  case 300: case 600: case 1200: case 1800: case 2400: case 4800:
  case 9600: case 19200: case 38400: case 57600: case 115200: case 230400:
    break;
  default: errno = EINVAL; return -1;
  }
  if (settings[1] < 5 || settings[1] > 8 || settings[2] < 0 || settings[2] > 2 ||
      (settings[3] != 1 && settings[3] != 2) ||
      (settings[4] != 0 && settings[4] != 1) ||
      (settings[5] != 0 && settings[5] != 1)) {
    errno = EINVAL;
    return -1;
  }
  struct termios desired;
  if (tcgetattr(descriptor, &desired) != 0) return -1;
  const int raw = settings[4] != 0;
  if (raw) {
    cfmakeraw(&desired);
    desired.c_cc[VMIN] = 1;
    desired.c_cc[VTIME] = 0;
  }
  const tcflag_t flow = CRTSCTS | CDTR_IFLOW | CDSR_OFLOW | CCAR_OFLOW;
  const tcflag_t controlled = CSIZE | CSTOPB | PARENB | PARODD | CLOCAL | CREAD | flow;
  desired.c_cflag &= ~controlled;
  switch (settings[1]) {
  case 5: desired.c_cflag |= CS5; break;
  case 6: desired.c_cflag |= CS6; break;
  case 7: desired.c_cflag |= CS7; break;
  case 8: desired.c_cflag |= CS8; break;
  }
  desired.c_cflag |= CLOCAL | CREAD;
  if (settings[2] != 0) desired.c_cflag |= PARENB;
  if (settings[2] == 2) desired.c_cflag |= PARODD;
  if (settings[3] == 2) desired.c_cflag |= CSTOPB;
  if (settings[5] != 0) desired.c_cflag |= CRTSCTS;
  desired.c_iflag &= ~(IXON | IXOFF | IXANY);
  if (cfsetispeed(&desired, (speed_t)baud) != 0 ||
      cfsetospeed(&desired, (speed_t)baud) != 0 ||
      tcsetattr(descriptor, TCSANOW, &desired) != 0) return -1;
  struct termios actual;
  if (tcgetattr(descriptor, &actual) != 0) return -1;
  tcflag_t input = IXON | IXOFF | IXANY;
  if (raw) input |= IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | ICRNL;
  if ((actual.c_cflag & controlled) != (desired.c_cflag & controlled) ||
      cfgetispeed(&actual) != (speed_t)baud || cfgetospeed(&actual) != (speed_t)baud ||
      (actual.c_iflag & input) != (desired.c_iflag & input) ||
      (raw && (((actual.c_oflag ^ desired.c_oflag) & OPOST) != 0 ||
               ((actual.c_lflag ^ desired.c_lflag) & (ECHO | ECHONL | ICANON | ISIG | IEXTEN)) != 0 ||
               actual.c_cc[VMIN] != 1 || actual.c_cc[VTIME] != 0))) {
    errno = ENOTSUP;
    return -1;
  }
  return 0;
}

static long darwin_ioctl(int descriptor, int64_t request, void *argument) {
  if (request == INT64_C(0x41424c53))
    return darwin_serial_configure(descriptor, (const int64_t *)argument);
  if (request == 21505) {
    struct termios attributes;
    const int result = tcgetattr(descriptor, &attributes);
    if (result == 0 && argument != NULL) {
      uint32_t flags = (uint32_t)attributes.c_lflag;
      memcpy((unsigned char *)argument + 12, &flags, sizeof(flags));
    }
    return result;
  }
  if (request == 21506) {
    struct termios attributes;
    int result = tcgetattr(descriptor, &attributes);
    if (result == 0 && argument != NULL) {
      uint32_t flags = 0;
      memcpy(&flags, (unsigned char *)argument + 12, sizeof(flags));
      attributes.c_lflag = (tcflag_t)flags;
      result = tcsetattr(descriptor, TCSANOW, &attributes);
    }
    return result;
  }
  return ioctl(descriptor, (unsigned long)request, argument);
}

static void store_i64(unsigned char *output, size_t offset, int64_t value) {
  memcpy(output + offset, &value, sizeof(value));
}

static void store_u32(unsigned char *output, size_t offset, uint32_t value) {
  memcpy(output + offset, &value, sizeof(value));
}

static void store_u16(unsigned char *output, size_t offset, uint16_t value) {
  memcpy(output + offset, &value, sizeof(value));
}

static int darwin_sockaddr(const void *linux_address, size_t linux_length,
                           struct sockaddr_storage *output,
                           socklen_t *output_length) {
  if (linux_address == NULL || linux_length < 3) {
    errno = EINVAL;
    return -1;
  }
  const unsigned char *input = (const unsigned char *)linux_address;
  memset(output, 0, sizeof(*output));
  if (input[0] == 1 && input[1] == 0) {
    if (input[2] == 0) { errno = EAFNOSUPPORT; return -1; }
    const size_t path_length = linux_length - 2;
    if (path_length > sizeof(((struct sockaddr_un *)0)->sun_path)) {
      errno = ENAMETOOLONG;
      return -1;
    }
    if (input[linux_length - 1] != 0 || memchr(input + 2, 0, path_length - 1) != NULL) {
      errno = EINVAL;
      return -1;
    }
    struct sockaddr_un *address = (struct sockaddr_un *)output;
    address->sun_len = (uint8_t)(offsetof(struct sockaddr_un, sun_path) + path_length);
    address->sun_family = AF_UNIX;
    memcpy(address->sun_path, input + 2, path_length);
    *output_length = address->sun_len;
    return 0;
  }
  if (input[0] == 2 && input[1] == 0 && linux_length >= 16) {
    struct sockaddr_in *address = (struct sockaddr_in *)output;
    address->sin_len = (uint8_t)sizeof(*address);
    address->sin_family = AF_INET;
    memcpy(&address->sin_port, input + 2, 2);
    memcpy(&address->sin_addr, input + 4, 4);
    *output_length = (socklen_t)sizeof(*address);
    return 0;
  }
  if (input[0] == 10 && input[1] == 0 && linux_length >= 28) {
    struct sockaddr_in6 *address = (struct sockaddr_in6 *)output;
    address->sin6_len = (uint8_t)sizeof(*address);
    address->sin6_family = AF_INET6;
    memcpy(&address->sin6_port, input + 2, 2);
    memcpy(&address->sin6_flowinfo, input + 4, 4);
    memcpy(&address->sin6_addr, input + 8, 16);
    memcpy(&address->sin6_scope_id, input + 24, 4);
    *output_length = (socklen_t)sizeof(*address);
    return 0;
  }
  errno = EAFNOSUPPORT;
  return -1;
}

// Writes `address` in Linux's layout. Like Linux, an address longer than the
// caller's buffer is truncated to it, and the length reports the full size
// (a 16-byte buffer still gets an IPv6 socket's family and port).
static int linux_sockaddr(const struct sockaddr *address,
                          socklen_t address_length, void *linux_address,
                          uint32_t *linux_length) {
  if (linux_address == NULL || linux_length == NULL)
    return 0;
  unsigned char converted[28];
  uint32_t size = 0;
  memset(converted, 0, sizeof(converted));
  if (address->sa_family == AF_INET &&
      address_length >= sizeof(struct sockaddr_in)) {
    const struct sockaddr_in *input = (const struct sockaddr_in *)address;
    converted[0] = 2;
    memcpy(converted + 2, &input->sin_port, 2);
    memcpy(converted + 4, &input->sin_addr, 4);
    size = 16;
  } else if (address->sa_family == AF_INET6 &&
             address_length >= sizeof(struct sockaddr_in6)) {
    const struct sockaddr_in6 *input = (const struct sockaddr_in6 *)address;
    converted[0] = 10;
    memcpy(converted + 2, &input->sin6_port, 2);
    memcpy(converted + 4, &input->sin6_flowinfo, 4);
    memcpy(converted + 8, &input->sin6_addr, 16);
    memcpy(converted + 24, &input->sin6_scope_id, 4);
    size = 28;
  } else {
    errno = EAFNOSUPPORT;
    return -1;
  }
  memcpy(linux_address, converted, *linux_length < size ? *linux_length : size);
  *linux_length = size;
  return 0;
}

static long darwin_getdents(int descriptor, unsigned char *output,
                            size_t capacity) {
  if (output == NULL || capacity < 24) {
    errno = EINVAL;
    return -1;
  }
  unsigned char *native = (unsigned char *)malloc(capacity);
  if (native == NULL) {
    errno = ENOMEM;
    return -1;
  }
  off_t base = 0;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  const long measured =
      syscall(SYS_getdirentries64, descriptor, native, capacity, &base);
#pragma clang diagnostic pop
  if (measured <= 0) {
    free(native);
    return measured;
  }
  size_t input_offset = 0;
  size_t output_offset = 0;
  while (input_offset < (size_t)measured) {
    const struct dirent *entry = (const struct dirent *)(native + input_offset);
    if (entry->d_reclen == 0 ||
        input_offset + entry->d_reclen > (size_t)measured) {
      free(native);
      errno = EIO;
      return -1;
    }
    const size_t name_length = strlen(entry->d_name);
    const size_t record_length = (19 + name_length + 1 + 7) & ~(size_t)7;
    if (record_length > UINT16_MAX ||
        output_offset + record_length > capacity) {
      free(native);
      errno = EOVERFLOW;
      return -1;
    }
    memset(output + output_offset, 0, record_length);
    store_i64(output, output_offset, (int64_t)entry->d_ino);
    store_i64(output, output_offset + 8, (int64_t)base);
    store_u16(output, output_offset + 16, (uint16_t)record_length);
    output[output_offset + 18] = entry->d_type;
    memcpy(output + output_offset + 19, entry->d_name, name_length + 1);
    output_offset += record_length;
    input_offset += entry->d_reclen;
  }
  free(native);
  return (long)output_offset;
}

static int darwin_socket_level(int level) {
  return level == 1 ? SOL_SOCKET : level;
}

// Linux socket option numbers (asm-generic, x86-64 and AArch64 alike) as Darwin's.
// Option values keep their layout: ints, struct linger, struct ip_mreq, and the
// 64-bit struct timeval (a Linux tv_usec long reads as Darwin's int + padding).
// An option with no Darwin counterpart passes through and fails there.
static int darwin_socket_option(int level, int option) {
  if (level == SOL_SOCKET) {
    switch (option) {
    case 1: return SO_DEBUG;
    case 2: return SO_REUSEADDR;
    case 3: return SO_TYPE;
    case 4: return SO_ERROR;
    case 5: return SO_DONTROUTE;
    case 6: return SO_BROADCAST;
    case 7: return SO_SNDBUF;
    case 8: return SO_RCVBUF;
    case 9: return SO_KEEPALIVE;
    case 10: return SO_OOBINLINE;
    case 13: return SO_LINGER;
    case 15: return SO_REUSEPORT;
    case 18: return SO_RCVLOWAT;
    case 19: return SO_SNDLOWAT;
    case 20: return SO_RCVTIMEO;
    case 21: return SO_SNDTIMEO;
    case 30: return SO_ACCEPTCONN;
    }
  } else if (level == IPPROTO_TCP) {
    switch (option) {
    case 1: return TCP_NODELAY;
    case 2: return TCP_MAXSEG;
    case 4: return TCP_KEEPALIVE; // Linux TCP_KEEPIDLE
    case 5: return TCP_KEEPINTVL;
    case 6: return TCP_KEEPCNT;
    }
  } else if (level == IPPROTO_IP) {
    switch (option) {
    case 1: return IP_TOS;
    case 2: return IP_TTL;
    case 32: return IP_MULTICAST_IF;
    case 33: return IP_MULTICAST_TTL;
    case 34: return IP_MULTICAST_LOOP;
    case 35: return IP_ADD_MEMBERSHIP;
    case 36: return IP_DROP_MEMBERSHIP;
    }
  } else if (level == IPPROTO_IPV6) {
    switch (option) {
    case 16: return IPV6_UNICAST_HOPS;
    case 17: return IPV6_MULTICAST_IF;
    case 18: return IPV6_MULTICAST_HOPS;
    case 19: return IPV6_MULTICAST_LOOP;
    case 20: return IPV6_JOIN_GROUP;
    case 21: return IPV6_LEAVE_GROUP;
    case 26: return IPV6_V6ONLY;
    }
  }
  return option;
}

static long darwin_epoll_control(int descriptor, int operation, int target,
                                 const void *encoded) {
  if (encoded == NULL && operation != 2) {
    errno = EINVAL;
    return -1;
  }
  uint32_t events = 0;
  if (encoded != NULL)
    memcpy(&events, encoded, sizeof(events));
  struct kevent changes[4];
  int count = 0;
  if (operation == 3) {
    EV_SET(&changes[0], target, EVFILT_READ, EV_DELETE, 0, 0, NULL);
    EV_SET(&changes[1], target, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
    (void)kevent(descriptor, changes, 2, NULL, 0, NULL);
    count = 0;
  }
  const uint16_t flags = operation == 2 ? EV_DELETE : EV_ADD | EV_ENABLE;
  if ((events & 1) != 0 || operation == 2)
    EV_SET(&changes[count++], target, EVFILT_READ, flags, 0, 0,
           (void *)(intptr_t)target);
  if ((events & 4) != 0 || operation == 2)
    EV_SET(&changes[count++], target, EVFILT_WRITE, flags, 0, 0,
           (void *)(intptr_t)target);
  int result = kevent(descriptor, changes, count, NULL, 0, NULL);
  if (result == -1 && operation == 2 && errno == ENOENT)
    result = 0;
  return result;
}

static long darwin_epoll_wait(int descriptor, unsigned char *output,
                              int maximum, int timeout) {
  if (output == NULL || maximum <= 0) {
    errno = EINVAL;
    return -1;
  }
  struct kevent *events = calloc((size_t)maximum, sizeof(*events));
  if (events == NULL) {
    errno = ENOMEM;
    return -1;
  }
  const struct timespec duration = {.tv_sec = timeout / 1000,
                                    .tv_nsec = (timeout % 1000) * 1000000};
  int measured;
  do {
    measured = kevent(descriptor, NULL, 0, events, maximum,
                      timeout < 0 ? NULL : &duration);
  } while (measured < 0 && errno == EINTR);
  for (int index = 0; index < measured; ++index) {
    uint32_t flags = 0;
    if (events[index].filter == EVFILT_READ)
      flags |= 1;
    if (events[index].filter == EVFILT_WRITE)
      flags |= 4;
    if ((events[index].flags & EV_EOF) != 0)
      flags |= 16;
    if ((events[index].flags & EV_ERROR) != 0)
      flags |= 8;
    store_u32(output, (size_t)index * 12, flags);
    store_u32(output, (size_t)index * 12 + 4,
              (uint32_t)(uintptr_t)events[index].udata);
    store_u32(output, (size_t)index * 12 + 8, 0);
  }
  free(events);
  return measured;
}

// Linux and Darwin number most signals alike but not all (SIGUSR1, SIGCHLD,
// SIGBUS, ...): Darwin's number by Linux's, 0 where Darwin has none.
static const int darwin_signals[32] = {
    0,  1,  2,  3,  4,  5,  6,  10, 8,  9,  30, 11, 31, 13, 14, 15,
    0,  20, 19, 17, 18, 21, 22, 16, 24, 25, 26, 27, 28, 23, 0,  12};

static int linux_signal(int darwin) {
  for (int number = 1; number < 32; ++number)
    if (darwin_signals[number] == darwin)
      return number;
  return 0;
}

static sigset_t darwin_sigset(uint64_t linux_set) {
  sigset_t set;
  sigemptyset(&set);
  for (int number = 1; number < 32; ++number)
    if ((linux_set & (UINT64_C(1) << (number - 1))) != 0 &&
        darwin_signals[number] != 0)
      sigaddset(&set, darwin_signals[number]);
  return set;
}

static uint64_t linux_sigset(const sigset_t *set) {
  uint64_t linux_set = 0;
  for (int number = 1; number < 32; ++number)
    if (darwin_signals[number] != 0 && sigismember(set, darwin_signals[number]))
      linux_set |= UINT64_C(1) << (number - 1);
  return linux_set;
}

// rt_sigprocmask: Linux's how is 0/1/2 for block/unblock/set, its set 8 bytes.
static long darwin_sigprocmask(int64_t how, const void *linux_set,
                               void *linux_old, int64_t size) {
  static const int hows[3] = {SIG_BLOCK, SIG_UNBLOCK, SIG_SETMASK};
  if (size != 8 || (linux_set != NULL && (how < 0 || how > 2))) {
    errno = EINVAL;
    return -1;
  }
  sigset_t set;
  if (linux_set != NULL) {
    uint64_t bits;
    memcpy(&bits, linux_set, sizeof(bits));
    set = darwin_sigset(bits);
  }
  sigset_t old;
  const int failed = pthread_sigmask(linux_set != NULL ? hows[how] : SIG_BLOCK,
                                     linux_set != NULL ? &set : NULL, &old);
  if (failed != 0) {
    errno = failed;
    return -1;
  }
  if (linux_old != NULL) {
    const uint64_t bits = linux_sigset(&old);
    memcpy(linux_old, &bits, sizeof(bits));
  }
  return 0;
}

#if !ABLA_DARWIN_SYSCALLS
// A signalfd is a kqueue watching its signals with EVFILT_SIGNAL, which sees a
// signal sent to the process even while it is blocked; poll and the epoll
// adapter see the kqueue readable once one arrives. A read takes them as
// Linux's 128-byte signalfd_siginfo records and, as reading a signalfd does,
// accepts the pending signal. These descriptors (with whether they are
// nonblocking, which a read must honour itself) are the ones read and close
// look for.
#define DARWIN_SIGNAL_DESCRIPTORS 16
static int darwin_signal_descriptors[DARWIN_SIGNAL_DESCRIPTORS];
static int darwin_signal_nonblocking[DARWIN_SIGNAL_DESCRIPTORS];
static int darwin_signal_descriptor_count;

static int darwin_signal_slot(int descriptor) {
  if (__atomic_load_n(&darwin_signal_descriptor_count, __ATOMIC_ACQUIRE) == 0 ||
      descriptor < 0)
    return -1;
  for (int slot = 0; slot < DARWIN_SIGNAL_DESCRIPTORS; ++slot)
    if (__atomic_load_n(&darwin_signal_descriptors[slot], __ATOMIC_ACQUIRE) ==
        descriptor + 1)
      return slot;
  return -1;
}

static long darwin_close(int descriptor) {
  const int slot = darwin_signal_slot(descriptor);
  if (slot >= 0) {
    __atomic_store_n(&darwin_signal_descriptors[slot], 0, __ATOMIC_RELEASE);
    __atomic_sub_fetch(&darwin_signal_descriptor_count, 1, __ATOMIC_ACQ_REL);
  }
  return close(descriptor);
}

static long darwin_signalfd(int64_t descriptor, const void *linux_mask,
                            int64_t size, int64_t flags) {
  if (linux_mask == NULL || size != 8 ||
      (flags & ~(INT64_C(2048) | INT64_C(524288))) != 0) {
    errno = EINVAL;
    return -1;
  }
  int slot = -1;
  int watcher = (int)descriptor;
  if (descriptor != -1) {
    slot = darwin_signal_slot(watcher);
    if (slot < 0) {
      errno = EINVAL;
      return -1;
    }
  }
  uint64_t bits;
  memcpy(&bits, linux_mask, sizeof(bits));
  if (slot < 0) {
    for (int free_slot = 0; free_slot < DARWIN_SIGNAL_DESCRIPTORS; ++free_slot)
      if (darwin_signal_descriptors[free_slot] == 0) {
        slot = free_slot;
        break;
      }
    if (slot < 0) {
      errno = EMFILE;
      return -1;
    }
    watcher = kqueue();
    if (watcher < 0)
      return -1;
    configure_descriptor(watcher, flags);
    darwin_signal_nonblocking[slot] = (flags & 2048) != 0;
    __atomic_store_n(&darwin_signal_descriptors[slot], watcher + 1,
                     __ATOMIC_RELEASE);
    __atomic_add_fetch(&darwin_signal_descriptor_count, 1, __ATOMIC_ACQ_REL);
  }
  // Watch exactly the mask's signals: a changed mask drops the others.
  for (int number = 1; number < 32; ++number) {
    if (darwin_signals[number] == 0)
      continue;
    const int watched = (bits & (UINT64_C(1) << (number - 1))) != 0;
    struct kevent change;
    EV_SET(&change, darwin_signals[number], EVFILT_SIGNAL,
           watched ? EV_ADD | EV_ENABLE : EV_DELETE, 0, 0, NULL);
    if (kevent(watcher, &change, 1, NULL, 0, NULL) == -1 && watched) {
      if (descriptor == -1) {
        const int failure = errno;
        (void)darwin_close(watcher);
        errno = failure;
      }
      return -1;
    }
  }
  return watcher;
}

static long darwin_signalfd_read(int slot, int descriptor,
                                 unsigned char *output, size_t length) {
  enum { record = 128, most = 16 };
  size_t wanted = length / record;
  if (output == NULL || wanted == 0) {
    errno = EINVAL;
    return -1;
  }
  if (wanted > most)
    wanted = most;
  struct kevent events[most];
  const struct timespec now = {0, 0};
  int measured;
  do {
    measured = kevent(descriptor, NULL, 0, events, (int)wanted,
                      darwin_signal_nonblocking[slot] ? &now : NULL);
  } while (measured < 0 && errno == EINTR);
  if (measured == 0) {
    errno = EAGAIN;
    return -1;
  }
  if (measured < 0)
    return -1;
  for (int index = 0; index < measured; ++index) {
    const int signal = (int)events[index].ident;
    memset(output + (size_t)index * record, 0, record);
    store_u32(output, (size_t)index * record, (uint32_t)linux_signal(signal));
    sigset_t pending;
    if (sigpending(&pending) == 0 && sigismember(&pending, signal)) {
      sigset_t only;
      sigemptyset(&only);
      sigaddset(&only, signal);
      int taken;
      (void)sigwait(&only, &taken);
    }
  }
  return (long)measured * record;
}

#endif
// Darwin has no procfs. The one path the toolchain reads, `/proc/self/exe`
// (its own image, for the build cache identity and to re-run itself), names
// the running executable. Linux resolves that link to the image the process
// was started from even after the file is replaced; Darwin only has the path.
// The image's identity is therefore recorded before main, and a path that no
// longer names that image (an install renamed a new file over it) does not
// resolve: the caller sees ENOENT instead of another program's bytes.
#if !ABLA_DARWIN_SYSCALLS
static int darwin_image_known;
static dev_t darwin_image_device;
static ino_t darwin_image_inode;

__attribute__((constructor)) static void darwin_record_image(void) {
  char path[PATH_MAX];
  uint32_t size = PATH_MAX;
  struct stat information;
  if (_NSGetExecutablePath(path, &size) == 0 &&
      stat(path, &information) == 0) {
    darwin_image_device = information.st_dev;
    darwin_image_inode = information.st_ino;
    darwin_image_known = 1;
  }
}

static int darwin_is_image(const struct stat *information) {
  return darwin_image_known && information->st_dev == darwin_image_device &&
         information->st_ino == darwin_image_inode;
}

static int darwin_names_image(const char *path) {
  return path != NULL && strcmp(path, "/proc/self/exe") == 0;
}

// The running executable's path for `/proc/self/exe` (NULL with errno set when
// that path no longer names the running image); any other path unchanged.
static const char *darwin_linux_path(const char *path, char *buffer) {
  uint32_t size = PATH_MAX;
  struct stat information;
  if (!darwin_names_image(path))
    return path;
  if (_NSGetExecutablePath(buffer, &size) != 0 ||
      stat(buffer, &information) != 0 || !darwin_is_image(&information)) {
    errno = ENOENT;
    return NULL;
  }
  return buffer;
}
#endif

int64_t abla_darwin_linux_syscall(int64_t number, int64_t argument0,
                                  int64_t argument1, int64_t argument2,
                                  int64_t argument3, int64_t argument4,
                                  int64_t argument5) {
  long result = -1;
  switch (number) {
#if !ABLA_DARWIN_SYSCALLS
  case 0: {
    const int slot = darwin_signal_slot((int)argument0);
    result = slot >= 0 ? darwin_signalfd_read(
                             slot, (int)argument0,
                             (unsigned char *)(uintptr_t)argument1,
                             (size_t)argument2)
                       : read((int)argument0, (void *)(uintptr_t)argument1,
                              (size_t)argument2);
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 1:
    result = write((int)argument0, (const void *)(uintptr_t)argument1,
                   (size_t)argument2);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 3:
    result = darwin_close((int)argument0);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 5: {
    struct stat information;
    result = fstat((int)argument0, &information);
    if (result == 0) {
      unsigned char *output = (unsigned char *)(uintptr_t)argument1;
      memset(output, 0, 144);
      store_u32(output, 24, (uint32_t)information.st_mode);
      store_i64(output, 48, (int64_t)information.st_size);
      store_i64(output, 88, (int64_t)information.st_mtimespec.tv_sec);
      store_i64(output, 96, (int64_t)information.st_mtimespec.tv_nsec);
    }
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 7:
    result = darwin_poll((struct pollfd *)(uintptr_t)argument0, (nfds_t)argument1,
                  (int)argument2);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 8:
    result = lseek((int)argument0, (off_t)argument1, (int)argument2);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 14:
    result = darwin_sigprocmask(argument0, (const void *)(uintptr_t)argument1,
                                (void *)(uintptr_t)argument2, argument3);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 289:
    result = darwin_signalfd(argument0, (const void *)(uintptr_t)argument1,
                             argument2, argument3);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 16:
    result =
        darwin_ioctl((int)argument0, argument1, (void *)(uintptr_t)argument2);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 21:
    result = access((const char *)(uintptr_t)argument0, (int)argument1);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 33:
    result = dup2((int)argument0, (int)argument1);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 35:
    result = nanosleep((const struct timespec *)(uintptr_t)argument0,
                       (struct timespec *)(uintptr_t)argument1);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 39:
    result = getpid();
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 41: {
    const int descriptor =
        socket(darwin_socket_domain(argument0), darwin_socket_type(argument1),
               (int)argument2);
    configure_descriptor(descriptor, argument1);
    result = descriptor;
    break;
  }
  case 42:
  case 49: {
    struct sockaddr_storage address;
    socklen_t length = 0;
    if (darwin_sockaddr((const void *)(uintptr_t)argument1, (size_t)argument2,
                        &address, &length) == 0)
      result = number == 42 ? connect((int)argument0,
                                      (const struct sockaddr *)&address, length)
                            : bind((int)argument0,
                                   (const struct sockaddr *)&address, length);
    break;
  }
  case 44: {
    if (argument4 != 0 && argument5 > 0) {
      struct sockaddr_storage address;
      socklen_t length = 0;
      if (darwin_sockaddr((const void *)(uintptr_t)argument4, (size_t)argument5,
                          &address, &length) == 0)
        result = sendto((int)argument0, (const void *)(uintptr_t)argument1,
                        (size_t)argument2, darwin_message_flags(argument3),
                        (const struct sockaddr *)&address, length);
    } else
      result = send((int)argument0, (const void *)(uintptr_t)argument1,
                    (size_t)argument2, darwin_message_flags(argument3));
    break;
  }
  case 45: {
    struct sockaddr_storage address;
    socklen_t length = sizeof(address);
    result = recvfrom((int)argument0, (void *)(uintptr_t)argument1,
                      (size_t)argument2, (int)argument3,
                      argument4 == 0 ? NULL : (struct sockaddr *)&address,
                      argument4 == 0 ? NULL : &length);
    if (result >= 0 && argument4 != 0 &&
        linux_sockaddr((const struct sockaddr *)&address, length,
                       (void *)(uintptr_t)argument4,
                       (uint32_t *)(uintptr_t)argument5) != 0)
      result = -1;
    break;
  }
  case 46: {
    const unsigned char *encoded = (const unsigned char *)(uintptr_t)argument1;
    if (encoded == NULL) {
      errno = EINVAL;
      break;
    }
    uint64_t name = 0;
    uint32_t name_length = 0;
    uint64_t vectors = 0;
    uint64_t vector_count = 0;
    uint64_t control = 0;
    uint64_t control_length = 0;
    memcpy(&name, encoded, sizeof(name));
    memcpy(&name_length, encoded + 8, sizeof(name_length));
    memcpy(&vectors, encoded + 16, sizeof(vectors));
    memcpy(&vector_count, encoded + 24, sizeof(vector_count));
    memcpy(&control, encoded + 32, sizeof(control));
    memcpy(&control_length, encoded + 40, sizeof(control_length));
    struct msghdr message = {.msg_name = (void *)(uintptr_t)name,
                             .msg_namelen = (socklen_t)name_length,
                             .msg_iov = (struct iovec *)(uintptr_t)vectors,
                             .msg_iovlen = (int)vector_count,
                             .msg_control = (void *)(uintptr_t)control,
                             .msg_controllen = (socklen_t)control_length,
                             .msg_flags = 0};
    result = sendmsg((int)argument0, &message, darwin_message_flags(argument2));
    break;
  }
  case 50:
    result = listen((int)argument0, (int)argument1);
    break;
  case 51:
  case 52: {
    struct sockaddr_storage address;
    socklen_t length = sizeof(address);
    result =
        number == 51
            ? getsockname((int)argument0, (struct sockaddr *)&address, &length)
            : getpeername((int)argument0, (struct sockaddr *)&address, &length);
    if (result == 0)
      result = linux_sockaddr((const struct sockaddr *)&address, length,
                              (void *)(uintptr_t)argument1,
                              (uint32_t *)(uintptr_t)argument2);
    break;
  }
  case 54:
  case 55: {
    const int level = darwin_socket_level((int)argument1);
    const int option = darwin_socket_option(level, (int)argument2);
    if (number == 54)
      result =
          setsockopt((int)argument0, level, option,
                     (const void *)(uintptr_t)argument3, (socklen_t)argument4);
    else {
      result = getsockopt((int)argument0, level, option,
                          (void *)(uintptr_t)argument3,
                          (socklen_t *)(uintptr_t)argument4);
      if (result == 0 && level == SOL_SOCKET && option == SO_ERROR &&
          argument3 != 0) {
        int *error = (int *)(uintptr_t)argument3;
        *error = linux_errno(*error);
      }
      // Darwin's tv_usec is an int and padding; Linux reads a long.
      if (result == 0 && level == SOL_SOCKET &&
          (option == SO_RCVTIMEO || option == SO_SNDTIMEO) && argument3 != 0 &&
          argument4 != 0 && *(socklen_t *)(uintptr_t)argument4 >= 16)
        memset((char *)(uintptr_t)argument3 + 12, 0, 4);
    }
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 57:
#if TARGET_OS_IOS
    errno = ENOTSUP;
    result = -1;
#else
    result = fork();
#endif
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 59: {
#if TARGET_OS_IOS
    errno = ENOTSUP;
    result = -1;
#else
    char executable[PATH_MAX];
    const char *path =
        darwin_linux_path((const char *)(uintptr_t)argument0, executable);
    if (path != NULL)
      result = execve(path, (char *const *)(uintptr_t)argument1,
                      (char *const *)(uintptr_t)argument2);
#endif
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 60:
  case 231:
    _exit((int)argument0);
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 61:
#if TARGET_OS_IOS
    errno = ENOTSUP;
    result = -1;
#else
    result =
        waitpid((pid_t)argument0, (int *)(uintptr_t)argument1, (int)argument2);
#endif
    break;
  case 62:
#if TARGET_OS_IOS
    errno = ENOTSUP;
    result = -1;
#else
    result = kill((pid_t)argument0, (int)argument1);
#endif
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 72:
    result = fcntl((int)argument0, argument1 == 1030 ? F_DUPFD_CLOEXEC : (int)argument1,
                   argument1 == F_SETFL ? darwin_open_flags(argument2)
                                        : (int)argument2);
    if (result >= 0 && argument1 == F_GETFL)
      result = linux_open_flags((int)result);
    break;
  case 73:
    result = flock((int)argument0, (int)argument1);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 74:
    result = fsync((int)argument0);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 79: {
    char *output = (char *)(uintptr_t)argument0;
    if (getcwd(output, (size_t)argument1) != NULL)
      result = (long)strlen(output) + 1;
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 80:
    result = chdir((const char *)(uintptr_t)argument0);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 82:
    result = rename((const char *)(uintptr_t)argument0,
                    (const char *)(uintptr_t)argument1);
    break;
  case 83:
    result = mkdir((const char *)(uintptr_t)argument0, (mode_t)argument1);
    break;
  case 84:
    result = rmdir((const char *)(uintptr_t)argument0);
    break;
  case 87:
    result = unlink((const char *)(uintptr_t)argument0);
    break;
  case 88:
    result = symlink((const char *)(uintptr_t)argument0,
                     (const char *)(uintptr_t)argument1);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 89: {
    // Like Linux, the byte count without a terminator. The virtual image
    // link follows the same recorded-image check as open/stat; ordinary
    // filesystem links retain Darwin's native readlink behavior.
    const char *path = (const char *)(uintptr_t)argument0;
    if (darwin_names_image(path)) {
      if (argument2 <= 0) {
        errno = EINVAL;
        break;
      }
      char image[PATH_MAX];
      const char *resolved = darwin_linux_path(path, image);
      if (resolved != NULL) {
        size_t length = strlen(resolved);
        size_t capacity = (size_t)argument2;
        if (length > capacity)
          length = capacity;
        memcpy((void *)(uintptr_t)argument1, resolved, length);
        result = (long)length;
      }
    } else {
      result = readlink(path, (char *)(uintptr_t)argument1, (size_t)argument2);
    }
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 90:
    result = chmod((const char *)(uintptr_t)argument0, (mode_t)argument1);
    break;
  case 91:
    result = fchmod((int)argument0, (mode_t)argument1);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 95:
    result = umask((mode_t)argument0);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 109:
    result = setpgid((pid_t)argument0, (pid_t)argument1);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 217:
    result =
        darwin_getdents((int)argument0, (unsigned char *)(uintptr_t)argument1,
                        (size_t)argument2);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 97:
  case 160: {
    // getrlimit/setrlimit of RLIMIT_STACK (3 on both); Linux writes an
    // unlimited value as all ones, Darwin as RLIM_INFINITY.
    struct rlimit limits;
    int64_t *linux_limits = (int64_t *)(uintptr_t)argument1;
    if (argument0 != 3) {
      result = -1;
      errno = EINVAL;
    } else if (number == 97) {
      result = getrlimit(RLIMIT_STACK, &limits);
      if (result == 0) {
        linux_limits[0] = limits.rlim_cur == RLIM_INFINITY
                              ? -1
                              : (int64_t)limits.rlim_cur;
        linux_limits[1] = limits.rlim_max == RLIM_INFINITY
                              ? -1
                              : (int64_t)limits.rlim_max;
      }
    } else {
      limits.rlim_cur =
          linux_limits[0] < 0 ? RLIM_INFINITY : (rlim_t)linux_limits[0];
      limits.rlim_max =
          linux_limits[1] < 0 ? RLIM_INFINITY : (rlim_t)linux_limits[1];
      result = setrlimit(RLIMIT_STACK, &limits);
    }
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 228:
    result = clock_gettime(argument0 == 1 ? CLOCK_MONOTONIC : CLOCK_REALTIME,
                           (struct timespec *)(uintptr_t)argument1);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 232:
    result =
        darwin_epoll_wait((int)argument0, (unsigned char *)(uintptr_t)argument1,
                          (int)argument2, (int)argument3);
    break;
  case 233:
    result =
        darwin_epoll_control((int)argument0, (int)argument1, (int)argument2,
                             (const void *)(uintptr_t)argument3);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 257: {
    char executable[PATH_MAX];
    const char *requested = (const char *)(uintptr_t)argument1;
    const char *path = darwin_linux_path(requested, executable);
    if (path != NULL)
      result = openat(argument0 == -100 ? AT_FDCWD : (int)argument0, path,
                      darwin_open_flags(argument2), (mode_t)argument3);
    // The file opened is the one checked: a rename between the path check and
    // the open must not hand out the replacement's bytes.
    if (result >= 0 && darwin_names_image(requested)) {
      struct stat information;
      if (fstat((int)result, &information) != 0 ||
          !darwin_is_image(&information)) {
        close((int)result);
        errno = ENOENT;
        result = -1;
      }
    }
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 258:
    result = mkdirat((int)argument0, (const char *)(uintptr_t)argument1,
                     (mode_t)argument2);
    break;
  case 263:
    if (argument2 != 0 && argument2 != 512) { errno = ENOTSUP; break; }
    result = unlinkat((int)argument0, (const char *)(uintptr_t)argument1,
                      argument2 == 512 ? AT_REMOVEDIR : 0);
    break;
  case 264:
    result = renameat((int)argument0, (const char *)(uintptr_t)argument1,
                      (int)argument2, (const char *)(uintptr_t)argument3);
    break;
  case 266:
    result = symlinkat((const char *)(uintptr_t)argument0, (int)argument1,
                       (const char *)(uintptr_t)argument2);
    break;
  case 316:
    if (argument4 != 1) { errno = ENOTSUP; break; }
    result = renameatx_np(argument0 == -100 ? AT_FDCWD : (int)argument0,
                          (const char *)(uintptr_t)argument1,
                          argument2 == -100 ? AT_FDCWD : (int)argument2,
                          (const char *)(uintptr_t)argument3,
                          RENAME_EXCL);
    break;
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 262: {
    struct stat information;
    char executable[PATH_MAX];
    // Linux's AT_SYMLINK_NOFOLLOW (0x100) is Darwin's AT_SYMLINK_NOFOLLOW.
    const char *path =
        darwin_linux_path((const char *)(uintptr_t)argument1, executable);
    if (path != NULL)
      result = fstatat(argument0 == -100 ? AT_FDCWD : (int)argument0, path,
                       &information,
                       (argument3 & 0x100) ? AT_SYMLINK_NOFOLLOW : 0);
    if (result == 0) {
      unsigned char *output = (unsigned char *)(uintptr_t)argument2;
      memset(output, 0, 144);
      store_u32(output, 24, (uint32_t)information.st_mode);
      store_i64(output, 48, (int64_t)information.st_size);
      store_i64(output, 88, (int64_t)information.st_mtimespec.tv_sec);
      store_i64(output, 96, (int64_t)information.st_mtimespec.tv_nsec);
    }
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 288: {
    struct sockaddr_storage address;
    socklen_t length = sizeof(address);
    const int descriptor = accept(
        (int)argument0, argument1 == 0 ? NULL : (struct sockaddr *)&address,
        argument1 == 0 ? NULL : &length);
    configure_descriptor(descriptor, argument3);
    result = descriptor;
    if (result >= 0 && argument1 != 0 &&
        linux_sockaddr((const struct sockaddr *)&address, length,
                       (void *)(uintptr_t)argument1,
                       (uint32_t *)(uintptr_t)argument2) != 0)
      result = -1;
    break;
  }
  case 291: {
    const int descriptor = kqueue();
    configure_descriptor(descriptor, argument0);
    result = descriptor;
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 293: {
    int *descriptors = (int *)(uintptr_t)argument0;
    result = pipe(descriptors);
    if (result == 0) {
      configure_descriptor(descriptors[0], argument1);
      configure_descriptor(descriptors[1], argument1);
    }
    break;
  }
#endif
#if !ABLA_DARWIN_SYSCALLS
  case 278:
  case 318:
    arc4random_buf((void *)(uintptr_t)argument0, (size_t)argument1);
    result = argument1;
    break;
#endif
  default:
    errno = ENOSYS;
    break;
  }
  if (result == -1)
    return -(int64_t)linux_errno(errno);
  return (int64_t)result;
}

// glibc's malloc_trim, which the compiler calls once a build's front-end heap is
// collected: here every malloc zone gives its free pages back.
int malloc_trim(size_t pad) {
  (void)pad;
  malloc_zone_pressure_relief(NULL, 0);
  return 1;
}

// libSystem's fork, for the Abla dispatcher's fork 57 on macOS (stdlib/abla/runtime/platform/host.ab): its fork
// handlers must run, or a child that goes on to run C code is broken (#811). The dispatcher names this, not fork,
// so an iOS build, which emits the runtime whole, names no process API; iOS refuses process creation here. Weak: the
// compiler defines its own (src/darwin_fork_export.ab, for the code it JIT-compiles on every host), which wins there.
__attribute__((weak)) int64_t abla_darwin_fork(void) {
#if TARGET_OS_IOS
  return -1;
#else
  return (int64_t)fork();
#endif
}
