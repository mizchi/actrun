#include <errno.h>
#include <stdint.h>
#include <string.h>

#include "moonbit.h"

#ifndef _WIN32
#include <dirent.h>
#endif

/*
 * List a directory in one pass over its stream, for read_dir_entries.
 *
 * Every name but "." and ".." is packed into buf as a 4-byte little-endian
 * length and the name's bytes. Returns the number of bytes the whole listing
 * takes; when that is more than buf_size, buf holds only the entries that fit
 * and the caller retries with a larger buffer. Returns -1 when the directory
 * cannot be opened or read, and -2 where this is not implemented (Windows).
 *
 * moonbitlang/x's read_dir counts the entries, rewinds and fills an array of
 * that size in a second pass. When another process removes an entry between
 * the passes the array keeps a NULL, which crashes the caller; when one is
 * added, the second pass writes past the array. One pass has neither problem.
 */
MOONBIT_FFI_EXPORT int32_t actrun_read_dir_ffi(
  moonbit_bytes_t path,
  moonbit_bytes_t buf,
  int32_t buf_size
) {
#ifdef _WIN32
  (void)path;
  (void)buf;
  (void)buf_size;
  return -2;
#else
  DIR *dir = opendir((const char *)path);
  if (dir == NULL) {
    return -1;
  }
  int64_t total = 0;
  for (;;) {
    errno = 0;
    struct dirent *entry = readdir(dir);
    if (entry == NULL) {
      break;
    }
    const char *name = entry->d_name;
    if (name[0] == '.' &&
        (name[1] == '\0' || (name[1] == '.' && name[2] == '\0'))) {
      continue;
    }
    size_t length = strlen(name);
    if (total + 4 + (int64_t)length <= (int64_t)buf_size) {
      uint8_t *out = buf + total;
      out[0] = (uint8_t)(length & 0xff);
      out[1] = (uint8_t)((length >> 8) & 0xff);
      out[2] = (uint8_t)((length >> 16) & 0xff);
      out[3] = (uint8_t)((length >> 24) & 0xff);
      memcpy(out + 4, name, length);
    }
    total += 4 + (int64_t)length;
    if (total > INT32_MAX) {
      closedir(dir);
      return -1;
    }
  }
  int failed = errno != 0;
  closedir(dir);
  return failed ? -1 : (int32_t)total;
#endif
}
