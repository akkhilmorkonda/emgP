/*
 * Portable signal processing for the EMG patch: C99, float32, no malloc, no OS.
 *
 * Contract for the firmware:
 *  1. sigproc_set_begin() at the start of each set. Start the EMG and IMU
 *     streams from the same instant: EMG sample 0 and IMU frame 0 coincide.
 *  2. Feed EMG with sigproc_feed_emg() and IMU with sigproc_feed_imu(). Feed
 *     the EMG covering a time span before (or soon after) the IMU frames for
 *     it; EMG history reaches back 10 s.
 *  3. When sigproc_feed_imu() returns true, a rep just completed.
 *
 * There is one library-owned set. Nothing here is thread safe: call
 * everything, fail_model_load() included, from one thread or under one lock.
 * Do not feed before the first sigproc_set_begin(). Needs libm (sinf, cosf,
 * sqrtf). A call that closes a 256-point spectrum does a few thousand float
 * operations plus sinf/cosf, so keep it out of interrupt context.
 */
#ifndef SIGPROC_H
#define SIGPROC_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "emg_proc.h"
#include "fail_model.h"
#include "mmg_proc.h"
#include "rep_detect.h"
#include "rep_features.h"

/* Column order of an IMU frame (BMI270 FIFO order: gyro, then accel). */
enum { SIGPROC_GX, SIGPROC_GY, SIGPROC_GZ, SIGPROC_AX, SIGPROC_AY, SIGPROC_AZ };

struct sigproc_cfg {
	bool notch_60hz;   /* default true; takes effect at once */
	bool lower_first;  /* default false, see rep_detect.h */
	float mmg_hp_hz;   /* default 5; try 5, 10, 15, 20 */
	/*
	 * EMG samples per IMU frame, default 5.0. Set it to the measured rate
	 * ratio if the two sensor clocks are not resampled to a common one.
	 */
	float emg_per_imu;
};

struct sigproc_rep_result {
	struct rep_event rep;      /* rep.rep_num is the rep number */
	float feat[REP_FEAT_COUNT];
	float reps_left;           /* 0..30, or -1: no prediction */
	/*
	 * True only with an uploaded model, a prediction, good contact for
	 * this rep and reps 1-2, EMG present, and features in range.
	 */
	bool confident;
	uint16_t model_version;    /* 0 = built-in baseline */
};

struct sigproc_set {
	struct emg_proc emg;
	struct mmg_proc mmg;
	struct rep_detect det;
	struct rep_features feat;
	float emg_per_imu;
	bool contact_bad;  /* latest report from the firmware */
	bool contact_lost; /* lost at some point since the last rep */
	bool ref_bad;      /* lost during reps 1-2 */
};

/* C99 compile-time size limits (RAM budget). */
typedef char sigproc_set_size_check
	[sizeof(struct sigproc_set) < 12 * 1024 ? 1 : -1];
typedef char sigproc_emg_size_check
	[sizeof(struct emg_proc) < 6 * 1024 ? 1 : -1];

/* NULL restores the defaults. All but the notch apply at the next begin. */
void sigproc_configure(const struct sigproc_cfg *cfg);

void sigproc_set_begin(void);

/*
 * Filter n raw ADS1292 counts. Writes up to act_max 50 Hz activation values
 * (uV) to act_out and returns how many; further values are dropped, the
 * samples are still processed. A block of 20 yields at most 1. act_out may be
 * NULL when act_max is 0.
 */
size_t sigproc_feed_emg(const int32_t *raw, size_t n, uint16_t *act_out,
			size_t act_max);

/*
 * Feed n IMU frames. Returns true when a rep completed and fills *out. Keep
 * n at 400 (1 s) or less, so that two reps cannot end in one call.
 */
bool sigproc_feed_imu(const int16_t (*frames)[6], size_t n,
		      struct sigproc_rep_result *out);

/*
 * Electrode contact from ADS1292 lead-off detection. A rep that saw lost
 * contact gets no prediction.
 */
void sigproc_set_contact(bool ok);

#endif
