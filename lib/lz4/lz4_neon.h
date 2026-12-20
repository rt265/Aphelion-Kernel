/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef LZ4_NEON_H
#define LZ4_NEON_H

#define LZ4_FAST_MARGIN 128

/* Private entry point; call only after the architecture/runtime SIMD gate. */
int lz4_decompress_neon(const char *src, char *dst, int src_size,
			 int dst_capacity);

#endif /* LZ4_NEON_H */
