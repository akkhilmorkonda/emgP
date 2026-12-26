#include "bmi270_fifo.h"
#include "tsync.h"

#include <string.h>
#include <zephyr/devicetree.h>
#include <zephyr/drivers/spi.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/byteorder.h>
#include <hal/nrf_gpio.h>
#include <gpiote_nrfx.h>
#include <nrfx_gpiote.h>
#include <helpers/nrfx_gppi.h>

/* Bosch's start-up configuration image, shipped with Zephyr's own BMI270 driver. */
#include <bmi270_config_file.h>

LOG_MODULE_REGISTER(bmi270, LOG_LEVEL_INF);

#define ZU       DT_PATH(zephyr_user)
#define PIN_INT1 NRF_DT_GPIOS_TO_PSEL(ZU, imu_int1_gpios)
#define PIN_INT2 NRF_DT_GPIOS_TO_PSEL(ZU, imu_int2_gpios)

static const struct spi_dt_spec bus =
	SPI_DT_SPEC_GET(DT_NODELABEL(imu), SPI_WORD_SET(8) | SPI_TRANSFER_MSB);
static nrfx_gpiote_t *const gpiote = &GPIOTE_NRFX_INST_BY_NODE(DT_NODELABEL(gpiote));

/* Registers (BMI270 datasheet rev 1.5) */
#define REG_CHIP_ID         0x00
#define REG_ERR             0x02
#define REG_INT_STATUS_1    0x1D
#define REG_INTERNAL_STATUS 0x21
#define REG_FIFO_LENGTH_0   0x24
#define REG_FIFO_DATA       0x26
#define REG_ACC_CONF        0x40
#define REG_ACC_RANGE       0x41
#define REG_GYR_CONF        0x42
#define REG_GYR_RANGE       0x43
#define REG_FIFO_WTM_0      0x46
#define REG_FIFO_CONFIG_0   0x48
#define REG_FIFO_CONFIG_1   0x49
#define REG_INT1_IO_CTRL    0x53
#define REG_INT2_IO_CTRL    0x54
#define REG_INT_LATCH       0x55
#define REG_INT_MAP_DATA    0x58
#define REG_INIT_CTRL       0x59
#define REG_INIT_ADDR_0     0x5B
#define REG_INIT_DATA       0x5E
#define REG_PWR_CONF        0x7C
#define REG_PWR_CTRL        0x7D
#define REG_CMD             0x7E

#define CHIP_ID_BMI270 0x24
#define CMD_SOFT_RESET 0xB6
#define CMD_FIFO_FLUSH 0xB0

#define FRAME_BYTES 12 /* headerless: gyro xyz then accel xyz, int16 little-endian */
#define INT_STATUS_FFULL BIT(0)

K_SEM_DEFINE(bmi270_fifo_sem, 0, 1);

static nrfx_gppi_handle_t ppi_int1;
static bool hw_ready;
static bool running;

static volatile uint32_t int_t_us;
static volatile bool int_pending;
static uint32_t frames_read;
static uint32_t overflows;

static uint8_t fifo_buf[1 + BMI270_MAX_FRAMES * FRAME_BYTES];

static int reg_read(uint8_t reg, uint8_t *data, size_t len)
{
	/* SPI reads return one dummy byte before the data. */
	uint8_t hdr[2] = {reg | 0x80, 0};
	const struct spi_buf tx = {.buf = hdr, .len = 1};
	const struct spi_buf_set txs = {.buffers = &tx, .count = 1};
	struct spi_buf rx[2] = {{.buf = NULL, .len = 2}, {.buf = data, .len = len}};
	const struct spi_buf_set rxs = {.buffers = rx, .count = 2};

	return spi_transceive_dt(&bus, &txs, &rxs);
}

static int reg_write(uint8_t reg, const uint8_t *data, size_t len)
{
	uint8_t addr = reg & 0x7F;
	const struct spi_buf tx[2] = {{.buf = &addr, .len = 1},
				      {.buf = (void *)data, .len = len}};
	const struct spi_buf_set txs = {.buffers = tx, .count = 2};
	int ret = spi_write_dt(&bus, &txs);

	k_busy_wait(450); /* the chip needs 450 us between writes in low-power states */
	return ret;
}

static int reg_write8(uint8_t reg, uint8_t val)
{
	return reg_write(reg, &val, 1);
}

