// SPDX-License-Identifier: GPL-2.0
/*
 * Clean-room MT6897 fpsgo.ko leaf plugin wiring into native mtk_fpsgo.ko.
 * Safe pass-through telemetry hooks (zero exports, zero closed-source deps).
 */

#include <linux/atomic.h>
#include <linux/kernel.h>
#include <linux/module.h>

extern int (*fpsgo_rl_create_render_in_list_fp)(int pid, unsigned long long bufID);
extern void (*fpsgo_rl_delete_render_info_fp)(int pid, unsigned long long bufID);
extern void (*fpsgo_set_last_quota_fp)(int pid, unsigned long long bufId,
				       int last_origin_quota);
extern void (*fpsgo_set_last_quota_fps_ori_fp)(int pid, unsigned long long bufId,
					       unsigned int target_fps_ori);
extern void (*fpsgo_set_last_target_t_fp)(int pid, unsigned long long bufId,
					  unsigned long long last_target_t);

static atomic64_t g_render_creates = ATOMIC64_INIT(0);
static atomic64_t g_render_deletes = ATOMIC64_INIT(0);
static atomic64_t g_quota_updates = ATOMIC64_INIT(0);

static int aphelion_rl_create(int pid, unsigned long long bufID)
{
	(void)pid;
	(void)bufID;
	atomic64_inc(&g_render_creates);
	return 0;
}

static void aphelion_rl_delete(int pid, unsigned long long bufID)
{
	(void)pid;
	(void)bufID;
	atomic64_inc(&g_render_deletes);
}

static void aphelion_set_last_quota(int pid, unsigned long long bufId,
				    int last_origin_quota)
{
	(void)pid;
	(void)bufId;
	(void)last_origin_quota;
	atomic64_inc(&g_quota_updates);
}

static void aphelion_set_last_quota_fps_ori(int pid, unsigned long long bufId,
					    unsigned int target_fps_ori)
{
	(void)pid;
	(void)bufId;
	(void)target_fps_ori;
}

static void aphelion_set_last_target_t(int pid, unsigned long long bufId,
				       unsigned long long last_target_t)
{
	(void)pid;
	(void)bufId;
	(void)last_target_t;
}

static int __init fpsgo_leaf_init(void)
{
	fpsgo_rl_create_render_in_list_fp = aphelion_rl_create;
	fpsgo_rl_delete_render_info_fp = aphelion_rl_delete;
	fpsgo_set_last_quota_fp = aphelion_set_last_quota;
	fpsgo_set_last_quota_fps_ori_fp = aphelion_set_last_quota_fps_ori;
	fpsgo_set_last_target_t_fp = aphelion_set_last_target_t;
	pr_info("fpsgo: clean-room leaf wrapper attached to mtk_fpsgo\n");
	return 0;
}

static void __exit fpsgo_leaf_exit(void)
{
	fpsgo_rl_create_render_in_list_fp = NULL;
	fpsgo_rl_delete_render_info_fp = NULL;
	fpsgo_set_last_quota_fp = NULL;
	fpsgo_set_last_quota_fps_ori_fp = NULL;
	fpsgo_set_last_target_t_fp = NULL;
}

module_init(fpsgo_leaf_init);
module_exit(fpsgo_leaf_exit);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("Aphelion");
MODULE_DESCRIPTION("MT6897 clean-room fpsgo leaf wrapper");
