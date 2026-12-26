#include <math.h>
#include <string.h>

#include "emg_proc.h"

#define EMG_DF ((float)EMG_FS_HZ / (float)EMG_SEG)
/* Envelope EMA per 20 ms step, time constant 100 ms: 1 - exp(-0.2). */
#define ENV_ALPHA 0.18126925f

/* Band b covers FFT bins [edge[b], edge[b+1]). */
static const uint8_t edge[EMG_BANDS + 1] = {
	3, 6, 8, 10, 13, 16, 19, 22, 25, 29, 33, 37, 41, 45, 51, 58
};
#define LO_BANDS_END 2    /* bands [0, 2)  = bins 3..7 */
#define HI_BANDS_BEGIN 4  /* bands [4, 13) = bins 13..44 */
#define HI_BANDS_END 13

void emg_proc_init(struct emg_proc *p, bool notch_on)
{
	float fs = (float)EMG_FS_HZ;

	memset(p, 0, sizeof(*p));
	p->notch_on = notch_on;
	sp_biquad_highpass(&p->hp[0], fs, 20.0f, SP_BUTTER4_Q1);
	sp_biquad_highpass(&p->hp[1], fs, 20.0f, SP_BUTTER4_Q2);
	sp_biquad_lowpass(&p->lp[0], fs, 450.0f, SP_BUTTER4_Q1);
	sp_biquad_lowpass(&p->lp[1], fs, 450.0f, SP_BUTTER4_Q2);
	sp_biquad_notch(&p->notch, fs, 60.0f, 30.0f);
}

void emg_proc_set_notch(struct emg_proc *p, bool on)
{
	if (on && !p->notch_on) {
		p->notch.z1 = 0.0f;
		p->notch.z2 = 0.0f;
	}
	p->notch_on = on;
}

static void do_segment(struct emg_proc *p)
{
	/* The oldest sample of the last EMG_SEG is at n % EMG_SEG. */
	for (int i = 0; i < EMG_SEG; i++) {
		float w = 0.5f - 0.5f * cosf(2.0f * SP_PI * (float)i /
					     (float)EMG_SEG);

		p->scratch[i] = w * p->hist[(p->n + (uint32_t)i) % EMG_SEG];
	}
	sp_rfft_power(p->scratch, EMG_SEG);
	for (int b = 0; b < EMG_BANDS; b++) {
		for (int k = edge[b]; k < edge[b + 1]; k++) {
			p->cur_band[b] += p->scratch[2 * k];
		}
	}
}

static void close_slot(struct emg_proc *p)
{
	struct emg_slot *s = &p->slot[(p->n / EMG_SLOT - 1u) % EMG_SLOTS];
	float total = 0.0f;

	for (int b = 0; b < EMG_BANDS; b++) {
		total += p->cur_band[b];
	}
	s->sum_sq = p->cur_sum_sq;
	s->power = total;
	s->n = EMG_SLOT;
	for (int b = 0; b < EMG_BANDS; b++) {
		float f = total > 0.0f ? p->cur_band[b] / total : 0.0f;

		s->band[b] = (uint16_t)(f * 65535.0f + 0.5f);
		p->cur_band[b] = 0.0f;
	}
	p->cur_sum_sq = 0.0f;
}

bool emg_proc_sample(struct emg_proc *p, int32_t raw, uint16_t *act)
{
	bool produced = false;
	float x;

	if (p->n == 0) {
		p->offset = raw; /* avoids a step from the electrode offset */
	}
	x = (float)(raw - p->offset) * EMG_UV_PER_LSB;
	x = sp_biquad_run(&p->hp[0], x);
	x = sp_biquad_run(&p->hp[1], x);
	x = sp_biquad_run(&p->lp[0], x);
	x = sp_biquad_run(&p->lp[1], x);
	if (p->notch_on) {
		x = sp_biquad_run(&p->notch, x);
	}
	p->last_uv = x;

	p->hist[p->n % EMG_SEG] = x;
	p->cur_sum_sq += x * x;
	p->env_acc += x * x;
	p->n++;

	if (p->n % EMG_ACT_DECIM == 0) {
		float ms = p->env_acc / (float)EMG_ACT_DECIM;
		float v;

		p->env_ms += ENV_ALPHA * (ms - p->env_ms);
		p->env_acc = 0.0f;
		v = sqrtf(p->env_ms) + 0.5f;
		*act = v >= 65535.0f ? UINT16_MAX : (uint16_t)v;
		produced = true;
	}
	if (p->n >= EMG_SEG && p->n % EMG_HOP == 0) {
		do_segment(p);
	}
	if (p->n % EMG_SLOT == 0) {
		close_slot(p);
	}
	return produced;
}

/* Spectrum-bin position (in Hz) of where band b starts. */
static float edge_hz(int b)
{
	return ((float)edge[b] - 0.5f) * EMG_DF;
}

void emg_proc_features(const struct emg_proc *p, uint32_t start, uint32_t end,
		       struct emg_feat *out)
{
	float band[EMG_BANDS] = {0.0f};
	float sum_sq = 0.0f, count = 0.0f;
	uint32_t open = p->n / EMG_SLOT; /* slot still being filled */
	uint32_t oldest = open > EMG_SLOTS ? open - EMG_SLOTS : 0;
	uint32_t m;

	memset(out, 0, sizeof(*out));
	if (end > p->n) {
		end = p->n;
	}
	if (start >= end) {
		return;
	}
	m = start / EMG_SLOT;
	if (m < oldest) {
		m = oldest;
	}
	for (; m <= (end - 1u) / EMG_SLOT; m++) {
		uint32_t lo = m * EMG_SLOT;
		uint32_t n = m == open ? p->n - lo : EMG_SLOT;
		uint32_t a = start > lo ? start : lo;
		uint32_t b = end < lo + n ? end : lo + n;
		float w;

		if (b <= a) {
			continue;
		}
		w = (float)(b - a) / (float)n;
		count += w * (float)n;
		if (m == open) {
			sum_sq += w * p->cur_sum_sq;
			for (int k = 0; k < EMG_BANDS; k++) {
				band[k] += w * p->cur_band[k];
			}
		} else {
			const struct emg_slot *s = &p->slot[m % EMG_SLOTS];

			sum_sq += w * s->sum_sq;
			for (int k = 0; k < EMG_BANDS; k++) {
				band[k] += w * s->power *
					   ((float)s->band[k] / 65535.0f);
			}
		}
	}
	if (count <= 0.0f) {
		return;
	}
	out->n_samples = (uint32_t)(count + 0.5f);
	out->rms_uv = sqrtf(sum_sq / count);

	float total = 0.0f, lo = 0.0f, hi = 0.0f, acc = 0.0f;

	for (int k = 0; k < EMG_BANDS; k++) {
		total += band[k];
		if (k < LO_BANDS_END) {
			lo += band[k];
		}
		if (k >= HI_BANDS_BEGIN && k < HI_BANDS_END) {
			hi += band[k];
		}
	}
	if (total <= 0.0f) {
		return;
	}
	/* Floor the denominator so a spectrum with no high band reads high. */
	out->lohi_ratio = lo / fmaxf(hi, 0.001f * total);
	for (int k = 0; k < EMG_BANDS; k++) {
		if (band[k] > 0.0f && acc + band[k] >= 0.5f * total) {
			float frac = (0.5f * total - acc) / band[k];

			out->mdf_hz = edge_hz(k) +
				      frac * (edge_hz(k + 1) - edge_hz(k));
			break;
		}
		acc += band[k];
	}
}
