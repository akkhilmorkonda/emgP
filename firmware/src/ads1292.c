#include "ads1292.h"
#include "tsync.h"

#include <string.h>
#include <zephyr/devicetree.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/irq.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/byteorder.h>
#include <hal/nrf_gpio.h>
#include <hal/nrf_spim.h>
#include <hal/nrf_timer.h>
#include <gpiote_nrfx.h>
#include <nrfx_gpiote.h>
#include <helpers/nrfx_gppi.h>

LOG_MODULE_REGISTER(ads1292, LOG_LEVEL_INF);

#define ZU DT_PATH(zephyr_user)

#define ADS_SPIM      NRF_SPIM0
#define ADS_CNT_TIMER NRF_TIMER2 /* counts finished SPI reads */
#define ADS_CNT_IRQn  TIMER2_IRQn
#define ADS_IRQ_PRIO  1

#define PIN_SCLK NRF_DT_GPIOS_TO_PSEL(ZU, ads_sclk_gpios)
#define PIN_MOSI NRF_DT_GPIOS_TO_PSEL(ZU, ads_mosi_gpios)
#define PIN_MISO NRF_DT_GPIOS_TO_PSEL(ZU, ads_miso_gpios)
#define PIN_DRDY NRF_DT_GPIOS_TO_PSEL(ZU, ads_drdy_gpios)

static const struct gpio_dt_spec cs_gpio = GPIO_DT_SPEC_GET(ZU, ads_cs_gpios);
static const struct gpio_dt_spec reset_gpio = GPIO_DT_SPEC_GET(ZU, ads_reset_gpios);
static const struct gpio_dt_spec start_gpio = GPIO_DT_SPEC_GET(ZU, ads_start_gpios);

static nrfx_gpiote_t *const gpiote = &GPIOTE_NRFX_INST_BY_NODE(DT_NODELABEL(gpiote));

/* ---- ADS1292 commands and registers (datasheet SBAS502) ---- */
#define CMD_SDATAC 0x11
#define CMD_RDATAC 0x10
#define CMD_RREG   0x20
#define CMD_WREG   0x40

#define REG_ID        0x00
#define REG_CONFIG1   0x01
#define REG_CONFIG2   0x02
#define REG_LOFF      0x03
#define REG_CH1SET    0x04
#define REG_CH2SET    0x05
#define REG_RLD_SENS  0x06
#define REG_LOFF_SENS 0x07
#define REG_LOFF_STAT 0x08
#define REG_RESP1     0x09
#define REG_RESP2     0x0A
#define REG_GPIO      0x0B

#define ID_ADS1292 0x53

/* Register image written at start, CONFIG1 (0x01) to GPIO (0x0B). */
static const uint8_t reg_image[] = {
	/* CONFIG1   */ 0x04, /* continuous conversion, 2 kSPS */
	/* CONFIG2   */ 0xE0, /* lead-off comparators on, internal 2.42 V reference on */
	/* LOFF      */ 0x10, /* 95 % threshold, 6 nA DC lead-off current */
	/* CH1SET    */ 0x00, /* channel 1 on, gain 6, normal electrode input */
	/* CH2SET    */ 0x81, /* channel 2 powered down, inputs shorted */
	/* RLD_SENS  */ 0x23, /* driven reference on, derived from IN1P and IN1N */
	/* LOFF_SENS */ 0x03, /* lead-off detection on IN1P and IN1N */
	/* LOFF_STAT */ 0x00, /* fCLK = 512 kHz */
	/* RESP1     */ 0x02, /* required value for the ADS1292 */
	/* RESP2     */ 0x07, /* RLDREF_INT = 1: driven reference uses the internal mid-supply,
			       * which the board's wiring of pin 29 requires. Bit 2 must be 1 on
			       * the ADS1292.
			       */
	/* GPIO      */ 0x0C, /* both GPIOs inputs (pulled down on the board) */
};
/* LOFF_STAT's low five bits are live status, so they are masked out of the read-back check. */
static const uint8_t reg_verify_mask[] = {
	0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x40, 0xFF, 0xFF, 0x0C,
};

