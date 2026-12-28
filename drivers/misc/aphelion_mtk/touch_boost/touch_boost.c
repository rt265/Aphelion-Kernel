// SPDX-License-Identifier: GPL-2.0
/*
 * Copyright (c) 2022 MediaTek Inc.
 */

#define pr_fmt(fmt) "[touch_boost]"fmt

#include <linux/proc_fs.h>
#include <linux/seq_file.h>
#include <linux/string.h>
#include <linux/notifier.h>
#include <linux/slab.h>
#include <linux/kthread.h>
#include <linux/input.h>
#include <linux/cpumask.h>
#include <linux/module.h>
#include <linux/moduleparam.h>
#include <linux/kobject.h>
#include <linux/device.h>
#include <linux/miscdevice.h>
#include <linux/preempt.h>
#include <linux/trace_events.h>
#include <linux/kernel.h>
#include <linux/cpufreq.h>
#include <linux/pm_qos.h>
#include <linux/sort.h>
#include <linux/delay.h>
#include "perf_ioctl.h"
#include "touch_boost.h"

#ifndef CREATE_TRACE_POINTS
#define CREATE_TRACE_POINTS
#endif
#include "touch_boost_trace_event.h"

#define PROC_FOPS_RW(name) \
static const struct proc_ops perfmgr_ ## name ## _proc_fops = { \
	.proc_read	= perfmgr_ ## name ## _proc_show, \
	.proc_write	= perfmgr_ ## name ## _proc_write,\
	.proc_open	= perfmgr_proc_open, \
}

#define PROC_FOPS_RO(name) \
static const struct proc_ops perfmgr_ ## name ## _proc_fops = { \
	.proc_read	= perfmgr_ ## name ## _proc_show, \
	.proc_open	= perfmgr_proc_open, \
}

#define PROC_ENTRY(name) {__stringify(name), &perfmgr_ ## name ## _proc_fops}

