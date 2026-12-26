/*
 * Mechanomyography from the accelerometer axis into the skin (Z): band-pass
 * (high-pass corner selectable, nominally 5 Hz) to 100 Hz at 400 Hz, with
 * windowed RMS and spectral mean frequency. History covers the last 12.8 s in
 * 160 ms slots.
 */
#ifndef MMG_PROC_H
#define MMG_PROC_H

#include <stdint.h>

#include "sp_dsp.h"

#define MMG_FS_HZ 400
#define MMG_MG_PER_LSB (1000.0f / 4096.0f) /* BMI270 at +/-8 g */

#define MMG_SEG 128
#define MMG_HOP 64
#define MMG_SLOT 64
#define MMG_SLOTS 80

struct mmg_slot {
	float sum_sq; /* mg^2 */
	float p;      /* sum of spectral power */
	float fp;     /* sum of frequency * power */
};

struct mmg_proc {
	struct sp_biquad hp[2], lp[2];
	int16_t offset; /* first sample (mostly gravity) */
	uint32_t n;
	float last_mg;
	struct mmg_slot cur;
	float hist[MMG_SEG];
	float scratch[MMG_SEG];
	struct mmg_slot slot[MMG_SLOTS];
};

struct mmg_feat {
	float rms_mg;
	float mnf_hz; /* power-weighted mean frequency */
	uint32_t n_samples;
};

void mmg_proc_init(struct mmg_proc *p, float hp_hz);
void mmg_proc_sample(struct mmg_proc *p, int16_t az);
/* Features of samples [start, end), indices counted from init. */
void mmg_proc_features(const struct mmg_proc *p, uint32_t start, uint32_t end,
		       struct mmg_feat *out);

#endif
