/*
 * Rep segmentation from the gyro (400 Hz). No accelerometer integration.
 *
 * A rep is one movement of at least 15 degrees followed by the return movement
 * in the opposite rotation direction (at least 70 % of the way back). Stalls
 * (sticking points) in the middle of a movement are merged. The rotation axis
 * is learned from the movement itself, so mounting orientation does not matter.
 *
 * The gyro cannot tell lifting from lowering by itself. By default the first
 * movement of a rep is the lift (concentric). Set lower_first when each rep
 * starts by lowering; the set must then begin after the weight is unracked,
 * or the unrack push is taken for the first lowering.
 *
 * Small movements are ignored, and after the first rep a lift must move the
 * same way and cover at least 60 % of the first rep's range.
 *
 * Movement edges below 5 dps are extrapolated as half-sine ramps.
 *
 * A rep is reported about 0.3 s after its return movement stops, or as soon
 * as the next rep starts. Times and indices are corrected for the 6 Hz gyro
 * low-pass delay.
 */
#ifndef REP_DETECT_H
#define REP_DETECT_H

#include <stdbool.h>
#include <stdint.h>

#include "sp_dsp.h"

#define REP_FS_HZ 400
#define REP_GYRO_LSB_PER_DPS 16.4f /* BMI270 at +/-2000 dps */

struct rep_event {
	uint16_t rep_num;    /* 1, 2, ... */
	uint32_t start_idx;  /* first IMU frame of the rep */
	uint32_t end_idx;    /* one past the last IMU frame of the rep */
	float lift_s;        /* concentric time, stalls included */
	float lower_s;       /* eccentric time */
	float pause_s;       /* between the two movements of this rep */
	float peak_dps;      /* peak angular speed while lifting */
	float mean_dps;      /* rom_deg / lift_s */
	float rom_deg;       /* rotation while lifting */
};

struct rep_phase {
	float vec[3]; /* integrated rotation, degrees */
	uint32_t start, last;
	float peak;
};

struct rep_detect {
	struct sp_biquad lpf[3];
	bool lower_first;
	bool returning;       /* first movement done, collecting the return */
	bool run_on;
	uint32_t n;
	struct rep_phase run; /* movement in progress */
	struct rep_phase out; /* first movement of the rep */
	struct rep_phase back;/* return movement */
	float ref[3];         /* unit direction of the first movement */
	float ref_rom;        /* lift range of rep 1, 0 until known */
	uint16_t count;
};

void rep_detect_init(struct rep_detect *d, bool lower_first);
/* Process one gyro frame; true when a rep just completed (filled into ev). */
bool rep_detect_sample(struct rep_detect *d, const int16_t gyro[3],
		       struct rep_event *ev);

#endif