#define show_debug(fmt, x...) \
	do { \
		if (debug_enable) \
			pr_debug(fmt, ##x); \
	} while (0)

static void notify_touch_up_timeout(struct work_struct *work);
static DECLARE_WORK(mt_touch_timeout_work, notify_touch_up_timeout);
static struct workqueue_struct *wq;
static struct boost ktchboost;
static int policy_num;
static int *opp_count;
static unsigned int **opp_table;
static DEFINE_MUTEX(cpu_ctrl_lock);
static struct _cpufreq freq_to_set[CLUSTER_MAX];
struct freq_qos_request *freq_min_request;
struct freq_qos_request *freq_max_request;
static int enable = 1;
static int boost_ta = 1;
static int boost_fg = 1;
static int idleprefer_ta = 1;
static int idleprefer_fg = 1;
static int boost_opp_cluster[CLUSTER_MAX];
static int deboost_when_render = 1;
static int boost_up;
static int boost_down = 1;
static int force_stop_boost;
static long long active_time = TOUCH_FSTB_ACTIVE_MS;
static long long boost_duration = TOUCH_TIMEOUT_MS;
static struct hrtimer hrt1;
static int my_tid = -1;
#define MAX_PENDING_CMDS 32
#define MIN_BOOST_DURATION_MS 10
#define MAX_BOOST_DURATION_MS 5000
#define MAX_ACTIVE_TIME_MS 5000

static int touch_boost_on;
static unsigned int last_boost_freq[CLUSTER_MAX];
static int pending_cmd_count;
static struct kmem_cache *touch_boost_cache;
static int isFpsgoBoosting;
static int fpsgo_callback_registered;
static DEFINE_MUTEX(fpsgo_boost_lock);

static void _cpu_ctrl_systrace(int val, const char *fmt, ...)
{
	char log[256];
	va_list args;
	int len;
	char buf[256];

	memset(log, ' ', sizeof(log));
	va_start(args, fmt);
	len = vsnprintf(log, sizeof(log), fmt, args);
	va_end(args);

	if (unlikely(len < 0))
		return;
	else if (unlikely(len >= sizeof(log)))
		log[sizeof(log) - 1] = '\0';

	len = snprintf(buf, sizeof(buf), "C|%d|%s|%d\n", my_tid, log, val);
	if (unlikely(len < 0))
		return;
	else if (unlikely(len >= sizeof(buf)))
		buf[sizeof(buf) - 1] = '\0';

	trace_touch_boost(buf);
}

struct k_list {
	struct list_head queue_list;
	int _cmd;
	int _enable;
	int _boost_duration;
	int _active_time;
	int _deboost_when_render;
	int _idleprefer_ta;
	int _idleprefer_fg;
	int _util_ta;
	int _util_fg;
	int _cpufreq_c0;
	int _cpufreq_c1;
	int _cpufreq_c2;
	int _boost_up;
	int _boost_down;
};

static LIST_HEAD(head);
static int condition_get_cmd;
static DEFINE_MUTEX(tch2pwr_lock);
static DECLARE_WAIT_QUEUE_HEAD(pwr_queue);

void send_boost_cmd(int enable)
{
	struct k_list *node;
	bool reused = false;

	if (!touch_boost_cache)
		return;

	mutex_lock(&tch2pwr_lock);

	if (pending_cmd_count >= MAX_PENDING_CMDS && !list_empty(&head)) {
		/* Recycle oldest unread command to prevent unbounded slab leak */
		node = list_first_entry(&head, struct k_list, queue_list);
		reused = true;
	} else {
		node = kmem_cache_alloc(touch_boost_cache, GFP_KERNEL);
		if (node == NULL)
			goto out;
	}

	node->_cmd = TOUCH_BOOST_CPU;
	node->_enable = enable;
	node->_active_time = active_time;
	node->_deboost_when_render = deboost_when_render;
	node->_boost_duration = boost_duration;
	node->_idleprefer_ta = idleprefer_ta;
	node->_idleprefer_fg = idleprefer_fg;
	node->_util_ta = boost_ta;
	node->_util_fg = boost_fg;
	node->_cpufreq_c0 = freq_to_set[0].min;
	node->_cpufreq_c1 = freq_to_set[1].min;
	node->_cpufreq_c2 = freq_to_set[2].min;
	node->_boost_up = boost_up;
	node->_boost_down = boost_down;

	if (reused) {
		list_move_tail(&node->queue_list, &head);
	} else {
		list_add_tail(&node->queue_list, &head);
		pending_cmd_count++;
	}
	condition_get_cmd = 1;

out:
	mutex_unlock(&tch2pwr_lock);
	wake_up_interruptible(&pwr_queue);
}

void touch_boost_get_cmd(int *cmd, int *enable,
	int *deboost_when_render, int *active_time, int *boost_duration,
	int *idleprefer_ta, int *idleprefer_fg, int *util_ta, int *util_fg,
	int *cpufreq_c0, int *cpufreq_c1, int *cpufreq_c2, int *boost_up, int *boost_down)
{
	struct k_list *node;

	if (wait_event_interruptible(pwr_queue, condition_get_cmd)) {
		*cmd = TOUCH_BOOST_UNKNOWN;
		return;
	}

	mutex_lock(&tch2pwr_lock);

	if (!list_empty(&head)) {
		node = list_first_entry(&head, struct k_list, queue_list);

		*cmd = node->_cmd;
		*enable = node->_enable;
		*active_time = node->_active_time;
		*boost_duration = node->_boost_duration;
		*deboost_when_render = node->_deboost_when_render;
		*idleprefer_ta = node->_idleprefer_ta;
		*idleprefer_fg = node->_idleprefer_fg;
		*util_ta = node->_util_ta;
		*util_fg = node->_util_fg;
		*cpufreq_c0 = node->_cpufreq_c0;
		*cpufreq_c1 = node->_cpufreq_c1;
		*cpufreq_c2 = node->_cpufreq_c2;
		*boost_up = node->_boost_up;
		*boost_down = node->_boost_down;

		list_del(&node->queue_list);
		if (pending_cmd_count > 0)
			pending_cmd_count--;
		kmem_cache_free(touch_boost_cache, node);
	}

	if (list_empty(&head))
		condition_get_cmd = 0;

	mutex_unlock(&tch2pwr_lock);
}

int _update_userlimit_cpufreq_min(int cid, int value)
{
	if (!freq_min_request || cid < 0 || cid >= policy_num)
		return -EINVAL;
	_cpu_ctrl_systrace(value, "tchbst_freq_c%d", cid);
	return freq_qos_update_request(&(freq_min_request[cid]), value);
}

static void notify_touch_up_timeout(struct work_struct *work)
{
	int i = 0;

	mutex_lock(&cpu_ctrl_lock);
	for (i = 0; i < policy_num && i < CLUSTER_MAX; i++) {
		if (last_boost_freq[i]) {
			_update_userlimit_cpufreq_min(i, 0);
			last_boost_freq[i] = 0;
		}
	}
	WRITE_ONCE(touch_boost_on, 0);
	mutex_unlock(&cpu_ctrl_lock);

	send_boost_cmd(0);
}

void enable_touch_boost_timer(void)
{
	long long dur_ms = clamp_t(long long, boost_duration,
				   MIN_BOOST_DURATION_MS,
				   MAX_BOOST_DURATION_MS);

	hrtimer_start(&hrt1, ms_to_ktime(dur_ms), HRTIMER_MODE_REL);
}

void disable_touch_boost_timer(void)
{
	hrtimer_cancel(&hrt1);
}

enum hrtimer_restart mt_touch_timeout(struct hrtimer *timer)
{
	if (wq)
		queue_work(wq, &mt_touch_timeout_work);

	return HRTIMER_NORESTART;
}

void _force_stop_touch_boost(void)
{
	int i = 0;

	disable_touch_boost_timer();
	mutex_lock(&cpu_ctrl_lock);
	for (i = 0; i < policy_num && i < CLUSTER_MAX; i++) {
		if (last_boost_freq[i]) {
			_update_userlimit_cpufreq_min(i, 0);
			last_boost_freq[i] = 0;
		}
	}
	WRITE_ONCE(touch_boost_on, 0);
	force_stop_boost = 0;
	mutex_unlock(&cpu_ctrl_lock);

	send_boost_cmd(0);
}

void notify_fpsgo_is_boost(int is_boosting)
{
	mutex_lock(&fpsgo_boost_lock);
	isFpsgoBoosting = is_boosting;
	_cpu_ctrl_systrace(isFpsgoBoosting, "fpsgo_boosting");
	mutex_unlock(&fpsgo_boost_lock);

	if (deboost_when_render == DEBOOST_WEHN_FPSGO_BOOST && isFpsgoBoosting)
		_force_stop_touch_boost();
}

int get_fpsgo_status(void)
{
	int is_boosting = 0;

	mutex_lock(&fpsgo_boost_lock);
	if (fpsgo_callback_registered == 0 && register_get_fpsgo_is_boosting_fp) {
		register_get_fpsgo_is_boosting_fp(&notify_fpsgo_is_boost);
		fpsgo_callback_registered = 1;
	}
	is_boosting = isFpsgoBoosting;
	mutex_unlock(&fpsgo_boost_lock);

	return is_boosting;
}


void touch_boost(void)
{
	int i = 0, isact = 0;
	int fpsgo_boosting = 0;
	unsigned int target_freq;

	if (!enable)
		return;

	switch (deboost_when_render) {
	case DEBOOST_WEHN_RENDERING:
		if (fpsgo_get_fstb_active_fp)
			isact = fpsgo_get_fstb_active_fp(active_time * 1000);

		_cpu_ctrl_systrace(isact, "is_fstb_active");

		if (isact)
			return;

		break;

	case DEBOOST_WEHN_FPSGO_BOOST:
		fpsgo_boosting = get_fpsgo_status();

		if (fpsgo_boosting)
			return;

		break;

	default:
		break;
	}

	/* hrtimer_start() re-arms directly without cancel+reinsert overhead */
	enable_touch_boost_timer();

	mutex_lock(&cpu_ctrl_lock);
	for (i = 0; i < policy_num && i < CLUSTER_MAX; i++) {
		if (boost_opp_cluster[i] >= 0 && opp_table && opp_count &&
		    opp_table[i] && boost_opp_cluster[i] < opp_count[i]) {
			target_freq = opp_table[i][boost_opp_cluster[i]];
			freq_to_set[i].min = target_freq;
			if (!READ_ONCE(touch_boost_on) || last_boost_freq[i] != target_freq) {
				_update_userlimit_cpufreq_min(i, target_freq);
				last_boost_freq[i] = target_freq;
			}
		}
	}
	WRITE_ONCE(touch_boost_on, 1);
	mutex_unlock(&cpu_ctrl_lock);

	send_boost_cmd(1);
}

static int ktchboost_thread(void *ptr)
{
	int event;

	my_tid = current->pid;

	while (!kthread_should_stop()) {
		int wret = wait_event_interruptible(ktchboost.wq,
			atomic_read(&ktchboost.event) || kthread_should_stop());
		if (kthread_should_stop())
			break;
		if (wret || !atomic_read(&ktchboost.event))
			continue;

		atomic_dec(&ktchboost.event);
		event = ktchboost.touch_event;
		_cpu_ctrl_systrace(event, "touch_event");
		touch_boost();
	}
	return 0;
}

static int ktchboost_interrupt_thread(void *ptr)
{
	while (!kthread_should_stop()) {
		if(fpsgo_wait_fstb_active_fp && deboost_when_render == DEBOOST_WEHN_RENDERING)
			fpsgo_wait_fstb_active_fp();
		else
			msleep(60000);

		_cpu_ctrl_systrace(1, "fpsgo_wait_fstb_active");
		if (touch_boost_on == 1)
			_force_stop_touch_boost();

		_cpu_ctrl_systrace(0, "fpsgo_wait_fstb_active");
	}
	return 0;
}

static ssize_t perfmgr_boost_down_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	boost_down = value;

	return cnt;
}

