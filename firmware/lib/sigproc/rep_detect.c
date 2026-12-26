#include <math.h>
#include <string.h>

#include "rep_detect.h"

#define DT (1.0f / (float)REP_FS_HZ)
#define OFF_DPS 5.0f        /* below this the limb is still */
#define ON_DPS 12.0f        /* a movement must peak above this */
#define RUN_MIN_DEG 3.0f    /* shorter movements are noise */
#define REVERSE_DEG 8.0f    /* opposite travel that confirms a turnaround */
#define MIN_ROM_DEG 15.0f
#define BACK_FRACTION 0.7f
#define SETTLE_N (REP_FS_HZ * 3 / 10)
#define FIDGET_N (REP_FS_HZ)
#define ABANDON_N (REP_FS_HZ * 8)
#define LPF_DELAY_N 15u     /* 2nd-order Butterworth at 6 Hz */

static float dot(const float a[3], const float b[3])
{
	return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

static float norm(const float a[3])
{
	return sqrtf(dot(a, a));
}

static float cosine(const float a[3], const float b[3])
{
	float d = norm(a) * norm(b);

	return d > 0.0f ? dot(a, b) / d : 0.0f;
}

void rep_detect_init(struct rep_detect *d, bool lower_first)
{
	memset(d, 0, sizeof(*d));
	d->lower_first = lower_first;
	for (int i = 0; i < 3; i++) {
		sp_biquad_lowpass(&d->lpf[i], (float)REP_FS_HZ, 6.0f,
				  0.70710678f);
	}
}

static void phase_clear(struct rep_phase *p)
{
	memset(p, 0, sizeof(*p));
}

static void phase_add(struct rep_phase *p, const struct rep_phase *r)
{
	if (norm(p->vec) == 0.0f) {
		*p = *r;
		return;
	}
	for (int i = 0; i < 3; i++) {
		p->vec[i] += r->vec[i];
	}
	p->last = r->last;
	if (r->peak > p->peak) {
		p->peak = r->peak;
	}
}

static void run_finish(struct rep_detect *d)
{
	const struct rep_phase *r = &d->run;

	d->run_on = false;
	if (r->peak < ON_DPS || norm(r->vec) < RUN_MIN_DEG) {
		return;
	}
	if (d->returning) {
		if (cosine(r->vec, d->out.vec) < -0.5f) {
			phase_add(&d->back, r);
		}
		return;
	}
	/* Once the lift direction is known, ignore other movements. */
	if (d->ref_rom > 0.0f && cosine(r->vec, d->ref) < 0.5f) {
		return;
	}
	if (norm(d->out.vec) == 0.0f || cosine(r->vec, d->out.vec) > 0.5f) {
		phase_add(&d->out, r);
	} else if (norm(d->out.vec) < MIN_ROM_DEG) {
		d->out = *r;
	}
}

/*
 * A movement is seen only while above OFF_DPS. Assuming its speed starts and
 * ends on a ramp like a half-sine, this many samples are missing at each end.
 */
static uint32_t edge_n(const struct rep_phase *p)
{
	float len = (float)(p->last + 1u - p->start);

	return (uint32_t)(len * OFF_DPS / (SP_PI * p->peak) + 0.5f);
}

/* Close the rep if it is a real one; always returns to waiting. */
static bool emit(struct rep_detect *d, struct rep_event *ev)
{
	const struct rep_phase *lift = d->lower_first ? &d->back : &d->out;
	const struct rep_phase *lower = d->lower_first ? &d->out : &d->back;
	float rom = norm(lift->vec);
	bool ok = rom >= MIN_ROM_DEG && rom >= 0.6f * d->ref_rom;

	if (ok) {
		uint32_t eo = edge_n(&d->out), eb = edge_n(&d->back);
		uint32_t s = d->out.start > eo ? d->out.start - eo : 0;
		uint32_t e = d->back.last + 1u + eb;
		uint32_t gap = d->back.start > d->out.last ?
			d->back.start - d->out.last - 1u : 0;

		if (d->count == 0) {
			float n = norm(d->out.vec);

			for (int i = 0; i < 3; i++) {
				d->ref[i] = d->out.vec[i] / n;
			}
			d->ref_rom = rom;
		}
		ev->rep_num = ++d->count;
		ev->start_idx = s > LPF_DELAY_N ? s - LPF_DELAY_N : 0;
		ev->end_idx = e > LPF_DELAY_N ? e - LPF_DELAY_N : 0;
		ev->lift_s = (float)(lift->last + 1u - lift->start +
				     2u * edge_n(lift)) * DT;
		ev->lower_s = (float)(lower->last + 1u - lower->start +
				      2u * edge_n(lower)) * DT;
		ev->pause_s = gap > eo + eb ? (float)(gap - eo - eb) * DT : 0.0f;
		ev->peak_dps = lift->peak;
		ev->mean_dps = rom / ev->lift_s;
		ev->rom_deg = rom;
	}
	d->returning = false;
	phase_clear(&d->out);
	phase_clear(&d->back);
	return ok;
}

static bool advance(struct rep_detect *d, struct rep_event *ev)
{
	bool live = d->run_on && d->run.peak >= ON_DPS;
	float run_deg = live ? norm(d->run.vec) : 0.0f;

	if (!d->returning) {
		float out_deg = norm(d->out.vec);

		if (out_deg >= MIN_ROM_DEG && run_deg >= REVERSE_DEG &&
		    cosine(d->run.vec, d->out.vec) < -0.5f) {
			d->returning = true;
		} else if (!d->run_on && out_deg > 0.0f) {
			uint32_t idle = d->n - d->out.last;

			if (idle > ABANDON_N ||
			    (out_deg < MIN_ROM_DEG && idle > FIDGET_N)) {
				phase_clear(&d->out);
			}
		}
		return false;
	}

	float need = BACK_FRACTION * norm(d->out.vec);
	float back_deg = norm(d->back.vec);

	if (run_deg >= REVERSE_DEG && cosine(d->run.vec, d->out.vec) > 0.5f) {
		/* Moving the first way again: next rep, or a slip back. */
		if (back_deg >= need) {
			return emit(d, ev);
		}
		if (back_deg > 0.0f) {
			phase_add(&d->out, &d->back);
			phase_clear(&d->back);
		}
		d->returning = false;
		return false;
	}
	if (!d->run_on && back_deg > 0.0f) {
		uint32_t idle = d->n - d->back.last;

		if (back_deg >= need && idle >= SETTLE_N) {
			return emit(d, ev);
		}
		if (idle > ABANDON_N) {
			d->returning = false;
			phase_clear(&d->out);
			phase_clear(&d->back);
		}
	}
	return false;
}

bool rep_detect_sample(struct rep_detect *d, const int16_t gyro[3],
		       struct rep_event *ev)
{
	float w[3], mag;
	bool done;

	for (int i = 0; i < 3; i++) {
		w[i] = sp_biquad_run(&d->lpf[i],
				     (float)gyro[i] / REP_GYRO_LSB_PER_DPS);
	}
	mag = norm(w);

	/* A movement ends when the limb stops or reverses. */
	if (d->run_on && (mag < OFF_DPS || dot(w, d->run.vec) < 0.0f)) {
		run_finish(d);
	}
	if (mag >= OFF_DPS) {
		if (!d->run_on) {
			d->run_on = true;
			phase_clear(&d->run);
			d->run.start = d->n;
		}
		for (int i = 0; i < 3; i++) {
			d->run.vec[i] += w[i] * DT;
		}
		d->run.last = d->n;
		if (mag > d->run.peak) {
			d->run.peak = mag;
		}
	}
	done = advance(d, ev);
	d->n++;
	return done;
}
