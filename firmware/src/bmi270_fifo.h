/*
 * BMI270 read through its FIFO: gyro + accel at 400 Hz. The FIFO watermark interrupt (INT1,
 * P0.04) captures the timestamp clock through PPI and wakes the reader.
 */
#ifndef EMG_BMI270_FIFO_H
#define EMG_BMI270_FIFO_H

#include <zephyr/kernel.h>

#define BMI270_FS_HZ          400
#define BMI270_WATERMARK      16 /* frames: 40 ms */
#define BMI270_MAX_FRAMES     64 /* most frames one read returns */
#define BMI270_GYRO_LSB_PER_DPS 16.4f   /* +/-2000 dps */
#define BMI270_ACC_LSB_PER_G    4096.0f /* +/-8 g */

struct bmi270_read {
	uint32_t first_index; /* index of frames[0] since bmi270_fifo_start() */
	uint16_t count;
	bool t_valid;         /* t_us is the hardware time of frame first_index + t_index_off */
	uint16_t t_index_off;
	uint32_t t_us;
	bool overflow;        /* the FIFO overflowed since the last read: frames were lost */
};

/* Given when the watermark interrupt fires. */
extern struct k_sem bmi270_fifo_sem;

int bmi270_fifo_init(void);
/* Resets and configures the chip and starts filling the FIFO. Returns 0, -ENODEV or -EIO. */
int bmi270_fifo_start(void);
void bmi270_fifo_stop(void);
/* Drains whole frames: each is gx, gy, gz, ax, ay, az. Returns 0 (count may be 0) or -EIO. */
int bmi270_fifo_read(int16_t (*frames)[6], size_t max_frames, struct bmi270_read *info);
uint32_t bmi270_fifo_overflows(void);

#endif
