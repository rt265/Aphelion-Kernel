/* SPDX-License-Identifier: GPL-2.0-only */
/* Kernel API lineage: adapted for Linux by Sven Schmidt <4sschmid@informatik.uni-hamburg.de>. */
#include <linux/kernel.h>
#include <linux/module.h>
#include "lz4_kernel_namespace.h"
#define LZ4_HC_STATIC_LINKING_ONLY
#include "lz4hc.h"
/* Common-only LZ4 has no bound function body in this translation unit. */
static inline int lz4_v111_compressBound(int inputSize)
{
	return LZ4_COMPRESSBOUND(inputSize);
}
#include "lz4hc.c"
#include "lz4_kernel_unnamespace.h"
#include <linux/lz4.h>
#define LZ4_KERNEL_ASSERT_HC
#include "lz4_kernel_abi.h"
#undef LZ4_KERNEL_ASSERT_HC

int LZ4_compress_HC(const char *source, char *dest, int sourceSize,
		    int maxOutputSize, int compressionLevel, void *wrkmem)
{
	return lz4_v111_compress_HC_extStateHC(wrkmem, source, dest, sourceSize,
					       maxOutputSize, compressionLevel);
}
EXPORT_SYMBOL(LZ4_compress_HC);

void LZ4_resetStreamHC(LZ4_streamHC_t *stream, int compressionLevel)
{
	lz4_v111_resetStreamHC((lz4_v111_streamHC_t *)stream, compressionLevel);
}
EXPORT_SYMBOL(LZ4_resetStreamHC);

int LZ4_loadDictHC(LZ4_streamHC_t *stream, const char *dictionary, int dictSize)
{
	return lz4_v111_loadDictHC((lz4_v111_streamHC_t *)stream, dictionary,
				   dictSize);
}
EXPORT_SYMBOL(LZ4_loadDictHC);

int LZ4_compress_HC_continue(LZ4_streamHC_t *stream, const char *source,
			     char *dest, int sourceSize, int maxOutputSize)
{
	return lz4_v111_compress_HC_continue((lz4_v111_streamHC_t *)stream,
					     source, dest, sourceSize,
					     maxOutputSize);
}
EXPORT_SYMBOL(LZ4_compress_HC_continue);

int LZ4_saveDictHC(LZ4_streamHC_t *stream, char *safeBuffer, int dictSize)
{
	return lz4_v111_saveDictHC((lz4_v111_streamHC_t *)stream, safeBuffer,
				   dictSize);
}
EXPORT_SYMBOL(LZ4_saveDictHC);

MODULE_LICENSE("Dual BSD/GPL");
MODULE_DESCRIPTION("LZ4 HC compressor");
