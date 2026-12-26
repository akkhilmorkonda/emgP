#include "tsync.h"

#include <zephyr/kernel.h>
#include <zephyr/drivers/clock_control.h>
#include <zephyr/drivers/clock_control/nrf_clock_control.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/onoff.h>
#include <hal/nrf_timer.h>

LOG_MODULE_REGISTER(tsync, LOG_LEVEL_INF);

#define TS_TIMER NRF_TIMER1

static struct onoff_client hf_cli;
static bool hf_requested;
static bool on_crystal;

void tsync_init(void)
{
	nrf_timer_task_trigger(TS_TIMER, NRF_TIMER_TASK_STOP);
	nrf_timer_mode_set(TS_TIMER, NRF_TIMER_MODE_TIMER);
	nrf_timer_bit_width_set(TS_TIMER, NRF_TIMER_BIT_WIDTH_32);
	nrf_timer_prescaler_set(TS_TIMER, 4); /* 16 MHz / 2^4 = 1 MHz */
	nrf_timer_task_trigger(TS_TIMER, NRF_TIMER_TASK_CLEAR);
}

bool tsync_start(void)
{
	struct onoff_manager *mgr = z_nrf_clock_control_get_onoff(CLOCK_CONTROL_NRF_SUBSYS_HF);
	int res = -ETIMEDOUT;

	on_crystal = false;
	if (mgr != NULL && !hf_requested) {
		sys_notify_init_spinwait(&hf_cli.notify);
		if (onoff_request(mgr, &hf_cli) >= 0) {
			hf_requested = true;
			/* The module's 32 MHz crystal normally starts in well under 2 ms. */
			for (int i = 0; i < 50; i++) {
				if (sys_notify_fetch_result(&hf_cli.notify, &res) == 0) {
					break;
				}
				k_msleep(1);
			}
			on_crystal = (res >= 0);
		}
	}
	if (!on_crystal) {
		LOG_WRN("16 MHz crystal not confirmed (%d): timestamps use the RC oscillator", res);
	}

	nrf_timer_task_trigger(TS_TIMER, NRF_TIMER_TASK_CLEAR);
	nrf_timer_task_trigger(TS_TIMER, NRF_TIMER_TASK_START);
	return on_crystal;
}

void tsync_stop(void)
{
	nrf_timer_task_trigger(TS_TIMER, NRF_TIMER_TASK_STOP);
	if (hf_requested) {
		struct onoff_manager *mgr =
			z_nrf_clock_control_get_onoff(CLOCK_CONTROL_NRF_SUBSYS_HF);

		onoff_cancel_or_release(mgr, &hf_cli);
		hf_requested = false;
	}
	on_crystal = false;
}

uint32_t tsync_now(void)
{
	unsigned int key = irq_lock();

	nrf_timer_task_trigger(TS_TIMER, nrf_timer_capture_task_get(TSYNC_CC_NOW));
	uint32_t t = nrf_timer_cc_get(TS_TIMER, (nrf_timer_cc_channel_t)TSYNC_CC_NOW);

	irq_unlock(key);
	return t;
}

uint32_t tsync_captured(uint8_t cc)
{
	return nrf_timer_cc_get(TS_TIMER, (nrf_timer_cc_channel_t)cc);
}

uint32_t tsync_capture_task_addr(uint8_t cc)
{
	return nrf_timer_task_address_get(TS_TIMER, nrf_timer_capture_task_get(cc));
}

bool tsync_on_crystal(void)
{
	return on_crystal;
}
