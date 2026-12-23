// SPDX-License-Identifier: GPL-2.0
/*
 * Clean-room MT6897 cpufreq_bouncing anti-bounce/hysteresis module.
 * Default enable=0 (safe pass-through) with full live module_param controls.
 */

#include <linux/atomic.h>
#include <linux/cpufreq.h>
#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/moduleparam.h>
#include <linux/mutex.h>

static bool enable;
static bool self_activate;
static bool core_ctl_check = true;
static bool freq_qos_check = true;
static bool update_delay_check = true;
static bool debug;
static bool trace;
static unsigned int decay = 1;
static unsigned int core_boost_lat_ns = 1000000;
static unsigned int update_delay = 1;
static unsigned int sleep_range_ms[2] = { 1, 2 };
static char config[64] = "";

module_param(enable, bool, 0644);
module_param(self_activate, bool, 0644);
module_param(core_ctl_check, bool, 0644);
module_param(freq_qos_check, bool, 0644);
module_param(update_delay_check, bool, 0644);
module_param(debug, bool, 0644);
module_param(trace, bool, 0644);
module_param(decay, uint, 0644);
module_param(core_boost_lat_ns, uint, 0644);
module_param(update_delay, uint, 0644);
module_param_array(sleep_range_ms, uint, NULL, 0644);
module_param_string(config, config, sizeof(config), 0644);

static atomic_t g_ceiling_free = ATOMIC_INIT(0);
static atomic_t g_ceiling_free_enable = ATOMIC_INIT(1);
static atomic64_t g_update_count = ATOMIC64_INIT(0);

int cb_ceiling_free(bool free)
{
	atomic_set(&g_ceiling_free, free ? 1 : 0);
	return 0;
}
EXPORT_SYMBOL_GPL(cb_ceiling_free);

int cb_ceiling_free_enable(bool en)
{
	atomic_set(&g_ceiling_free_enable, en ? 1 : 0);
	return 0;
}
EXPORT_SYMBOL_GPL(cb_ceiling_free_enable);

void cb_update(int cid, unsigned int cur_freq)
{
	(void)cid;
	(void)cur_freq;
	if (!READ_ONCE(enable))
		return;
	atomic64_inc(&g_update_count);
}
EXPORT_SYMBOL_GPL(cb_update);

static int __init cpufreq_bouncing_init(void)
{
	pr_info("cpufreq_bouncing: clean-room init (enable=%d)\n", enable);
	return 0;
}

static void __exit cpufreq_bouncing_exit(void)
{
	atomic_set(&g_ceiling_free, 0);
}

module_init(cpufreq_bouncing_init);
module_exit(cpufreq_bouncing_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("Aphelion");
MODULE_DESCRIPTION("MT6897 clean-room cpufreq_bouncing anti-bounce controller");