static void int1_handler(nrfx_gpiote_pin_t pin, nrfx_gpiote_trigger_t trigger, void *ctx)
{
	ARG_UNUSED(pin);
	ARG_UNUSED(trigger);
	ARG_UNUSED(ctx);

	int_t_us = tsync_captured(TSYNC_CC_IMU);
	int_pending = true;
	k_sem_give(&bmi270_fifo_sem);
}

int bmi270_fifo_init(void)
{
	int ret;
	uint8_t ch;

	if (!spi_is_ready_dt(&bus)) {
		return -ENODEV;
	}

	ret = nrfx_gpiote_channel_alloc(gpiote, &ch);
	if (ret != 0) {
		return -ENOMEM;
	}
	static const nrf_gpio_pin_pull_t pull = NRF_GPIO_PIN_PULLDOWN;
	nrfx_gpiote_trigger_config_t trig = {
		.trigger = NRFX_GPIOTE_TRIGGER_LOTOHI,
		.p_in_channel = &ch,
	};
	static const nrfx_gpiote_handler_config_t handler = {
		.handler = int1_handler,
	};
	nrfx_gpiote_input_pin_config_t in_cfg = {
		.p_pull_config = &pull,
		.p_trigger_config = &trig,
		.p_handler_config = &handler,
	};

	ret = nrfx_gpiote_input_configure(gpiote, PIN_INT1, &in_cfg);
	if (ret != 0) {
		return -EIO;
	}
	ret = nrfx_gppi_conn_alloc(nrfx_gpiote_in_event_address_get(gpiote, PIN_INT1),
				   tsync_capture_task_addr(TSYNC_CC_IMU), &ppi_int1);
	if (ret != 0) {
		return -ENOMEM;
	}
	/* INT2 is routed but unused in rev 1 firmware. */
	nrf_gpio_cfg_input(PIN_INT2, NRF_GPIO_PIN_PULLDOWN);

	hw_ready = true;
	return 0;
}

int bmi270_fifo_start(void)
{
	uint8_t v = 0;
	int ret;

	if (!hw_ready) {
		return -ENODEV;
	}
	if (running) {
		return 0;
	}

	/* A read (chip select edge) switches the chip's interface to SPI after power-up
	 * and after every soft reset.
	 */
	(void)reg_read(REG_CHIP_ID, &v, 1);
	ret = reg_read(REG_CHIP_ID, &v, 1);
	if (ret != 0 || v != CHIP_ID_BMI270) {
		LOG_ERR("BMI270 not found: ID 0x%02x (want 0x%02x), err %d", v, CHIP_ID_BMI270, ret);
		return -ENODEV;
	}

	ret = reg_write8(REG_CMD, CMD_SOFT_RESET);
	k_msleep(5);
	(void)reg_read(REG_CHIP_ID, &v, 1);

	/* Load the configuration image: power save off, upload, then check it took. */
	ret |= reg_write8(REG_PWR_CONF, 0x00);
	k_msleep(1);
	ret |= reg_write8(REG_INIT_CTRL, 0x00);
	const uint8_t init_addr[2] = {0, 0};

	ret |= reg_write(REG_INIT_ADDR_0, init_addr, 2);
	ret |= reg_write(REG_INIT_DATA, bmi270_config_file_max_fifo,
			 sizeof(bmi270_config_file_max_fifo));
	ret |= reg_write8(REG_INIT_CTRL, 0x01);
	if (ret != 0) {
		return -EIO;
	}
	for (int i = 0; i < 15; i++) {
		k_msleep(10);
		ret = reg_read(REG_INTERNAL_STATUS, &v, 1);
		if (ret == 0 && (v & 0x0F) == 0x01) {
			break;
		}
	}
	if (ret != 0 || (v & 0x0F) != 0x01) {
		LOG_ERR("BMI270 configuration load failed: status 0x%02x, err %d", v, ret);
		return -EIO;
	}

	/* Both sensors at 400 Hz, performance mode, normal filter bandwidth. */
	ret = reg_write8(REG_ACC_CONF, 0xAA);  /* acc_filter_perf | bwp normal | 400 Hz */
	ret |= reg_write8(REG_ACC_RANGE, 0x02); /* +/-8 g */
	ret |= reg_write8(REG_GYR_CONF, 0xEA);  /* filter_perf | noise_perf | bwp normal | 400 Hz */
	ret |= reg_write8(REG_GYR_RANGE, 0x00); /* +/-2000 dps */

	/* FIFO: headerless gyro + accel frames, watermark in bytes. */
	const uint8_t wtm[2] = {(BMI270_WATERMARK * FRAME_BYTES) & 0xFF,
				(BMI270_WATERMARK * FRAME_BYTES) >> 8};

	ret |= reg_write(REG_FIFO_WTM_0, wtm, 2);
	ret |= reg_write8(REG_FIFO_CONFIG_0, 0x00); /* overwrite oldest when full, no time frames */
	ret |= reg_write8(REG_FIFO_CONFIG_1, 0xC0); /* gyro + accel, no headers */

	/* INT1: push-pull, active high, not latched, FIFO watermark. */
	ret |= reg_write8(REG_INT_LATCH, 0x00);
	ret |= reg_write8(REG_INT1_IO_CTRL, 0x0A);
	ret |= reg_write8(REG_INT_MAP_DATA, 0x02);

	ret |= reg_write8(REG_PWR_CTRL, 0x06); /* gyro + accel on */
	if (ret != 0) {
		return -EIO;
	}
	k_msleep(50); /* gyro start-up */

	ret = reg_read(REG_ERR, &v, 1);
	if (ret != 0 || (v & 0x1F) != 0) {
		LOG_ERR("BMI270 reports a configuration error: 0x%02x", v);
		return -EIO;
	}

	frames_read = 0;
	overflows = 0;
	int_pending = false;
	k_sem_reset(&bmi270_fifo_sem);
	nrfx_gpiote_trigger_enable(gpiote, PIN_INT1, true);
	nrfx_gppi_conn_enable(ppi_int1);
	ret = reg_write8(REG_CMD, CMD_FIFO_FLUSH); /* frame 0 is the first one after this */

	running = true;
	LOG_INF("BMI270 streaming at %d Hz", BMI270_FS_HZ);
	return ret;
}

