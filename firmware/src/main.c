/*
 * Wireless EMG patch rev 1 firmware.
 *
 * main() owns the state machine and the safety rules:
 *   - never measure while USB power is attached;
 *   - stop measuring when the cell falls to 3.3 V;
 *   - stop when the phone disconnects.
 * Sampling, processing and radio traffic run in src/pipeline.c.
 */
#include <zephyr/kernel.h>
#include <zephyr/device.h>
#include <zephyr/drivers/watchdog.h>
#include <zephyr/logging/log.h>
#include <zephyr/bluetooth/services/bas.h>
#ifdef CONFIG_BOOTLOADER_MCUBOOT
#include <zephyr/dfu/mcuboot.h>
#endif

#include "ads1292.h"
#include "ble.h"
#include "pipeline.h"
#include "power.h"
#include "proto.h"
#include "tsync.h"

LOG_MODULE_REGISTER(main, LOG_LEVEL_INF);

#define TICK_MS        100
#define BATT_PERIOD_MS 5000
#define LOW_BATT_COUNT 3 /* consecutive low readings before stopping */

static uint8_t state = EMG_STATE_IDLE;
static uint8_t result = EMG_RES_OK;
static int batt_mv;
static int low_count;
static bool sensors_ok;

static const struct device *const wdt = DEVICE_DT_GET_OR_NULL(DT_ALIAS(watchdog0));
static int wdt_channel = -1;

static void watchdog_start(void)
{
	const struct wdt_timeout_cfg cfg = {
		.window.max = 8000,
		.flags = WDT_FLAG_RESET_SOC,
	};

	if (wdt == NULL || !device_is_ready(wdt)) {
		return;
	}
	wdt_channel = wdt_install_timeout(wdt, &cfg);
	if (wdt_channel >= 0 && wdt_setup(wdt, WDT_OPT_PAUSE_HALTED_BY_DBG) != 0) {
		wdt_channel = -1;
	}
}

static bool measuring(void)
{
	return state == EMG_STATE_NORMAL || state == EMG_STATE_TRAINING;
}

static void stop_measuring(uint8_t new_state)
{
	if (pipeline_running()) {
		pipeline_stop();
		LOG_INF("measurement stopped");
	}
	state = new_state;
}

static void handle_cmd(const struct ble_cmd *cmd)
{
	switch (cmd->op) {
	case EMG_OP_START:
		if (state == EMG_STATE_CHARGING || state == EMG_STATE_LOW_BATT) {
			result = EMG_RES_REFUSED;
		} else if (!sensors_ok) {
			result = EMG_RES_ADS_FAIL;
			state = EMG_STATE_FAULT;
		} else {
			result = (uint8_t)pipeline_start((enum emg_mode)cmd->arg);
			if (result == EMG_RES_OK) {
				state = cmd->arg == EMG_MODE_TRAINING ? EMG_STATE_TRAINING
								      : EMG_STATE_NORMAL;
			} else if (result == EMG_RES_ADS_FAIL || result == EMG_RES_IMU_FAIL) {
				state = EMG_STATE_FAULT;
			}
		}
		break;
	case EMG_OP_STOP:
		if (measuring() || state == EMG_STATE_FAULT) {
			stop_measuring(EMG_STATE_IDLE);
		}
		result = EMG_RES_OK;
		break;
	case BLE_OP_DISCONNECTED:
		if (measuring() || state == EMG_STATE_FAULT) {
			stop_measuring(EMG_STATE_IDLE);
		}
		break;
	case EMG_OP_SET_NOTCH:
		pipeline_set_notch(cmd->arg != 0);
		result = EMG_RES_OK;
		break;
	case EMG_OP_SET_LOWER_FIRST:
		pipeline_set_lower_first(cmd->arg != 0);
		result = EMG_RES_OK;
		break;
	case EMG_OP_SET_BEGIN:
		if (measuring()) {
			pipeline_set_begin();
			result = EMG_RES_OK;
		} else {
			result = EMG_RES_REFUSED;
		}
		break;
	case EMG_OP_SET_END:
		pipeline_set_end();
		result = EMG_RES_OK;
		break;
	case EMG_OP_MODEL_COMMIT: {
		size_t len;
		const uint8_t *blob = ble_model_blob(&len);

		result = (uint8_t)pipeline_model_load(blob, len);
		break;
	}
	default:
		result = EMG_RES_BAD_ARG;
		break;
	}
}

