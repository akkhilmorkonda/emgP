#include <math.h>
#include <string.h>

#include "rep_features.h"

void rep_features_init(struct rep_features *f)
{
	memset(f, 0, sizeof(*f));
}

void rep_features_build(struct rep_features *f, const struct rep_event *rep,
			const struct emg_feat *emg, const struct mmg_feat *mmg,
			float out[REP_FEAT_COUNT])
{
	static const float floor_v[REP_BASE_COUNT] = {
		0.1f, 0.1f, 0.25f, 5.0f, 5.0f, 5.0f,
		5.0f, 10.0f, 0.05f, 1.0f, 5.0f
	};

	out[F_LIFT_S] = rep->lift_s;
	out[F_LOWER_S] = rep->lower_s;
	out[F_PAUSE_S] = rep->pause_s;
	out[F_PEAK_DPS] = rep->peak_dps;
	out[F_MEAN_DPS] = rep->mean_dps;
	out[F_ROM_DEG] = rep->rom_deg;
	out[F_EMG_RMS_UV] = emg->rms_uv;
	out[F_EMG_MDF_HZ] = emg->mdf_hz;
	out[F_EMG_LOHI] = emg->lohi_ratio;
	out[F_MMG_RMS_MG] = mmg->rms_mg;
	out[F_MMG_MNF_HZ] = mmg->mnf_hz;

	if (rep->rep_num <= 2) {
		for (int i = 0; i < REP_BASE_COUNT; i++) {
			f->ref_sum[i] += out[i];
		}
		f->ref_n++;
	}
	for (int i = 0; i < REP_BASE_COUNT; i++) {
		float ref = f->ref_n ? f->ref_sum[i] / (float)f->ref_n : out[i];
		float den = fabsf(ref);

		if (den < floor_v[i]) {
			den = floor_v[i];
		}
		out[REP_BASE_COUNT + i] = (out[i] - ref) / den;
	}
	out[F_REP_NUM] = (float)rep->rep_num;
}