/* ---- hardware sampling ---- */
#define FRAME_BYTES 9 /* 24-bit status, channel 1, channel 2 */
#define BATCH_BYTES (ADS1292_BATCH * FRAME_BYTES)
#define SLOTS       8 /* 80 ms of buffering */
#define GUARD       4 /* samples of slack past the last slot for a late wrap */

static uint8_t ring[SLOTS * BATCH_BYTES + GUARD * FRAME_BYTES];

struct batch_note {
	uint32_t batch_no;
	uint32_t t_us;
	uint8_t slot;
	uint8_t late;
};

K_MSGQ_DEFINE(ads1292_ready_q, sizeof(struct batch_note), SLOTS - 2, 4);

static nrfx_gppi_handle_t ppi_drdy;
static nrfx_gppi_handle_t ppi_end;
static bool hw_ready;
static bool streaming;

static volatile uint8_t isr_slot;
static volatile uint32_t isr_batch_no;
static struct ads1292_stats stats;
static uint32_t next_batch_no;
static int32_t last_good;

static uint8_t cmd_tx[16];
static uint8_t cmd_rx[16];

static void batch_isr(const void *arg)
{
	ARG_UNUSED(arg);

	nrf_timer_event_clear(ADS_CNT_TIMER, NRF_TIMER_EVENT_COMPARE0);

	/* Reads finished since the batch completed. Normally 0: this interrupt runs about
	 * 150 us after the batch's last DRDY and the next DRDY is 500 us away.
	 */
	nrf_timer_task_trigger(ADS_CNT_TIMER, NRF_TIMER_TASK_CAPTURE1);
	uint32_t extra = nrf_timer_cc_get(ADS_CNT_TIMER, NRF_TIMER_CC_CHANNEL1);
	uint32_t t = tsync_captured(TSYNC_CC_EMG);

	if (extra > GUARD) {
		extra = GUARD;
	}

	uint8_t done = isr_slot;
	uint8_t next = (done + 1) % SLOTS;

	if (extra != 0) {
		/* The capture now belongs to a later sample; step back to this batch's last. */
		t -= extra * (1000000U / ADS1292_FS_HZ);
		if (next == 0) {
			/* The late reads ran past the last slot into the guard area. */
			memcpy(ring, &ring[SLOTS * BATCH_BYTES], extra * FRAME_BYTES);
		}
	}
	/* With no late reads this only matters at the wrap: the DMA pointer advances by itself
	 * from one slot to the next.
	 */
	nrf_spim_rx_ptr_set(ADS_SPIM, &ring[next * BATCH_BYTES + extra * FRAME_BYTES]);
	isr_slot = next;

	struct batch_note note = {
		.batch_no = isr_batch_no++,
		.t_us = t,
		.slot = done,
		.late = (uint8_t)extra,
	};

	stats.batches++;
	if (extra != 0) {
		stats.late++;
	}
	if (k_msgq_put(&ads1292_ready_q, &note, K_NO_WAIT) != 0) {
		stats.overruns++;
	}
}

/* Blocking transfer for commands, used only while hardware sampling is off. */
static int spim_xfer(size_t tx_len, size_t rx_len)
{
	nrf_spim_rx_list_disable(ADS_SPIM);
	nrf_spim_tx_buffer_set(ADS_SPIM, cmd_tx, tx_len);
	nrf_spim_rx_buffer_set(ADS_SPIM, cmd_rx, rx_len);
	nrf_spim_event_clear(ADS_SPIM, NRF_SPIM_EVENT_END);

	gpio_pin_set_dt(&cs_gpio, 1);
	k_busy_wait(10);
	nrf_spim_task_trigger(ADS_SPIM, NRF_SPIM_TASK_START);

	int ret = -ETIMEDOUT;

	for (int i = 0; i < 2000; i++) {
		if (nrf_spim_event_check(ADS_SPIM, NRF_SPIM_EVENT_END)) {
			ret = 0;
			break;
		}
		k_busy_wait(5);
	}
	nrf_spim_event_clear(ADS_SPIM, NRF_SPIM_EVENT_END);
	k_busy_wait(10); /* CS must stay low at least 4 tCLK (8 us) after the last clock */
	gpio_pin_set_dt(&cs_gpio, 0);
	k_busy_wait(10);
	return ret;
}

