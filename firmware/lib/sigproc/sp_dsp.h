/* Small float32 DSP helpers shared by the EMG, MMG and rep-detector modules. */
#ifndef SP_DSP_H
#define SP_DSP_H

#define SP_PI 3.14159265358979f

/* Direct form II transposed biquad, a0 normalised to 1. */
struct sp_biquad {
	float b0, b1, b2, a1, a2;
	float z1, z2;
};

/* RBJ cookbook designs; each also clears the filter state. */
void sp_biquad_lowpass(struct sp_biquad *q, float fs, float fc, float qf);
void sp_biquad_highpass(struct sp_biquad *q, float fs, float fc, float qf);
void sp_biquad_notch(struct sp_biquad *q, float fs, float f0, float qf);

/* Q values of the two sections of a 4th-order Butterworth filter. */
#define SP_BUTTER4_Q1 0.54119610f
#define SP_BUTTER4_Q2 1.30656296f

static inline float sp_biquad_run(struct sp_biquad *q, float x)
{
	float y = q->b0 * x + q->z1;

	q->z1 = q->b1 * x - q->a1 * y + q->z2;
	q->z2 = q->b2 * x - q->a2 * y;
	return y;
}

/*
 * In-place power spectrum of n real samples (n a power of two, >= 8).
 * On return buf[2*k] holds |X[k]|^2 for k = 0 .. n/2-1; odd entries are junk.
 */
void sp_rfft_power(float *buf, int n);

#endif
