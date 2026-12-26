/*
 * ADS1292 EMG front end, read in hardware.
 *
 * DRDY (P0.15) starts each 9-byte SPI read and captures the timestamp clock through PPI, so
 * no code runs per sample. A counter interrupts once per batch of ADS1292_BATCH samples.
 */
#ifndef EMG_ADS1292_H
#define EMG_ADS1292_H

#include <zephyr/kernel.h>

#define ADS1292_FS_HZ 2000
#define ADS1292_BATCH 20 /* samples per batch: 10 ms */

/* ADS1292 counts to microvolts at gain 6 with the 2.42 V internal reference. */
#define ADS1292_UV_PER_LSB (2.42e6f / (6.0f * 8388607.0f))

#define ADS1292_LEADOFF_P BIT(0)
#define ADS1292_LEADOFF_N BIT(1)

struct ads1292_batch {
	int32_t ch1[ADS1292_BATCH]; /* signed 24-bit counts */
	uint32_t first_index;       /* sample index of ch1[0] since ads1292_start() */
	uint32_t t_us;              /* hardware timestamp of ch1[ADS1292_BATCH - 1] */
	uint8_t leadoff;            /* ADS1292_LEADOFF_* seen in this batch */
	uint8_t bad_frames;         /* samples whose status word was not 1100b (held at last value) */
	bool late;                  /* the batch interrupt ran late; t_us was corrected */
	bool gap;                   /* one or more batches were dropped before this one */
};

struct ads1292_stats {
	uint32_t batches;
	uint32_t overruns;   /* batches dropped because the reader fell behind */
	uint32_t late;
	uint32_t bad_frames;
};

/* Queue of finished batches; readable with k_poll. Use ads1292_read() to take one. */
extern struct k_msgq ads1292_ready_q;

int ads1292_init(void);
/* Powers the chip up, writes and verifies its registers, and starts hardware sampling.
 * Call tsync_start() first. Takes about 1.3 s. Returns 0, or -ENODEV / -EIO.
 */
int ads1292_start(void);
void ads1292_stop(void);
int ads1292_read(struct ads1292_batch *out, k_timeout_t timeout);
void ads1292_get_stats(struct ads1292_stats *out);

#endif
