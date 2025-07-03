/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef LZ4_KERNEL_ABI_H
#define LZ4_KERNEL_ABI_H

#include <linux/build_bug.h>
#include <linux/lz4.h>
#include <linux/stddef.h>

#if defined(LZ4_KERNEL_ASSERT_FAST)
static_assert(sizeof(lz4_v110_stream_t) == sizeof(LZ4_stream_t));
static_assert(sizeof(lz4_v110_stream_t) == LZ4_MEM_COMPRESS);
static_assert(__alignof__(lz4_v110_stream_t) <= __alignof__(LZ4_stream_t));
static_assert(offsetof(lz4_v110_stream_t_internal, hashTable) ==
	      offsetof(LZ4_stream_t_internal, hashTable));
static_assert(offsetof(lz4_v110_stream_t_internal, currentOffset) ==
	      offsetof(LZ4_stream_t_internal, currentOffset));
static_assert(offsetof(lz4_v110_stream_t_internal, tableType) ==
	      offsetof(LZ4_stream_t_internal, initCheck));
static_assert(offsetof(lz4_v110_stream_t_internal, dictionary) ==
	      offsetof(LZ4_stream_t_internal, dictionary));
static_assert(offsetof(lz4_v110_stream_t_internal, dictCtx) ==
	      offsetof(LZ4_stream_t_internal, bufferStart));
static_assert(offsetof(lz4_v110_stream_t_internal, dictSize) ==
	      offsetof(LZ4_stream_t_internal, dictSize));
#endif

#if defined(LZ4_KERNEL_ASSERT_DECODE)
/* The decoder's tracking state has a stable in-place public overlay as well. */
static_assert(sizeof(lz4_v110_streamDecode_t) == sizeof(LZ4_streamDecode_t));
static_assert(__alignof__(lz4_v110_streamDecode_t) <=
	      __alignof__(LZ4_streamDecode_t));
static_assert(offsetof(lz4_v110_streamDecode_t_internal, externalDict) ==
	      offsetof(LZ4_streamDecode_t_internal, externalDict));
static_assert(offsetof(lz4_v110_streamDecode_t_internal, extDictSize) ==
	      offsetof(LZ4_streamDecode_t_internal, extDictSize));
static_assert(offsetof(lz4_v110_streamDecode_t_internal, prefixEnd) ==
	      offsetof(LZ4_streamDecode_t_internal, prefixEnd));
static_assert(offsetof(lz4_v110_streamDecode_t_internal, prefixSize) ==
	      offsetof(LZ4_streamDecode_t_internal, prefixSize));
#endif

#if defined(LZ4_KERNEL_ASSERT_HC)
/* HC private state and its alignment must fit the historical workspace union. */
static_assert(sizeof(lz4_v110_streamHC_t) == sizeof(LZ4_streamHC_t));
static_assert(sizeof(lz4_v110_streamHC_t) == LZ4HC_MEM_COMPRESS);
static_assert(__alignof__(lz4_v110_streamHC_t) <= __alignof__(LZ4_streamHC_t));
static_assert(sizeof(lz4_v110_C_CCtx_internal) <= sizeof(LZ4_streamHC_t));
static_assert(offsetof(lz4_v110_C_CCtx_internal, hashTable) ==
	      offsetof(LZ4HC_CCtx_internal, hashTable));
static_assert(offsetof(lz4_v110_C_CCtx_internal, chainTable) ==
	      offsetof(LZ4HC_CCtx_internal, chainTable));
static_assert(offsetof(lz4_v110_C_CCtx_internal, end) ==
	      offsetof(LZ4HC_CCtx_internal, end));
static_assert(offsetof(lz4_v110_C_CCtx_internal, prefixStart) ==
	      offsetof(LZ4HC_CCtx_internal, base));
static_assert(offsetof(lz4_v110_C_CCtx_internal, dictStart) ==
	      offsetof(LZ4HC_CCtx_internal, dictBase));
static_assert(offsetof(lz4_v110_C_CCtx_internal, dictLimit) ==
	      offsetof(LZ4HC_CCtx_internal, dictLimit));
static_assert(offsetof(lz4_v110_C_CCtx_internal, lowLimit) ==
	      offsetof(LZ4HC_CCtx_internal, lowLimit));
static_assert(offsetof(lz4_v110_C_CCtx_internal, nextToUpdate) ==
	      offsetof(LZ4HC_CCtx_internal, nextToUpdate));
static_assert(offsetof(lz4_v110_C_CCtx_internal, compressionLevel) ==
	      offsetof(LZ4HC_CCtx_internal, compressionLevel));
#endif

#endif /* LZ4_KERNEL_ABI_H */