static int ads_cmd(uint8_t cmd)
{
	cmd_tx[0] = cmd;
	return spim_xfer(1, 0);
}

static int ads_write_regs(uint8_t addr, const uint8_t *val, size_t n)
{
	__ASSERT_NO_MSG(n + 2 <= sizeof(cmd_tx));
	cmd_tx[0] = CMD_WREG | addr;
	cmd_tx[1] = (uint8_t)(n - 1);
	memcpy(&cmd_tx[2], val, n);
	return spim_xfer(n + 2, 0);
}

static int ads_read_regs(uint8_t addr, uint8_t *val, size_t n)
{
	__ASSERT_NO_MSG(n + 2 <= sizeof(cmd_rx));
	cmd_tx[0] = CMD_RREG | addr;
	cmd_tx[1] = (uint8_t)(n - 1);
	int ret = spim_xfer(2, n + 2); /* bytes past the two sent are clocked out as 0x00 */

	memcpy(val, &cmd_rx[2], n);
	return ret;
}

static void spim_enable(void)
{
	nrf_gpio_pin_clear(PIN_SCLK);
	nrf_gpio_cfg_output(PIN_SCLK);
	nrf_gpio_pin_clear(PIN_MOSI);
	nrf_gpio_cfg_output(PIN_MOSI);
	nrf_gpio_cfg_input(PIN_MISO, NRF_GPIO_PIN_NOPULL);

	nrf_spim_pins_set(ADS_SPIM, PIN_SCLK, PIN_MOSI, PIN_MISO);
	nrf_spim_frequency_set(ADS_SPIM, NRF_SPIM_FREQ_500K);
	nrf_spim_configure(ADS_SPIM, NRF_SPIM_MODE_1, NRF_SPIM_BIT_ORDER_MSB_FIRST);
	nrf_spim_orc_set(ADS_SPIM, 0x00);
	nrf_spim_enable(ADS_SPIM);
}

static void spim_disable(void)
{
	nrf_spim_disable(ADS_SPIM);
	/* Idle the bus low while the chip is in power-down. */
	nrf_gpio_pin_clear(PIN_SCLK);
	nrf_gpio_pin_clear(PIN_MOSI);
	nrf_gpio_cfg_input(PIN_MISO, NRF_GPIO_PIN_PULLDOWN);
}

