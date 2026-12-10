// The few calls the lock file of exclusive_lock.mbt needs from the OS, for the
// native build. The Node build makes the same calls through its own modules.

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

#include "moonbit.h"

// 1 when no process has the id `pid`; 0 when one does, also one this process
// may not signal, or when `pid` names no single process.
MOONBIT_FFI_EXPORT int32_t actrun_lock_process_gone(int32_t pid) {
  if (pid <= 0) {
    return 0;
  }
  if (kill((pid_t)pid, 0) == 0) {
    return 0;
  }
  return errno == ESRCH ? 1 : 0;
}

MOONBIT_FFI_EXPORT int32_t actrun_lock_pid(void) { return (int32_t)getpid(); }

// Make `dst` a hard link to `src`, both NUL-terminated paths: 0 when made, 1
// when `dst` exists, 2 when it cannot be made otherwise (as on a filesystem
// without hard links).
MOONBIT_FFI_EXPORT int32_t actrun_lock_link(moonbit_bytes_t src,
                                            moonbit_bytes_t dst) {
  if (link((const char *)src, (const char *)dst) == 0) {
    return 0;
  }
  return errno == EEXIST ? 1 : 2;
}

MOONBIT_FFI_EXPORT moonbit_bytes_t actrun_lock_hostname(void) {
  char name[256];
  if (gethostname(name, sizeof name) != 0) {
    name[0] = '\0';
  }
  name[sizeof name - 1] = '\0';
  int32_t length = (int32_t)strlen(name);
  moonbit_bytes_t out = moonbit_make_bytes(length, 0);
  memcpy(out, name, (size_t)length);
  return out;
}

// 64 random bits, or 0 when /dev/urandom cannot be read.
MOONBIT_FFI_EXPORT uint64_t actrun_lock_random(void) {
  uint64_t value = 0;
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd >= 0) {
    if (read(fd, &value, sizeof value) != (ssize_t)sizeof value) {
      value = 0;
    }
    close(fd);
  }
  return value;
}