static ssize_t perfmgr_boost_down_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", boost_down);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_boost_up_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	boost_up = value;

	return cnt;
}

static ssize_t perfmgr_boost_up_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", boost_up);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_deboost_when_render_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	deboost_when_render = value;

	return cnt;
}

static ssize_t perfmgr_deboost_when_render_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", deboost_when_render);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_boost_fg_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	boost_fg = value;

	return cnt;
}

static ssize_t perfmgr_boost_fg_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", boost_fg);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_idleprefer_ta_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	idleprefer_ta = value;

	return cnt;
}

static ssize_t perfmgr_idleprefer_ta_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", idleprefer_ta);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_idleprefer_fg_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	idleprefer_fg = value;

	return cnt;
}

static ssize_t perfmgr_idleprefer_fg_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", idleprefer_fg);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_force_stop_boost_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	force_stop_boost = value;
	_cpu_ctrl_systrace(1, "touch_boost_force_stop");
	if (force_stop_boost == 1)
		_force_stop_touch_boost();
	_cpu_ctrl_systrace(0, "touch_boost_force_stop");

	return cnt;
}

static ssize_t perfmgr_force_stop_boost_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", force_stop_boost);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_boost_opp_cluster_0_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	if (policy_num >= 1 && opp_count && opp_count[0] > 0) {
		mutex_lock(&cpu_ctrl_lock);
		if (value >= 0 && value < opp_count[0])
			boost_opp_cluster[0] = value;
		else
			boost_opp_cluster[0] = opp_count[0] - 1;
		mutex_unlock(&cpu_ctrl_lock);
	}

	return cnt;
}

