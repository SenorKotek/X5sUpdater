#include "CZip.h"
#include <zlib.h>
#include <limits.h>
int x5s_inflate_raw(const uint8_t *src, size_t source_length, uint8_t *dst, size_t destination_length) {
    if (source_length > UINT_MAX || destination_length > UINT_MAX) return -1;
    z_stream s = {0};
    s.next_in = (Bytef *)src; s.avail_in = (uInt)source_length;
    s.next_out = dst; s.avail_out = (uInt)destination_length;
    if (inflateInit2(&s, -MAX_WBITS) != Z_OK) return -2;
    int r = inflate(&s, Z_FINISH);
    int valid = r == Z_STREAM_END && s.total_out == destination_length && s.total_in == source_length;
    inflateEnd(&s);
    return valid ? 0 : -3;
}
