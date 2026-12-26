#include <math.h>

#include "sp_dsp.h"

static void set_coeffs(struct sp_biquad *q, float b0, float b1, float b2,
		       float a0, float a1, float a2)
{
	q->b0 = b0 / a0;
	q->b1 = b1 / a0;
	q->b2 = b2 / a0;
	q->a1 = a1 / a0;
	q->a2 = a2 / a0;
	q->z1 = 0.0f;
	q->z2 = 0.0f;
}

void sp_biquad_lowpass(struct sp_biquad *q, float fs, float fc, float qf)
{
	float w = 2.0f * SP_PI * fc / fs;
	float c = cosf(w), al = sinf(w) / (2.0f * qf);

	set_coeffs(q, 0.5f * (1.0f - c), 1.0f - c, 0.5f * (1.0f - c),
		   1.0f + al, -2.0f * c, 1.0f - al);
}

void sp_biquad_highpass(struct sp_biquad *q, float fs, float fc, float qf)
{
	float w = 2.0f * SP_PI * fc / fs;
	float c = cosf(w), al = sinf(w) / (2.0f * qf);

	set_coeffs(q, 0.5f * (1.0f + c), -(1.0f + c), 0.5f * (1.0f + c),
		   1.0f + al, -2.0f * c, 1.0f - al);
}

void sp_biquad_notch(struct sp_biquad *q, float fs, float f0, float qf)
{
	float w = 2.0f * SP_PI * f0 / fs;
	float c = cosf(w), al = sinf(w) / (2.0f * qf);

	set_coeffs(q, 1.0f, -2.0f * c, 1.0f, 1.0f + al, -2.0f * c, 1.0f - al);
}

/* Iterative radix-2 complex FFT, m points stored as interleaved re/im. */
static void cfft(float *d, int m)
{
	for (int i = 1, j = 0; i < m; i++) {
		int bit = m >> 1;

		for (; j & bit; bit >>= 1) {
			j ^= bit;
		}
		j |= bit;
		if (i < j) {
			float tr = d[2 * i], ti = d[2 * i + 1];

			d[2 * i] = d[2 * j];
			d[2 * i + 1] = d[2 * j + 1];
			d[2 * j] = tr;
			d[2 * j + 1] = ti;
		}
	}
	for (int len = 2; len <= m; len <<= 1) {
		float step = -2.0f * SP_PI / (float)len;

		for (int j = 0; j < len / 2; j++) {
			float wr = cosf(step * (float)j);
			float wi = sinf(step * (float)j);

			for (int i = j; i < m; i += len) {
				int k = i + len / 2;
				float tr = d[2 * k] * wr - d[2 * k + 1] * wi;
				float ti = d[2 * k] * wi + d[2 * k + 1] * wr;

				d[2 * k] = d[2 * i] - tr;
				d[2 * k + 1] = d[2 * i + 1] - ti;
				d[2 * i] += tr;
				d[2 * i + 1] += ti;
			}
		}
	}
}

void sp_rfft_power(float *buf, int n)
{
	int m = n / 2;
	float dc;

	cfft(buf, m);
	dc = buf[0] + buf[1];
	buf[0] = dc * dc;
	/* Split the half-length complex result into the real-input spectrum. */
	for (int k = 1; k <= m / 2; k++) {
		int r = m - k;
		float er = 0.5f * (buf[2 * k] + buf[2 * r]);
		float ei = 0.5f * (buf[2 * k + 1] - buf[2 * r + 1]);
		float odr = 0.5f * (buf[2 * k + 1] + buf[2 * r + 1]);
		float odi = -0.5f * (buf[2 * k] - buf[2 * r]);
		float a = -2.0f * SP_PI * (float)k / (float)n;
		float wr = cosf(a), wi = sinf(a);
		float tr = odr * wr - odi * wi;
		float ti = odr * wi + odi * wr;

		buf[2 * r] = (er - tr) * (er - tr) + (ei - ti) * (ei - ti);
		buf[2 * k] = (er + tr) * (er + tr) + (ei + ti) * (ei + ti);
	}
}