static ssize_t perfmgr_boost_opp_cluster_0_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", boost_opp_cluster[0]);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_boost_opp_cluster_1_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	if (policy_num >= 2 && opp_count && opp_count[1] > 0) {
		mutex_lock(&cpu_ctrl_lock);
		if (value >= 0 && value < opp_count[1])
			boost_opp_cluster[1] = value;
		else
			boost_opp_cluster[1] = opp_count[1] - 1;
		mutex_unlock(&cpu_ctrl_lock);
	}

	return cnt;
}

static ssize_t perfmgr_boost_opp_cluster_1_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", boost_opp_cluster[1]);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_boost_opp_cluster_2_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	if (policy_num >= 3 && opp_count && opp_count[2] > 0) {
		mutex_lock(&cpu_ctrl_lock);
		if (value >= 0 && value < opp_count[2])
			boost_opp_cluster[2] = value;
		else
			boost_opp_cluster[2] = opp_count[2] - 1;
		mutex_unlock(&cpu_ctrl_lock);
	}

	return cnt;
}

static ssize_t perfmgr_boost_opp_cluster_2_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", boost_opp_cluster[2]);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_active_time_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	active_time = clamp_t(int, value, 0, MAX_ACTIVE_TIME_MS);

	return cnt;
}

static ssize_t perfmgr_active_time_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%lld\n", active_time);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_boost_ta_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	boost_ta = value;

	return cnt;
}

