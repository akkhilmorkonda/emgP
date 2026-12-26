#include "power.h"

#include <zephyr/kernel.h>
#include <zephyr/devicetree.h>
#include <zephyr/drivers/adc.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/logging/log.h>

LOG_MODULE_REGISTER(power, LOG_LEVEL_INF);

#define ZU DT_PATH(zephyr_user)

static const struct adc_dt_spec batt_adc = ADC_DT_SPEC_GET(ZU);
static const struct gpio_dt_spec vbus_gpio = GPIO_DT_SPEC_GET(ZU, vbus_det_gpios);
static const struct gpio_dt_spec led = GPIO_DT_SPEC_GET(DT_ALIAS(led0), gpios);

#define LED_FLASH_MS 15 /* about 1 mA while lit, so keep flashes short */

static void led_off(struct k_timer *t)
{
	ARG_UNUSED(t);
	gpio_pin_set_dt(&led, 0);
}
static K_TIMER_DEFINE(led_timer, led_off, NULL);

int power_init(void)
{
	int ret;

	if (!adc_is_ready_dt(&batt_adc) || !gpio_is_ready_dt(&led)) {
		return -ENODEV;
	}
	ret = adc_channel_setup_dt(&batt_adc);
	ret |= gpio_pin_configure_dt(&vbus_gpio, GPIO_INPUT);
	ret |= gpio_pin_configure_dt(&led, GPIO_OUTPUT_INACTIVE);
	return ret != 0 ? -EIO : 0;
}

int power_batt_mv(void)
{
	int16_t raw = 0;
	struct adc_sequence seq = {
		.buffer = &raw,
		.buffer_size = sizeof(raw),
	};
	int32_t mv;
	int ret;

	(void)adc_sequence_init_dt(&batt_adc, &seq);
	ret = adc_read_dt(&batt_adc, &seq);
	if (ret != 0) {
		return ret;
	}
	mv = raw;
	ret = adc_raw_to_millivolts_dt(&batt_adc, &mv);
	if (ret != 0) {
		return ret;
	}
	return mv * 2; /* R5/R6 halve the cell voltage */
}

uint8_t power_batt_percent(int mv)
{
	/* Rough single-cell LiPo curve under light load. */
	static const struct {
		uint16_t mv;
		uint8_t pct;
	} curve[] = {
		{4150, 100}, {4000, 85}, {3850, 65}, {3750, 45}, {3680, 25}, {3550, 10}, {3300, 0},
	};

	if (mv >= curve[0].mv) {
		return 100;
	}
	for (size_t i = 1; i < ARRAY_SIZE(curve); i++) {
		if (mv >= curve[i].mv) {
			int span = curve[i - 1].mv - curve[i].mv;
			int dp = curve[i - 1].pct - curve[i].pct;

			return (uint8_t)(curve[i].pct + (mv - curve[i].mv) * dp / span);
		}
	}
	return 0;
}

bool power_vbus_present(void)
{
	return gpio_pin_get_dt(&vbus_gpio) > 0;
}

void power_led_flash(void)
{
	gpio_pin_set_dt(&led, 1);
	k_timer_start(&led_timer, K_MSEC(LED_FLASH_MS), K_NO_WAIT);
}
