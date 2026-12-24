#ifndef ALKUCLOUD_H
#define ALKUCLOUD_H

#include <stddef.h>
#include <stdint.h>

/// Argon2id with one lane (the reference code in argon2/); 0 when it worked. `memory` is in KiB.
int alkucloud_argon2id(uint32_t iterations, uint32_t memory, const void *password, size_t password_length,
                       const void *salt, size_t salt_length, void *hash, size_t hash_length);

/// Deflate without a header (RFC 1951), which is what Apple's NSData calls ".zlib". Both give the length written, or -1
/// when `out` is too small or the data is damaged.
long alkucloud_deflate(const void *data, size_t length, void *out, size_t capacity);
long alkucloud_inflate(const void *data, size_t length, void *out, size_t capacity);

/// Writes a report to `path` when the program crashes, then lets the system end it as usual. `header` ("name=value" lines)
/// goes in as it is. Nothing is sent. 0 when it is set up; calling it again changes nothing.
int alkucloud_catch_crashes(const char *path, const char *header);

/// From now on a crash leaves "<signal> <milliseconds since this call>" at `path`, for the recovery window of the next start.
/// NULL: no longer. Nothing about the user is in it, and it never leaves the computer.
int alkucloud_mark_crashes(const char *path);

#endif
