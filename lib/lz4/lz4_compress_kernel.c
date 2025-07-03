/* SPDX-License-Identifier: GPL-2.0-only */
/* Kernel API lineage: adapted for Linux by Sven Schmidt <4sschmid@informatik.uni-hamburg.de>. */
#include <linux/kernel.h>
#include <linux/module.h>

#define LZ4_KERNEL_COMPRESS_ONLY
#include "lz4_kernel_namespace.h"
#include "lz4.c"
#include "lz4_kernel_unnamespace.h"
#undef LZ4_KERNEL_COMPRESS_ONLY

#include <linux/lz4.h>
#define LZ4_KERNEL_ASSERT_FAST
#include "lz4_kernel_abi.h"
#undef LZ4_KERNEL_ASSERT_FAST

int LZ4_compress_fast(const char *source, char *dest, int inputSize,
		      int maxOutputSize, int acceleration, void *wrkmem)
{
	return lz4_v110_compress_fast_extState(wrkmem, source, dest, inputSize,
					       maxOutputSize, acceleration);
}
EXPORT_SYMBOL(LZ4_compress_fast);

int LZ4_compress_default(const char *source, char *dest, int inputSize,
			 int maxOutputSize, void *wrkmem)
{
	return LZ4_compress_fast(source, dest, inputSize, maxOutputSize,
				 LZ4_ACCELERATION_DEFAULT, wrkmem);
}
EXPORT_SYMBOL(LZ4_compress_default);

int LZ4_compress_destSize(const char *source, char *dest, int *sourceSizePtr,
			  int targetDestSize, void *wrkmem)
{
	return lz4_v110_compress_destSize_extState(
		wrkmem, source, dest, sourceSizePtr, targetDestSize, 1);
}
EXPORT_SYMBOL(LZ4_compress_destSize);

void LZ4_resetStream(LZ4_stream_t *stream)
{
	lz4_v110_resetStream((lz4_v110_stream_t *)stream);
}

int LZ4_loadDict(LZ4_stream_t *stream, const char *dictionary, int dictSize)
{
	return lz4_v110_loadDict((lz4_v110_stream_t *)stream, dictionary,
				 dictSize);
}
EXPORT_SYMBOL(LZ4_loadDict);

int LZ4_saveDict(LZ4_stream_t *stream, char *safeBuffer, int dictSize)
{
	return lz4_v110_saveDict((lz4_v110_stream_t *)stream, safeBuffer,
				 dictSize);
}
EXPORT_SYMBOL(LZ4_saveDict);

int LZ4_compress_fast_continue(LZ4_stream_t *stream, const char *source,
			       char *dest, int inputSize, int maxOutputSize,
			       int acceleration)
{
	return lz4_v110_compress_fast_continue((lz4_v110_stream_t *)stream,
					       source, dest, inputSize,
					       maxOutputSize, acceleration);
}
EXPORT_SYMBOL(LZ4_compress_fast_continue);

MODULE_LICENSE("Dual BSD/GPL");
MODULE_DESCRIPTION("LZ4 compressor");