int ads1292_init(void)
{
	int ret;

	if (!gpio_is_ready_dt(&cs_gpio)) {
		return -ENODEV;
	}
	/* RESET and START stay low (the board also pulls them down) until ads1292_start(). */
	ret = gpio_pin_configure_dt(&cs_gpio, GPIO_OUTPUT_INACTIVE);
	ret |= gpio_pin_configure_dt(&reset_gpio, GPIO_OUTPUT_ACTIVE);
	ret |= gpio_pin_configure_dt(&start_gpio, GPIO_OUTPUT_INACTIVE);
	if (ret != 0) {
		return -EIO;
	}
	spim_disable();

	/* DRDY falling edge as a hardware event only: no interrupt per sample. */
	uint8_t ch;

	ret = nrfx_gpiote_channel_alloc(gpiote, &ch);
	if (ret != 0) {
		LOG_ERR("no GPIOTE channel (%d)", ret);
		return -ENOMEM;
	}
	static const nrf_gpio_pin_pull_t pull = NRF_GPIO_PIN_PULLUP;
	nrfx_gpiote_trigger_config_t trig = {
		.trigger = NRFX_GPIOTE_TRIGGER_HITOLO,
		.p_in_channel = &ch,
	};
	nrfx_gpiote_input_pin_config_t in_cfg = {
		.p_pull_config = &pull,
		.p_trigger_config = &trig,
		.p_handler_config = NULL,
	};

	ret = nrfx_gpiote_input_configure(gpiote, PIN_DRDY, &in_cfg);
	if (ret != 0) {
		LOG_ERR("DRDY configure failed (%d)", ret);
		return -EIO;
	}

	/* DRDY -> start the SPI read, and capture the timestamp clock. */
	ret = nrfx_gppi_conn_alloc(nrfx_gpiote_in_event_address_get(gpiote, PIN_DRDY),
				   nrf_spim_task_address_get(ADS_SPIM, NRF_SPIM_TASK_START),
				   &ppi_drdy);
	if (ret == 0) {
		ret = nrfx_gppi_ep_attach(tsync_capture_task_addr(TSYNC_CC_EMG), ppi_drdy);
	}
	/* SPI read finished -> count it. */
	if (ret == 0) {
		ret = nrfx_gppi_conn_alloc(
			nrf_spim_event_address_get(ADS_SPIM, NRF_SPIM_EVENT_END),
			nrf_timer_task_address_get(ADS_CNT_TIMER, NRF_TIMER_TASK_COUNT),
			&ppi_end);
	}
	if (ret != 0) {
		LOG_ERR("PPI setup failed (%d)", ret);
		return -ENOMEM;
	}

	nrf_timer_task_trigger(ADS_CNT_TIMER, NRF_TIMER_TASK_STOP);
	nrf_timer_mode_set(ADS_CNT_TIMER, NRF_TIMER_MODE_LOW_POWER_COUNTER);
	nrf_timer_bit_width_set(ADS_CNT_TIMER, NRF_TIMER_BIT_WIDTH_16);
	nrf_timer_cc_set(ADS_CNT_TIMER, NRF_TIMER_CC_CHANNEL0, ADS1292_BATCH);
	nrf_timer_shorts_enable(ADS_CNT_TIMER, NRF_TIMER_SHORT_COMPARE0_CLEAR_MASK);
	nrf_timer_int_enable(ADS_CNT_TIMER, NRF_TIMER_INT_COMPARE0_MASK);
	IRQ_CONNECT(ADS_CNT_IRQn, ADS_IRQ_PRIO, batch_isr, NULL, 0);

	hw_ready = true;
	return 0;
}

int ads1292_start(void)
{
	uint8_t id = 0;
	uint8_t rb[sizeof(reg_image)];
	int ret;

	if (!hw_ready) {
		return -ENODEV;
	}
	if (streaming) {
		return 0;
	}

	spim_enable();

	/* Power up: release PWDN/RESET, wait for the oscillator and reference capacitors,
	 * then give the reset pulse the datasheet asks for.
	 */
	gpio_pin_set_dt(&start_gpio, 0);
	gpio_pin_set_dt(&reset_gpio, 0);
	k_msleep(1000);
	gpio_pin_set_dt(&reset_gpio, 1);
	k_msleep(1);
	gpio_pin_set_dt(&reset_gpio, 0);
	k_msleep(10);

	ret = ads_cmd(CMD_SDATAC); /* the chip wakes in continuous-read mode */
	k_msleep(1);
	ret |= ads_read_regs(REG_ID, &id, 1);
	if (ret != 0 || id != ID_ADS1292) {
		LOG_ERR("ADS1292 not found: ID 0x%02x (want 0x%02x), err %d", id, ID_ADS1292, ret);
		ads1292_stop();
		return -ENODEV;
	}

	ret = ads_write_regs(REG_CONFIG1, reg_image, sizeof(reg_image));
	k_msleep(150); /* internal reference settling */
	ret |= ads_read_regs(REG_CONFIG1, rb, sizeof(rb));
	for (size_t i = 0; ret == 0 && i < sizeof(rb); i++) {
		if ((rb[i] ^ reg_image[i]) & reg_verify_mask[i]) {
			LOG_ERR("ADS1292 reg 0x%02x reads 0x%02x, wrote 0x%02x",
				(unsigned int)(REG_CONFIG1 + i), rb[i], reg_image[i]);
			ret = -EIO;
		}
	}
	if (ret != 0) {
		ads1292_stop();
		return -EIO;
	}

	/* Begin converting, then hand the bus to hardware: CS stays low and each DRDY
	 * clocks out one 9-byte frame into the ring.
	 */
	gpio_pin_set_dt(&start_gpio, 1);
	ret = ads_cmd(CMD_RDATAC);
	if (ret != 0) {
		ads1292_stop();
		return -EIO;
	}

	k_msgq_purge(&ads1292_ready_q);
	memset(&stats, 0, sizeof(stats));
	isr_slot = 0;
	isr_batch_no = 0;
	next_batch_no = 0;
	last_good = 0;

	nrf_spim_tx_buffer_set(ADS_SPIM, cmd_tx, 0); /* nothing to send: DIN held at 0x00 */
	nrf_spim_rx_buffer_set(ADS_SPIM, ring, FRAME_BYTES);
	nrf_spim_rx_list_enable(ADS_SPIM);
	nrf_spim_event_clear(ADS_SPIM, NRF_SPIM_EVENT_END);

	nrf_timer_task_trigger(ADS_CNT_TIMER, NRF_TIMER_TASK_CLEAR);
	nrf_timer_event_clear(ADS_CNT_TIMER, NRF_TIMER_EVENT_COMPARE0);
	nrf_timer_task_trigger(ADS_CNT_TIMER, NRF_TIMER_TASK_START);
	irq_enable(ADS_CNT_IRQn);

	gpio_pin_set_dt(&cs_gpio, 1);
	nrfx_gpiote_trigger_enable(gpiote, PIN_DRDY, false);
	nrfx_gppi_conn_enable(ppi_end);
	nrfx_gppi_conn_enable(ppi_drdy);

	streaming = true;
	LOG_INF("ADS1292 streaming at %d Hz", ADS1292_FS_HZ);
	return 0;
}

