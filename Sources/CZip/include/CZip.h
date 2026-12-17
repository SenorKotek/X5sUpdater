#ifndef X5S_CZIP_H
#define X5S_CZIP_H
#include <stddef.h>
#include <stdint.h>
int x5s_inflate_raw(const uint8_t *src, size_t source_length, uint8_t *dst, size_t destination_length);
#endif