static ssize_t perfmgr_boost_ta_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", boost_ta);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_boost_duration_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	boost_duration = clamp_t(int, value, MIN_BOOST_DURATION_MS, MAX_BOOST_DURATION_MS);

	return cnt;
}

static ssize_t perfmgr_boost_duration_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%lld\n", boost_duration);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static ssize_t perfmgr_enable_proc_write(struct file *filp,
		const char *ubuf, size_t cnt, loff_t *data)
{
	char buf[64];
	int value;
	int ret;

	if (cnt >= sizeof(buf) || copy_from_user(buf, ubuf, cnt))
		return -EINVAL;

	buf[cnt] = 0;
	ret = kstrtoint(buf, 10, &value);
	if (ret < 0)
		return ret;

	enable = value;

	return cnt;
}

static ssize_t perfmgr_enable_proc_show(struct file *file,
		char __user *ubuf, size_t count, loff_t *ppos)
{
	int n = 0;
	char buffer[64];

	if (*ppos != 0)
		goto out;
	n = scnprintf(buffer, 64, "%d\n", enable);
out:
	if (n < 0)
		return -EINVAL;

	return simple_read_from_buffer(ubuf, count, ppos, buffer, n);
}

static void dbs_input_touch_boost(unsigned int type,
		unsigned int code, int value)
{
	unsigned long flags;

	pr_debug("input cb, type:%d, code:%d, value:%d\n",
				type, code, value);
	spin_lock_irqsave(&ktchboost.touch_lock, flags);
	ktchboost.touch_event = value;
	spin_unlock_irqrestore(&ktchboost.touch_lock, flags);

	atomic_inc(&ktchboost.event);
	wake_up(&ktchboost.wq);
}

static void dbs_input_event(struct input_handle *handle, unsigned int type,
		unsigned int code, int value)
{
	if (!enable)
		return;

	if (!((type == EV_KEY) && (code == BTN_TOUCH)))
		return;

	if (((value == TOUCH_DOWN) && (boost_down)) ||
		((value == TOUCH_UP) && (boost_up)))
		dbs_input_touch_boost(type, code, value);

}

static int dbs_input_connect(struct input_handler *handler,
		struct input_dev *dev,
		const struct input_device_id *id)
{
	struct input_handle *handle;
	int error;

	handle = kzalloc(sizeof(struct input_handle), GFP_KERNEL);

	if (!handle)
		return -ENOMEM;

	handle->dev = dev;
	handle->handler = handler;
	handle->name = "perfmgr";

	error = input_register_handle(handle);

	if (error)
		goto err2;

	error = input_open_device(handle);

	if (error)
		goto err1;

	return 0;
err1:
	input_unregister_handle(handle);
err2:
	kfree(handle);
	return error;
}