void ads1292_stop(void)
{
	if (!hw_ready) {
		return;
	}
	if (streaming) {
		nrfx_gppi_conn_disable(ppi_drdy);
		nrfx_gppi_conn_disable(ppi_end);
		nrfx_gpiote_trigger_disable(gpiote, PIN_DRDY);
		irq_disable(ADS_CNT_IRQn);
		nrf_timer_task_trigger(ADS_CNT_TIMER, NRF_TIMER_TASK_STOP);
		k_busy_wait(300); /* let a read in flight finish */
		streaming = false;
	}
	gpio_pin_set_dt(&cs_gpio, 0);
	gpio_pin_set_dt(&start_gpio, 0);
	gpio_pin_set_dt(&reset_gpio, 1); /* PWDN/RESET low: full power-down */
	spim_disable();
}

int ads1292_read(struct ads1292_batch *out, k_timeout_t timeout)
{
	struct batch_note note;
	int ret = k_msgq_get(&ads1292_ready_q, &note, timeout);

	if (ret != 0) {
		return ret;
	}

	const uint8_t *p = &ring[note.slot * BATCH_BYTES];

	out->first_index = note.batch_no * ADS1292_BATCH;
	out->t_us = note.t_us;
	out->late = note.late != 0;
	out->gap = note.batch_no != next_batch_no;
	next_batch_no = note.batch_no + 1;
	out->leadoff = 0;
	out->bad_frames = 0;

	for (int i = 0; i < ADS1292_BATCH; i++, p += FRAME_BYTES) {
		if ((p[0] & 0xF0) != 0xC0) {
			/* Not a valid frame: hold the last good value rather than pass junk. */
			out->bad_frames++;
			out->ch1[i] = last_good;
			continue;
		}
		/* Status: 1100 + LOFF_STAT[4:0] + GPIO[1:0] + 13 zeros. */
		if (p[0] & 0x01) {
			out->leadoff |= ADS1292_LEADOFF_N; /* IN1N_OFF */
		}
		if (p[1] & 0x80) {
			out->leadoff |= ADS1292_LEADOFF_P; /* IN1P_OFF */
		}
		last_good = (int32_t)(sys_get_be24(&p[3]) << 8) >> 8;
		out->ch1[i] = last_good;
	}
	stats.bad_frames += out->bad_frames;
	return 0;
}

void ads1292_get_stats(struct ads1292_stats *out)
{
	unsigned int key = irq_lock();

	*out = stats;
	irq_unlock(key);
}
