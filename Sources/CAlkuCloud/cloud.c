#include "alkucloud.h"
#include "argon2.h"
#include <string.h>
#include <zlib.h>

int alkucloud_argon2id(uint32_t iterations, uint32_t memory, const void *password, size_t password_length,
                       const void *salt, size_t salt_length, void *hash, size_t hash_length) {
    return argon2id_hash_raw(iterations, memory, 1, password, password_length, salt, salt_length, hash, hash_length);
}

long alkucloud_deflate(const void *data, size_t length, void *out, size_t capacity) {
    z_stream stream;
    memset(&stream, 0, sizeof stream);
    if (deflateInit2(&stream, 5, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) return -1;
    stream.next_in = (Bytef *)data; stream.avail_in = (uInt)length;
    stream.next_out = out; stream.avail_out = (uInt)capacity;
    int code = deflate(&stream, Z_FINISH);
    long written = code == Z_STREAM_END ? (long)stream.total_out : -1;
    deflateEnd(&stream);
    return written;
}

long alkucloud_inflate(const void *data, size_t length, void *out, size_t capacity) {
    z_stream stream;
    memset(&stream, 0, sizeof stream);
    if (inflateInit2(&stream, -15) != Z_OK) return -1;
    stream.next_in = (Bytef *)data; stream.avail_in = (uInt)length;
    stream.next_out = out; stream.avail_out = (uInt)capacity;
    int code = inflate(&stream, Z_FINISH);
    long written = code == Z_STREAM_END ? (long)stream.total_out : -1;
    inflateEnd(&stream);
    return written;
}
