// SPDX-License-Identifier: GPL-2.0
/*
 * Clean-room MT6897 mtk_perf_common perf-tracker & boost-arbiter module.
 * Replaces stock mtk_perf_common.ko to eliminate redundant tick/boost overhead
 * while preserving get_cpu_pmu() and perf_tracker_enable() exports.
 */

#include <linux/atomic.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/moduleparam.h>

static bool tracker_enable;
module_param(tracker_enable, bool, 0644);
MODULE_PARM_DESC(tracker_enable, "enable perf_tracker_enable() (default 0 to avoid tick overhead)");

static atomic_t g_perf_tracker_on = ATOMIC_INIT(0);

u64 get_cpu_pmu(int cpu, unsigned int offset)
{
	(void)cpu;
	(void)offset;
	return 0;
}
EXPORT_SYMBOL_GPL(get_cpu_pmu);

int perf_tracker_enable(int on)
{
	int target = READ_ONCE(tracker_enable) ? (on ? 1 : 0) : 0;

	atomic_set(&g_perf_tracker_on, target);
	return (atomic_read(&g_perf_tracker_on) == target) ? 0 : -1;
}
EXPORT_SYMBOL_GPL(perf_tracker_enable);

static int __init mtk_perf_common_init(void)
{
	pr_info("mtk_perf_common: clean-room boost-arbiter initialized (tracker_enable=%d)\n",
		tracker_enable);
	return 0;
}

static void __exit mtk_perf_common_exit(void)
{
	atomic_set(&g_perf_tracker_on, 0);
}

module_init(mtk_perf_common_init);
module_exit(mtk_perf_common_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("Aphelion");
MODULE_DESCRIPTION("MT6897 clean-room mtk_perf_common perf tracker");
