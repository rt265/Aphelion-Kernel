/* SPDX-License-Identifier: GPL-2.0-only */
/* Kernel API lineage: adapted for Linux by Sven Schmidt <4sschmid@informatik.uni-hamburg.de>. */
#include <linux/init.h>
#include <linux/kernel.h>
#include <linux/module.h>

#define LZ4_KERNEL_DECOMPRESS_ONLY
#include "lz4_kernel_namespace.h"
#include "lz4.c"
#include "lz4_kernel_unnamespace.h"
#undef LZ4_KERNEL_DECOMPRESS_ONLY

#include <linux/lz4.h>
#define LZ4_KERNEL_ASSERT_DECODE
#include "lz4_kernel_abi.h"
#undef LZ4_KERNEL_ASSERT_DECODE

#if !defined(STATIC) && defined(CONFIG_ARM64) && \
	defined(CONFIG_KERNEL_MODE_NEON)
#include <asm/simd.h>
#include "lz4_neon.h"

static bool lz4_neon_usable(const char *source, char *dest, int compressed_size,
			    int output_size)
{
	unsigned long src = (unsigned long)source;
	unsigned long dst = (unsigned long)dest;

	if (compressed_size <= LZ4_FAST_MARGIN ||
	    output_size <= LZ4_FAST_MARGIN || !may_use_simd())
		return false;

	/* Preserve in-place decoding without forming overflowing end pointers. */
	if (src <= dst)
		return dst - src >= (unsigned int)compressed_size;
	return src - dst >= (unsigned int)output_size;
}
#endif

int LZ4_decompress_safe(const char *source, char *dest, int compressedSize,
			int maxDecompressedSize)
{
#if !defined(STATIC) && defined(CONFIG_ARM64) && \
	defined(CONFIG_KERNEL_MODE_NEON)
	if (lz4_neon_usable(source, dest, compressedSize, maxDecompressedSize))
		return lz4_decompress_neon(source, dest, compressedSize,
					   maxDecompressedSize);
#endif
	return lz4_v111_decompress_safe(source, dest, compressedSize,
					maxDecompressedSize);
}

int LZ4_decompress_safe_partial(const char *source, char *dest,
				int compressedSize, int targetOutputSize,
				int maxDecompressedSize)
{
	return lz4_v111_decompress_safe_partial(source, dest, compressedSize,
						targetOutputSize,
						maxDecompressedSize);
}

int LZ4_decompress_fast(const char *source, char *dest, int originalSize)
{
	return lz4_v111_decompress_fast(source, dest, originalSize);
}

int LZ4_setStreamDecode(LZ4_streamDecode_t *stream, const char *dictionary,
			int dictSize)
{
	return lz4_v111_setStreamDecode((lz4_v111_streamDecode_t *)stream,
					dictionary, dictSize);
}

int LZ4_decompress_safe_continue(LZ4_streamDecode_t *stream, const char *source,
				 char *dest, int compressedSize,
				 int maxDecompressedSize)
{
	return lz4_v111_decompress_safe_continue(
		(lz4_v111_streamDecode_t *)stream, source, dest, compressedSize,
		maxDecompressedSize);
}

int LZ4_decompress_fast_continue(LZ4_streamDecode_t *stream, const char *source,
				 char *dest, int originalSize)
{
	return lz4_v111_decompress_fast_continue(
		(lz4_v111_streamDecode_t *)stream, source, dest, originalSize);
}

int LZ4_decompress_safe_usingDict(const char *source, char *dest,
				  int compressedSize, int maxDecompressedSize,
				  const char *dictStart, int dictSize)
{
	/* The private zero-dictionary path calls the generic core directly. */
	return lz4_v111_decompress_safe_usingDict(source, dest, compressedSize,
						  maxDecompressedSize,
						  dictStart, dictSize);
}

int LZ4_decompress_fast_usingDict(const char *source, char *dest,
				  int originalSize, const char *dictStart,
				  int dictSize)
{
	return lz4_v111_decompress_fast_usingDict(source, dest, originalSize,
						  dictStart, dictSize);
}

#ifndef STATIC
EXPORT_SYMBOL(LZ4_decompress_safe);
EXPORT_SYMBOL(LZ4_decompress_safe_partial);
EXPORT_SYMBOL(LZ4_decompress_fast);
EXPORT_SYMBOL(LZ4_setStreamDecode);
EXPORT_SYMBOL(LZ4_decompress_safe_continue);
EXPORT_SYMBOL(LZ4_decompress_fast_continue);
EXPORT_SYMBOL(LZ4_decompress_safe_usingDict);
EXPORT_SYMBOL(LZ4_decompress_fast_usingDict);

MODULE_LICENSE("Dual BSD/GPL");
MODULE_DESCRIPTION("LZ4 decompressor");
#endif