static void check_power(void)
{
	bool vbus = power_vbus_present();
	int mv = power_batt_mv();

	if (mv > 0) {
		batt_mv = mv;
		(void)bt_bas_set_battery_level(power_batt_percent(mv));
	}

	if (vbus) {
		if (state != EMG_STATE_CHARGING) {
			LOG_INF("USB power attached: measuring is off");
			stop_measuring(EMG_STATE_CHARGING);
		}
		low_count = 0;
		return;
	}
	if (state == EMG_STATE_CHARGING) {
		state = EMG_STATE_IDLE;
	}

	if (mv > 0 && mv < POWER_CUTOFF_MV) {
		if (++low_count >= LOW_BATT_COUNT && state != EMG_STATE_LOW_BATT) {
			LOG_WRN("cell at %d mV: measuring is off until it is charged", mv);
			stop_measuring(EMG_STATE_LOW_BATT);
		}
	} else {
		low_count = 0;
		if (state == EMG_STATE_LOW_BATT && mv >= POWER_RESUME_MV) {
			state = EMG_STATE_IDLE;
		}
	}
}

static void publish_status(void)
{
	struct pipeline_info info;
	struct emg_status st = {0};

	pipeline_get_info(&info);
	st.state = state;
	st.result = result;
	st.flags = (info.leadoff & ADS1292_LEADOFF_P ? EMG_FLAG_LEADOFF_P : 0) |
		   (info.leadoff & ADS1292_LEADOFF_N ? EMG_FLAG_LEADOFF_N : 0) |
		   (info.notch ? EMG_FLAG_NOTCH : 0) | (info.in_set ? EMG_FLAG_IN_SET : 0) |
		   (power_vbus_present() ? EMG_FLAG_VBUS : 0) |
		   (tsync_on_crystal() ? EMG_FLAG_HFXO : 0);
	st.batt_mv = (uint16_t)batt_mv;
	st.model_version = info.model_version;
	st.emg_bad_frames = info.emg_bad_frames;
	st.emg_overruns = info.emg_overruns;
	st.imu_overruns = info.imu_overruns;
	st.tx_dropped = info.tx_dropped;
	st.t_us = measuring() ? tsync_now() : 0;
	ble_status_set(&st);
}

/* LED: one flash every 3 s while waiting for a phone, every 2 s connected, every second
 * while measuring, five a second on a fault. Dark while charging (the amber charger LED
 * shows that) and on a low cell.
 */
static void led_tick(uint32_t tick)
{
	uint32_t period;

	switch (state) {
	case EMG_STATE_CHARGING:
	case EMG_STATE_LOW_BATT:
		return;
	case EMG_STATE_FAULT:
		period = 2;
		break;
	case EMG_STATE_NORMAL:
	case EMG_STATE_TRAINING:
		period = 10;
		break;
	default:
		period = ble_connected() ? 20 : 30;
		break;
	}
	if (tick % period == 0) {
		power_led_flash();
	}
}

int main(void)
{
	uint32_t tick = 0;
	struct ble_cmd cmd;

	LOG_INF("EMG patch firmware, protocol %d", EMG_PROTO_VERSION);

	if (power_init() != 0) {
		LOG_ERR("power setup failed");
	}
	watchdog_start();

	sensors_ok = (pipeline_init() == 0);
	if (!sensors_ok) {
		state = EMG_STATE_FAULT;
	}

	if (ble_init() == 0) {
#ifdef CONFIG_BOOTLOADER_MCUBOOT
		/* Bluetooth is up, so this image can be updated again: keep it. An image that
		 * cannot get this far is rolled back by MCUboot at the next reset.
		 */
		if (!boot_is_img_confirmed()) {
			(void)boot_write_img_confirmed();
		}
#endif
	} else {
		state = EMG_STATE_FAULT;
	}

	check_power();

	for (;;) {
		if (k_msgq_get(&ble_cmd_q, &cmd, K_MSEC(TICK_MS)) == 0) {
			handle_cmd(&cmd);
			publish_status();
			continue;
		}
		tick++;
		if (wdt_channel >= 0) {
			(void)wdt_feed(wdt, wdt_channel);
		}
		/* The charger check runs every tick so a cable stops a measurement at once. */
		if (measuring() && power_vbus_present()) {
			check_power();
		}
		if (tick % (BATT_PERIOD_MS / TICK_MS) == 0) {
			check_power();
		}
		if (tick % (1000 / TICK_MS) == 0) {
			publish_status();
		}
		led_tick(tick);
	}
	return 0;
}
