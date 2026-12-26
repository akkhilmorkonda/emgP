#include <math.h>
#include <string.h>

#include "mmg_proc.h"

void mmg_proc_init(struct mmg_proc *p, float hp_hz)
{
	float fs = (float)MMG_FS_HZ;

	memset(p, 0, sizeof(*p));
	sp_biquad_highpass(&p->hp[0], fs, hp_hz, SP_BUTTER4_Q1);
	sp_biquad_highpass(&p->hp[1], fs, hp_hz, SP_BUTTER4_Q2);
	sp_biquad_lowpass(&p->lp[0], fs, 100.0f, SP_BUTTER4_Q1);
	sp_biquad_lowpass(&p->lp[1], fs, 100.0f, SP_BUTTER4_Q2);
}

static void do_segment(struct mmg_proc *p)
{
	float df = (float)MMG_FS_HZ / (float)MMG_SEG;

	for (int i = 0; i < MMG_SEG; i++) {
		float w = 0.5f - 0.5f * cosf(2.0f * SP_PI * (float)i /
					     (float)MMG_SEG);

		p->scratch[i] = w * p->hist[(p->n + (uint32_t)i) % MMG_SEG];
	}
	sp_rfft_power(p->scratch, MMG_SEG);
	for (int k = 1; k < MMG_SEG / 2; k++) {
		p->cur.p += p->scratch[2 * k];
		p->cur.fp += p->scratch[2 * k] * (float)k * df;
	}
}

void mmg_proc_sample(struct mmg_proc *p, int16_t az)
{
	float x;

	if (p->n == 0) {
		p->offset = az;
	}
	x = (float)((int32_t)az - p->offset) * MMG_MG_PER_LSB;
	x = sp_biquad_run(&p->hp[0], x);
	x = sp_biquad_run(&p->hp[1], x);
	x = sp_biquad_run(&p->lp[0], x);
	x = sp_biquad_run(&p->lp[1], x);
	p->last_mg = x;

	p->hist[p->n % MMG_SEG] = x;
	p->cur.sum_sq += x * x;
	p->n++;

	if (p->n >= MMG_SEG && p->n % MMG_HOP == 0) {
		do_segment(p);
	}
	if (p->n % MMG_SLOT == 0) {
		p->slot[(p->n / MMG_SLOT - 1u) % MMG_SLOTS] = p->cur;
		memset(&p->cur, 0, sizeof(p->cur));
	}
}

void mmg_proc_features(const struct mmg_proc *p, uint32_t start, uint32_t end,
		       struct mmg_feat *out)
{
	float sum_sq = 0.0f, pw = 0.0f, fp = 0.0f, count = 0.0f;
	uint32_t open = p->n / MMG_SLOT;
	uint32_t oldest = open > MMG_SLOTS ? open - MMG_SLOTS : 0;
	uint32_t m;

	memset(out, 0, sizeof(*out));
	if (end > p->n) {
		end = p->n;
	}
	if (start >= end) {
		return;
	}
	m = start / MMG_SLOT;
	if (m < oldest) {
		m = oldest;
	}
	for (; m <= (end - 1u) / MMG_SLOT; m++) {
		uint32_t lo = m * MMG_SLOT;
		uint32_t n = m == open ? p->n - lo : MMG_SLOT;
		uint32_t a = start > lo ? start : lo;
		uint32_t b = end < lo + n ? end : lo + n;
		const struct mmg_slot *s;
		float w;

		if (b <= a) {
			continue;
		}
		w = (float)(b - a) / (float)n;
		s = m == open ? &p->cur : &p->slot[m % MMG_SLOTS];
		count += w * (float)n;
		sum_sq += w * s->sum_sq;
		pw += w * s->p;
		fp += w * s->fp;
	}
	if (count <= 0.0f) {
		return;
	}
	out->n_samples = (uint32_t)(count + 0.5f);
	out->rms_mg = sqrtf(sum_sq / count);
	out->mnf_hz = pw > 0.0f ? fp / pw : 0.0f;
}