void bmi270_fifo_stop(void)
{
	if (!hw_ready || !running) {
		return;
	}
	nrfx_gppi_conn_disable(ppi_int1);
	nrfx_gpiote_trigger_disable(gpiote, PIN_INT1);
	(void)reg_write8(REG_PWR_CTRL, 0x00);
	(void)reg_write8(REG_PWR_CONF, 0x03); /* advanced power save: a few microamps */
	running = false;
}

int bmi270_fifo_read(int16_t (*frames)[6], size_t max_frames, struct bmi270_read *info)
{
	uint8_t len_raw[2];
	uint8_t st = 0;
	int ret;

	memset(info, 0, sizeof(*info));
	info->first_index = frames_read;
	if (!running) {
		return -EIO;
	}

	/* Take the pending watermark capture before reading, so it pairs with this read. */
	unsigned int key = irq_lock();
	bool had_int = int_pending;
	uint32_t t = int_t_us;

	int_pending = false;
	irq_unlock(key);

	ret = reg_read(REG_INT_STATUS_1, &st, 1);
	ret |= reg_read(REG_FIFO_LENGTH_0, len_raw, 2);
	if (ret != 0) {
		return -EIO;
	}
	if (st & INT_STATUS_FFULL) {
		overflows++;
		info->overflow = true;
	}

	size_t n = (sys_get_le16(len_raw) & 0x3FFF) / FRAME_BYTES;

	n = MIN(n, MIN(max_frames, (size_t)BMI270_MAX_FRAMES));
	if (n == 0) {
		return 0;
	}
	ret = reg_read(REG_FIFO_DATA, fifo_buf, n * FRAME_BYTES);
	if (ret != 0) {
		return -EIO;
	}
	memcpy(frames, fifo_buf, n * FRAME_BYTES); /* both sides are little-endian */

	/* The watermark fired when the FIFO, empty after the previous read, reached
	 * BMI270_WATERMARK frames. After an overflow the count is no longer known.
	 */
	if (had_int && !info->overflow && n >= BMI270_WATERMARK) {
		info->t_valid = true;
		info->t_us = t;
		info->t_index_off = BMI270_WATERMARK - 1;
	}
	info->count = (uint16_t)n;
	frames_read += n;
	return 0;
}

uint32_t bmi270_fifo_overflows(void)
{
	return overflows;
}
