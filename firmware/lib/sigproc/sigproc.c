#include "sigproc.h"

#define CFG_DEFAULT { true, false, 5.0f, 5.0f }

static struct sigproc_set set;
static struct sigproc_cfg config = CFG_DEFAULT;

void sigproc_configure(const struct sigproc_cfg *cfg)
{
	static const struct sigproc_cfg def = CFG_DEFAULT;

	config = cfg ? *cfg : def;
	emg_proc_set_notch(&set.emg, config.notch_60hz);
}

void sigproc_set_begin(void)
{
	emg_proc_init(&set.emg, config.notch_60hz);
	mmg_proc_init(&set.mmg, config.mmg_hp_hz > 0.0f ? config.mmg_hp_hz : 5.0f);
	rep_detect_init(&set.det, config.lower_first);
	rep_features_init(&set.feat);
	set.emg_per_imu = config.emg_per_imu > 0.0f ? config.emg_per_imu : 5.0f;
	/* The contact state itself carries over between sets. */
	set.contact_lost = set.contact_bad;
	set.ref_bad = false;
}

void sigproc_set_contact(bool ok)
{
	set.contact_bad = !ok;
	if (!ok) {
		set.contact_lost = true;
	}
}

size_t sigproc_feed_emg(const int32_t *raw, size_t n, uint16_t *act_out,
			size_t act_max)
{
	size_t got = 0;

	for (size_t i = 0; i < n; i++) {
		uint16_t act;

		if (emg_proc_sample(&set.emg, raw[i], &act) && got < act_max) {
			act_out[got++] = act;
		}
	}
	return got;
}

static void finish_rep(struct sigproc_rep_result *out)
{
	const struct fail_model *m = fail_model_active();
	uint32_t s = (uint32_t)((float)out->rep.start_idx * set.emg_per_imu);
	uint32_t e = (uint32_t)((float)out->rep.end_idx * set.emg_per_imu);
	struct emg_feat emg;
	struct mmg_feat mmg;
	bool lost = set.contact_lost || set.contact_bad;
	bool in_range = false;

	emg_proc_features(&set.emg, s, e, &emg);
	mmg_proc_features(&set.mmg, out->rep.start_idx, out->rep.end_idx,
			  &mmg);
	rep_features_build(&set.feat, &out->rep, &emg, &mmg, out->feat);

	if (lost && out->rep.rep_num <= 2) {
		set.ref_bad = true;
	}
	out->model_version = m->version;
	out->reps_left = -1.0f;
	if (out->rep.rep_num >= FAIL_MODEL_MIN_REP && !lost) {
		out->reps_left = fail_model_predict(m, out->feat, &in_range);
	}
	/* EMG present: at least half the window, and not a flat line. */
	out->confident = m->version > 0 && in_range && !set.ref_bad &&
			 emg.n_samples >= (e - s) / 2u && emg.rms_uv > 1.0f;
	set.contact_lost = set.contact_bad;
}

bool sigproc_feed_imu(const int16_t (*frames)[6], size_t n,
		      struct sigproc_rep_result *out)
{
	bool done = false;

	for (size_t i = 0; i < n; i++) {
		struct rep_event ev;

		mmg_proc_sample(&set.mmg, frames[i][SIGPROC_AZ]);
		if (rep_detect_sample(&set.det, &frames[i][SIGPROC_GX], &ev)) {
			out->rep = ev;
			finish_rep(out);
			done = true;
		}
	}
	return done;
}
