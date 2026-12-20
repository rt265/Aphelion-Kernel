// SPDX-License-Identifier: GPL-2.0-only
/*
 * Private wrapper for the ARM64 LZ4 NEON prefix decoder.
 *
 * The assembly implementation is imported from the Android kernel change
 * 0ac937ecd2c0d83f65c7b9250e454bb1eb307697 (阿菌•未霜 <799620521@qq.com>).
 */
#include <asm/cputype.h>
#include <linux/linkage.h>
#include <asm/neon.h>
#include <linux/lz4.h>
#include <linux/types.h>

#include "../lz4_neon.h"

asmlinkage int _lz4_decompress_asm(uint8_t **dst_ptr, uint8_t *dst_begin,
				   uint8_t *dst_end, const uint8_t **src_ptr,
				   const uint8_t *src_end, bool dip);

asmlinkage int _lz4_decompress_asm_noprfm(uint8_t **dst_ptr, uint8_t *dst_begin,
					  uint8_t *dst_end,
					  const uint8_t **src_ptr,
					  const uint8_t *src_end, bool dip);

/*
 * Called only by the safe full-block decoder after its SIMD eligibility and
 * overlap checks. The 128-byte tail reserve bounds the assembly's deliberate
 * vector overreads and overwrites; the generic decoder handles the remainder.
 */
noinline int lz4_decompress_neon(const char *src, char *dst, int src_size,
				 int dst_capacity)
{
	const uint8_t *ip = (const uint8_t *)src;
	const uint8_t *iend;
	const uint8_t *fast_iend;
	uint8_t *op = (uint8_t *)dst;
	uint8_t *oend;
	uint8_t *fast_oend;
	int ret;

	iend = ip + src_size;
	oend = op + dst_capacity;
	fast_iend = iend - LZ4_FAST_MARGIN;
	fast_oend = oend - LZ4_FAST_MARGIN;

	kernel_neon_begin();
	switch (read_cpuid_part_number()) {
	case ARM_CPU_PART_CORTEX_A53:
		ret = _lz4_decompress_asm_noprfm(&op, (uint8_t *)dst, fast_oend,
						 &ip, fast_iend, false);
		break;
	default:
		ret = _lz4_decompress_asm(&op, (uint8_t *)dst, fast_oend, &ip,
					  fast_iend, false);
		break;
	}
	kernel_neon_end();

	/* Restart from the original cursors if the prefix decoder rejected it. */
	if (ret < 0)
		return LZ4_decompress_safe_usingDict(src, dst, src_size,
						     dst_capacity, NULL, 0);

	/* Decode the unprocessed tail against the already produced prefix. */
	ret = LZ4_decompress_safe_usingDict((const char *)ip, (char *)op,
					    (int)(iend - ip), (int)(oend - op),
					    dst, (int)(op - (uint8_t *)dst));
	if (ret < 0)
		return ret;
	return (int)(op - (uint8_t *)dst) + ret;
}
