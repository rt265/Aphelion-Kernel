# SPDX-License-Identifier: GPL-2.0-only
ccflags-y += -O3

obj-$(CONFIG_LZ4_COMPRESS) += lz4_compress.o
lz4_compress-y := lz4_compress_kernel.o
obj-$(CONFIG_LZ4HC_COMPRESS) += lz4hc_compress.o
lz4hc_compress-y := lz4hc_compress_kernel.o
obj-$(CONFIG_LZ4_DECOMPRESS) += lz4_decompress.o
lz4_decompress-y := lz4_decompress_kernel.o