static void dbs_input_disconnect(struct input_handle *handle)
{
	input_close_device(handle);
	input_unregister_handle(handle);
	kfree(handle);
}

static const struct input_device_id dbs_ids[] = {
	{
		.flags = INPUT_DEVICE_ID_MATCH_EVBIT |
			 INPUT_DEVICE_ID_MATCH_KEYBIT,
		.evbit = { BIT_MASK(EV_KEY) },
		.keybit = { [BIT_WORD(BTN_TOUCH)] = BIT_MASK(BTN_TOUCH) },
	},
	{},
};

static struct input_handler dbs_input_handler = {
	.event = dbs_input_event,
	.connect = dbs_input_connect,
	.disconnect = dbs_input_disconnect,
	.name = "cpufreq_ond",
	.id_table = dbs_ids,
};

char *perfmgr_copy_from_user_for_proc(const char __user *buffer, size_t count)
{
	char *buf = (char *)__get_free_page(GFP_USER);

	if (!buf)
		return NULL;

	if (count >= PAGE_SIZE)
		goto out;

	if (copy_from_user(buf, buffer, count))
		goto out;

	buf[count] = '\0';

	return buf;

out:
	free_page((unsigned long)buf);

	return NULL;
}

int cmp_uint(const void *a, const void *b)
{
	unsigned int x = *(const unsigned int *)a;
	unsigned int y = *(const unsigned int *)b;

	return (y > x) - (y < x);
}

static void free_opp_info(int *counts, unsigned int **tables, int num)
{
	int i;

	if (tables) {
		for (i = 0; i < num; i++)
			kfree(tables[i]);
	}
	kfree(tables);
	kfree(counts);
}

static int cpu_policy_init(void)
{
	int cpu;
	int num = 0, count, ret;
	struct cpufreq_policy *policy;
	struct cpufreq_frequency_table *pos;

	for_each_possible_cpu(cpu) {
		policy = cpufreq_cpu_get(cpu);

		if (policy) {
			pr_info("%s, policy[%d]: first:%d, min:%d, max:%d",
				__func__, num, cpu, policy->min, policy->max);

			num++;
			cpu = cpumask_last(policy->related_cpus);
			cpufreq_cpu_put(policy);
		}
	}

	policy_num = num;
	if (!policy_num || policy_num > CLUSTER_MAX)
		return -ENODEV;

	opp_count = kcalloc(policy_num, sizeof(int), GFP_KERNEL);
	opp_table = kcalloc(policy_num, sizeof(unsigned int *), GFP_KERNEL);
	if (!opp_count || !opp_table) {
		ret = -ENOMEM;
		goto err_free;
	}

	num = 0;
	for_each_possible_cpu(cpu) {
		if (num >= policy_num)
			break;

		policy = cpufreq_cpu_get(cpu);

		if (!policy)
			continue;

		/* calc opp count */
		count = 0;
		if (policy->freq_table) {
			cpufreq_for_each_valid_entry(pos, policy->freq_table)
				count++;
		}
		if (!count) {
			cpufreq_cpu_put(policy);
			ret = -ENODEV;
			goto err_free;
		}
		opp_count[num] = count;
		opp_table[num] = kcalloc(count, sizeof(unsigned int), GFP_KERNEL);
		if (!opp_table[num]) {
			cpufreq_cpu_put(policy);
			ret = -ENOMEM;
			goto err_free;
		}
		count = 0;
		cpufreq_for_each_valid_entry(pos, policy->freq_table) {
			opp_table[num][count] = pos->frequency;
			count++;
		}

		sort(opp_table[num], opp_count[num], sizeof(unsigned int), cmp_uint, NULL);

		num++;
		cpu = cpumask_last(policy->related_cpus);
		cpufreq_cpu_put(policy);
	}
	if (num == policy_num)
		return 0;

	ret = -ENODEV;
err_free:
	free_opp_info(opp_count, opp_table, policy_num);
	return ret;
}

