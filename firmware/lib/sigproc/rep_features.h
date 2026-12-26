/* Per-rep feature vector: motion, EMG, MMG and change since reps 1-2. */
#ifndef REP_FEATURES_H
#define REP_FEATURES_H

#include <stdint.h>

#include "emg_proc.h"
#include "mmg_proc.h"
#include "rep_detect.h"

/*
 * Feature order. The model weights and the training code depend on it.
 * F_D_x = (x - ref) / max(|ref|, floor), where ref is the mean of x over reps
 * 1 and 2 of the set (rep 1 alone while it is the only rep, so its changes are
 * 0). Floors, in the feature's unit: lift, lower 0.1 s; pause 0.25 s; speeds
 * 5 dps; rom 5 deg; EMG RMS 5 uV; MDF 10 Hz; ratio 0.05; MMG RMS 1 mg; MMG
 * frequency 5 Hz.
 */
enum rep_feat_index {
	F_LIFT_S,        /*  0 */
	F_LOWER_S,       /*  1 */
	F_PAUSE_S,       /*  2 */
	F_PEAK_DPS,      /*  3 */
	F_MEAN_DPS,      /*  4 */
	F_ROM_DEG,       /*  5 */
	F_EMG_RMS_UV,    /*  6 */
	F_EMG_MDF_HZ,    /*  7 */
	F_EMG_LOHI,      /*  8 */
	F_MMG_RMS_MG,    /*  9 */
	F_MMG_MNF_HZ,    /* 10 */
	F_D_LIFT_S,      /* 11 */
	F_D_LOWER_S,     /* 12 */
	F_D_PAUSE_S,     /* 13 */
	F_D_PEAK_DPS,    /* 14 */
	F_D_MEAN_DPS,    /* 15 */
	F_D_ROM_DEG,     /* 16 */
	F_D_EMG_RMS,     /* 17 */
	F_D_EMG_MDF,     /* 18 */
	F_D_EMG_LOHI,    /* 19 */
	F_D_MMG_RMS,     /* 20 */
	F_D_MMG_MNF,     /* 21 */
	F_REP_NUM,       /* 22 */
	REP_FEAT_COUNT   /* 23 */
};

#define REP_BASE_COUNT 11

struct rep_features {
	float ref_sum[REP_BASE_COUNT];
	uint16_t ref_n;
};

void rep_features_init(struct rep_features *f);
/* Call once per rep, in order. */
void rep_features_build(struct rep_features *f, const struct rep_event *rep,
			const struct emg_feat *emg, const struct mmg_feat *mmg,
			float out[REP_FEAT_COUNT]);

#endif
