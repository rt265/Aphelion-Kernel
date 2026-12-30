/* SPDX-License-Identifier: GPL-2.0-only */
/* Private upstream symbol namespace for the kernel ABI frontends. */
#ifndef LZ4_KERNEL_NAMESPACE_H
#define LZ4_KERNEL_NAMESPACE_H

#include <linux/string.h>
#include <linux/types.h>

#define LZ4_FREESTANDING 1
#define LZ4_KERNEL_PRIVATE_API
#define LZ4_DISABLE_DEPRECATE_WARNINGS
#define LZ4_memcpy(dst, src, size) __builtin_memcpy((dst), (src), (size))
#define LZ4_memmove(dst, src, size) __builtin_memmove((dst), (src), (size))
#define LZ4_memset(dst, value, size) memset((dst), (value), (size))
/* Upstream spells it __attribute__((noinline)), which the kernel macro breaks. */
#define LZ4_FORCE_NOINLINE static noinline
#define LZ4_SEPARATE_FUNCTION static noinline

#define LZ4_stream_t lz4_v112_stream_t
#define LZ4_stream_t_internal lz4_v112_stream_t_internal
#define LZ4_streamDecode_t lz4_v112_streamDecode_t
#define LZ4_streamDecode_t_internal lz4_v112_streamDecode_t_internal
#define LZ4_streamHC_t lz4_v112_streamHC_t
#define LZ4HC_CCtx_internal lz4_v112_C_CCtx_internal

#define LZ4_compress_fast_extState lz4_v112_compress_fast_extState
#define LZ4_compress_fast lz4_v112_compress_fast
#define LZ4_compress_default lz4_v112_compress_default
#define LZ4_compress_destSize_extState lz4_v112_compress_destSize_extState
#define LZ4_compress_destSize lz4_v112_compress_destSize
#define LZ4_resetStream lz4_v112_resetStream
#define LZ4_compress_forceExtDict lz4_v112_compress_forceExtDict
#define LZ4_decompress_safe_forceExtDict lz4_v112_decompress_safe_forceExtDict
#define LZ4_decompress_safe_partial_forceExtDict lz4_v112_decompress_safe_partial_forceExtDict
#define LZ4_loadDict lz4_v112_loadDict
#define LZ4_saveDict lz4_v112_saveDict
#define LZ4_compress_fast_continue lz4_v112_compress_fast_continue
#define LZ4_decompress_safe lz4_v112_decompress_safe
#define LZ4_decompress_safe_partial lz4_v112_decompress_safe_partial
#define LZ4_decompress_incomplete lz4_v112_decompress_incomplete
#define LZ4_decompress_fast lz4_v112_decompress_fast
#define LZ4_setStreamDecode lz4_v112_setStreamDecode
#define LZ4_decompress_safe_continue lz4_v112_decompress_safe_continue
#define LZ4_decompress_fast_continue lz4_v112_decompress_fast_continue
#define LZ4_decompress_safe_usingDict lz4_v112_decompress_safe_usingDict
#define LZ4_decompress_fast_usingDict lz4_v112_decompress_fast_usingDict
#define LZ4_compressBound lz4_v112_compressBound
#define LZ4_compress_HC_extStateHC lz4_v112_compress_HC_extStateHC
#define LZ4_compress_HC_extStateHC_fastReset lz4_v112_compress_HC_extStateHC_fastReset
#define LZ4_resetStreamHC lz4_v112_resetStreamHC
#define LZ4_loadDictHC lz4_v112_loadDictHC
#define LZ4_compress_HC_continue lz4_v112_compress_HC_continue
#define LZ4_saveDictHC lz4_v112_saveDictHC

#endif /* LZ4_KERNEL_NAMESPACE_H */