static int perfmgr_proc_open(struct inode *inode, struct file *file)
{
	file->private_data = inode->i_private;

	return 0;
}


PROC_FOPS_RW(enable);
PROC_FOPS_RW(boost_duration);
PROC_FOPS_RW(boost_ta);
PROC_FOPS_RW(boost_fg);
PROC_FOPS_RW(idleprefer_ta);
PROC_FOPS_RW(idleprefer_fg);
PROC_FOPS_RW(active_time);
PROC_FOPS_RW(boost_opp_cluster_0);
PROC_FOPS_RW(boost_opp_cluster_1);
PROC_FOPS_RW(boost_opp_cluster_2);
PROC_FOPS_RW(force_stop_boost);
PROC_FOPS_RW(deboost_when_render);
PROC_FOPS_RW(boost_up);
PROC_FOPS_RW(boost_down);


static int __init touch_boost_init(void)
{
	int num = 0, cpu, i, ret;
	struct proc_dir_entry *touch_boost_dir;
	struct cpufreq_policy *policy;
	struct pentry {
		const char *name;
		const struct proc_ops *fops;
	};

	const struct pentry entries[] = {
		PROC_ENTRY(enable),
		PROC_ENTRY(boost_duration),
		PROC_ENTRY(boost_ta),
		PROC_ENTRY(boost_fg),
		PROC_ENTRY(idleprefer_ta),
		PROC_ENTRY(idleprefer_fg),
		PROC_ENTRY(active_time),
		PROC_ENTRY(boost_opp_cluster_0),
		PROC_ENTRY(boost_opp_cluster_1),
		PROC_ENTRY(boost_opp_cluster_2),
		PROC_ENTRY(force_stop_boost),
		PROC_ENTRY(deboost_when_render),
		PROC_ENTRY(boost_up),
		PROC_ENTRY(boost_down),
	};

	ret = cpu_policy_init();
	if (ret)
		return ret;

	freq_min_request = kcalloc(policy_num, sizeof(*freq_min_request), GFP_KERNEL);
	freq_max_request = kcalloc(policy_num, sizeof(*freq_max_request), GFP_KERNEL);
	if (!freq_min_request || !freq_max_request) {
		ret = -ENOMEM;
		goto err_free;
	}

	for_each_possible_cpu(cpu) {
		if (num >= policy_num)
			break;
		policy = cpufreq_cpu_get(cpu);
		if (!policy)
			continue;

		freq_to_set[num].max = opp_table[num][0];
		boost_opp_cluster[num] = -1;
		ret = freq_qos_add_request(&policy->constraints,
					   &freq_min_request[num], FREQ_QOS_MIN, 0);
		if (ret >= 0)
			ret = freq_qos_add_request(&policy->constraints,
						   &freq_max_request[num], FREQ_QOS_MAX,
						   opp_table[num][0]);
		cpu = cpumask_last(policy->related_cpus);
		cpufreq_cpu_put(policy);
		if (ret < 0)
			goto err_qos;
		num++;
	}
	if (num != policy_num) {
		ret = -ENODEV;
		goto err_qos;
	}

	wq = alloc_ordered_workqueue("mt_usrtch__work", 0);
	if (!wq) {
		ret = -ENOMEM;
		goto err_qos;
	}

	touch_boost_cache = kmem_cache_create("touch_boost_cache",
					     sizeof(struct k_list), 0, 0, NULL);
	if (!touch_boost_cache) {
		ret = -ENOMEM;
		goto err_wq;
	}

	hrtimer_init(&hrt1, CLOCK_MONOTONIC, HRTIMER_MODE_REL);
	hrt1.function = &mt_touch_timeout;
	spin_lock_init(&ktchboost.touch_lock);
	init_waitqueue_head(&ktchboost.wq);
	atomic_set(&ktchboost.event, 0);

	/* Keep callbacks from starting the threads until init succeeds. */
	ktchboost.thread = kthread_create(ktchboost_thread, &ktchboost, "touch_boost");
	if (IS_ERR(ktchboost.thread)) {
		ret = PTR_ERR(ktchboost.thread);
		goto err_cache;
	}
	ktchboost.thread_interrupt = kthread_create(ktchboost_interrupt_thread,
						    &ktchboost, "touch_boost_interrupt");
	if (IS_ERR(ktchboost.thread_interrupt)) {
		ret = PTR_ERR(ktchboost.thread_interrupt);
		goto err_thread;
	}

	touch_boost_dir = proc_mkdir("touch_boost", NULL);
	if (!touch_boost_dir) {
		ret = -ENOMEM;
		goto err_interrupt;
	}
	for (i = 0; i < ARRAY_SIZE(entries); i++) {
		if (!proc_create(entries[i].name, 0644, touch_boost_dir, entries[i].fops)) {
			ret = -ENOMEM;
			goto err_proc;
		}
	}
	ret = input_register_handler(&dbs_input_handler);
	if (ret)
		goto err_proc;

	fpsgo_callback_registered = 0;
	touch_boost_get_cmd_fp = touch_boost_get_cmd;
	wake_up_process(ktchboost.thread);
	wake_up_process(ktchboost.thread_interrupt);
	return 0;

err_proc:
	proc_remove(touch_boost_dir);
err_interrupt:
	kthread_stop(ktchboost.thread_interrupt);
err_thread:
	kthread_stop(ktchboost.thread);
err_cache:
	kmem_cache_destroy(touch_boost_cache);
err_wq:
	destroy_workqueue(wq);
err_qos:
	for (i = 0; i < policy_num; i++) {
		if (freq_qos_request_active(&freq_max_request[i]))
			freq_qos_remove_request(&freq_max_request[i]);
		if (freq_qos_request_active(&freq_min_request[i]))
			freq_qos_remove_request(&freq_min_request[i]);
	}
err_free:
	kfree(freq_max_request);
	kfree(freq_min_request);
	free_opp_info(opp_count, opp_table, policy_num);
	return ret;
}

