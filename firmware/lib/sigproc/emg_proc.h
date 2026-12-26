/*
 * Surface EMG: 20-450 Hz band-pass, switchable 60 Hz notch, 50 Hz activation
 * envelope and windowed features.
 *
 * Features are computed from a history of 128 ms slots, so a rep can be
 * windowed after it has ended without keeping raw samples. The history covers
 * the last 10.2 s; older parts of a window are silently dropped. Window edges
 * that fall inside a slot are weighted by overlap, so time resolution is
 * about 128 ms. Spectra are 256-point Hann segments with 50 % overlap
 * (7.8 Hz bins) reduced to 15 bands.
 */
#ifndef EMG_PROC_H
#define EMG_PROC_H

#include <stdbool.h>
#include <stdint.h>

#include "sp_dsp.h"

#define EMG_FS_HZ 2000
/* ADS1292 at gain 6, 2.42 V reference: 2.42 / (6 * 8388607) V per count. */
#define EMG_UV_PER_LSB 0.0480815f
#define EMG_ACT_DECIM 40 /* 2000 Hz -> 50 Hz activation output */

#define EMG_SEG 256
#define EMG_HOP 128
#define EMG_SLOT 256
#define EMG_SLOTS 80
#define EMG_BANDS 15

struct emg_slot {
	float sum_sq;            /* uV^2, sum over the slot's samples */
	float power;             /* total band power (arbitrary scale) */
	uint16_t band[EMG_BANDS]; /* share of power per band, 65535 = all */
	uint16_t n;
};

struct emg_proc {
	struct sp_biquad hp[2], lp[2], notch;
	int32_t offset; /* first raw sample, removed before filtering */
	bool notch_on;
	uint32_t n;     /* samples processed since init */
	float last_uv;  /* latest filtered sample */
	float env_acc, env_ms;
	float cur_sum_sq;
	float cur_band[EMG_BANDS];
	float hist[EMG_SEG];
	float scratch[EMG_SEG];
	struct emg_slot slot[EMG_SLOTS];
};

struct emg_feat {
	float rms_uv;
	float mdf_hz;     /* median frequency of the 20-450 Hz spectrum */
	/*
	 * Power in 20-60 Hz (FFT bins 3-7, 19.5-58.6 Hz) over power in
	 * 100-350 Hz (bins 13-44, 97.7-347.7 Hz). Rises with fatigue. The
	 * notch, when on, removes the 60 Hz edge from the low band. At most 1000.
	 */
	float lohi_ratio;
	uint32_t n_samples; /* samples of the window that were available */
};

void emg_proc_init(struct emg_proc *p, bool notch_on);
void emg_proc_set_notch(struct emg_proc *p, bool on);

/*
 * Process one raw ADS1292 count. Returns true when a new activation value
 * (smoothed RMS, whole microvolts, saturating) was written to *act.
 */
bool emg_proc_sample(struct emg_proc *p, int32_t raw, uint16_t *act);

/* Features of samples [start, end), indices counted from init. */
void emg_proc_features(const struct emg_proc *p, uint32_t start, uint32_t end,
		       struct emg_feat *out);

#endif