static void __exit touch_boost_exit(void)
{
	int i;

	touch_boost_get_cmd_fp = NULL;
	mutex_lock(&fpsgo_boost_lock);
	if (fpsgo_callback_registered && unregister_get_fpsgo_is_boosting_fp) {
		unregister_get_fpsgo_is_boosting_fp(&notify_fpsgo_is_boost);
		fpsgo_callback_registered = 0;
	}
	mutex_unlock(&fpsgo_boost_lock);
	input_unregister_handler(&dbs_input_handler);
	disable_touch_boost_timer();
	if (ktchboost.thread && !IS_ERR(ktchboost.thread)) {
		wake_up_interruptible(&ktchboost.wq);
		kthread_stop(ktchboost.thread);
		ktchboost.thread = NULL;
	}
	if (ktchboost.thread_interrupt && !IS_ERR(ktchboost.thread_interrupt)) {
		kthread_stop(ktchboost.thread_interrupt);
		ktchboost.thread_interrupt = NULL;
	}
	if (wq) {
		cancel_work_sync(&mt_touch_timeout_work);
		destroy_workqueue(wq);
		wq = NULL;
	}
	remove_proc_subtree("touch_boost", NULL);
	for (i = 0; i < policy_num; i++) {
		if (freq_min_request && freq_qos_request_active(&freq_min_request[i]))
			freq_qos_remove_request(&freq_min_request[i]);
		if (freq_max_request && freq_qos_request_active(&freq_max_request[i]))
			freq_qos_remove_request(&freq_max_request[i]);
	}
	kfree(freq_min_request);
	kfree(freq_max_request);
	freq_min_request = NULL;
	freq_max_request = NULL;
	kvfree(opp_count);
	kvfree(opp_table);
	kmem_cache_destroy(touch_boost_cache);
	touch_boost_cache = NULL;
}

module_init(touch_boost_init);
module_exit(touch_boost_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("MediaTek TOUCH_BOOST");
MODULE_AUTHOR("MediaTek Inc.");
