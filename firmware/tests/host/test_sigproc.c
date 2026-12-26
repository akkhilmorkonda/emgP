/* Host tests for lib/sigproc with synthetic signals. */
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sigproc.h"

#define TAU 6.28318530717959f
#define COUNTS_PER_UV (1.0f / EMG_UV_PER_LSB)

static int failures;
static int checks_bad; /* failed checks in the running test */

#define CHECK(cond, ...)                                              \
	do {                                                          \
		if (!(cond)) {                                        \
			checks_bad++;                                 \
			printf("  check failed (line %d): ", __LINE__); \
			printf(__VA_ARGS__);                          \
			printf("\n");                                 \
		}                                                     \
	} while (0)

static void run(const char *name, void (*fn)(void))
{
	checks_bad = 0;
	fn();
	printf("%s %s\n", checks_bad ? "FAIL" : "PASS", name);
	failures += checks_bad != 0;
}

#define D(x) ((double)(x))

/* ---- deterministic noise ---- */

static uint32_t rng = 12345u;

static float frand(void) /* 0..1 */
{
	rng ^= rng << 13;
	rng ^= rng >> 17;
	rng ^= rng << 5;
	return (float)(rng >> 8) / 16777216.0f;
}

/* Flat band-limited noise: many sinusoids with random phase. */
#define TONES 48
struct band_noise {
	float ph[TONES], step[TONES], amp;
};

static void band_init(struct band_noise *b, float f1, float f2, float rms,
		      float fs)
{
	for (int i = 0; i < TONES; i++) {
		float f = f1 + (f2 - f1) * ((float)i + frand()) / (float)TONES;

		b->ph[i] = TAU * frand();
		b->step[i] = TAU * f / fs;
	}
	b->amp = rms * sqrtf(2.0f / (float)TONES);
}

static float band_next(struct band_noise *b)
{
	float s = 0.0f;

	for (int i = 0; i < TONES; i++) {
		s += sinf(b->ph[i]);
		b->ph[i] += b->step[i];
		if (b->ph[i] > TAU) {
			b->ph[i] -= TAU;
		}
	}
	return b->amp * s;
}

static int32_t to_counts(float uv)
{
	return (int32_t)lrintf(uv * COUNTS_PER_UV);
}

/* ---- filters ---- */

static float emg_gain_db(float f, bool notch)
{
	static struct emg_proc p;
	float ph = 0.0f, in = 0.0f, out = 0.0f;

	emg_proc_init(&p, notch);
	for (int i = 0; i < 4 * EMG_FS_HZ; i++) {
		uint16_t act;
		float x = 1000.0f * sinf(ph);

		ph += TAU * f / (float)EMG_FS_HZ;
		if (ph > TAU) {
			ph -= TAU;
		}
		/* A 200 mV electrode offset must not matter. */
		emg_proc_sample(&p, to_counts(x) + 4000000, &act);
		if (i >= 2 * EMG_FS_HZ) {
			in += x * x;
			out += p.last_uv * p.last_uv;
		}
	}
	return 10.0f * log10f(out / in + 1e-20f);
}

static void test_emg_gain(void)
{
	static const float f[] = {5.0f, 20.0f, 100.0f, 300.0f, 450.0f, 700.0f};
	static const float lo[] = {-200.0f, -4.0f, -0.5f, -0.5f, -4.0f, -200.0f};
	static const float hi[] = {-40.0f, -2.0f, 0.3f, 0.3f, -2.0f, -25.0f};

	for (int i = 0; i < 6; i++) {
		float g = emg_gain_db(f[i], false);

		printf("  EMG gain %4.0f Hz: %7.2f dB\n", D(f[i]), D(g));
		CHECK(g >= lo[i] && g <= hi[i], "gain at %.0f Hz = %.2f dB",
		      D(f[i]), D(g));
	}
}

static void test_notch(void)
{
	float on = emg_gain_db(60.0f, true), off = emg_gain_db(60.0f, false);
	float side = emg_gain_db(100.0f, true);

	printf("  60 Hz: notch on %.1f dB, off %.2f dB; 100 Hz with notch %.2f dB\n",
	       D(on), D(off), D(side));
	CHECK(on < -30.0f, "notch depth %.1f dB", D(on));
	CHECK(off > -0.5f, "notch off still attenuates: %.2f dB", D(off));
	CHECK(side > -0.5f, "notch too wide: %.2f dB", D(side));
}

static void test_mmg_band(void)
{
	static const float f[] = {1.0f, 5.0f, 30.0f, 100.0f, 160.0f};
	static const float lo[] = {-200.0f, -4.0f, -0.5f, -4.0f, -200.0f};
	static const float hi[] = {-50.0f, -2.0f, 0.3f, -2.0f, -18.0f};
	static struct mmg_proc p;

	for (int k = 0; k < 5; k++) {
		float ph = 0.0f, in = 0.0f, out = 0.0f, g;
		struct mmg_feat ft;

		mmg_proc_init(&p, 5.0f);
		for (int i = 0; i < 12 * MMG_FS_HZ; i++) {
			float mg = 100.0f * sinf(ph);
			int16_t az = (int16_t)(4096 + lrintf(mg / MMG_MG_PER_LSB));

			ph += TAU * f[k] / (float)MMG_FS_HZ;
			if (ph > TAU) {
				ph -= TAU;
			}
			mmg_proc_sample(&p, az);
			if (i >= 4 * MMG_FS_HZ) {
				in += mg * mg;
				out += p.last_mg * p.last_mg;
			}
		}
		g = 10.0f * log10f(out / in + 1e-20f);
		mmg_proc_features(&p, 4 * MMG_FS_HZ, 12 * MMG_FS_HZ, &ft);
		printf("  MMG %5.1f Hz: %7.2f dB, rms %.1f mg, mean freq %.1f Hz\n",
		       D(f[k]), D(g), D(ft.rms_mg), D(ft.mnf_hz));
		CHECK(g >= lo[k] && g <= hi[k], "MMG gain at %.0f Hz = %.2f dB",
		      D(f[k]), D(g));
		if (f[k] == 30.0f) {
			CHECK(fabsf(ft.mnf_hz - 30.0f) < 2.0f, "mnf %.1f",
			      D(ft.mnf_hz));
			CHECK(fabsf(ft.rms_mg - 70.7f) < 3.0f, "rms %.1f",
			      D(ft.rms_mg));
		}
	}
}

/* ---- envelope and EMG features ---- */

static void test_envelope(void)
{
	static struct emg_proc p;
	struct band_noise b;
	float steady = 0.0f, quiet = 0.0f, sxy = 0.0f, sx = 0.0f, sy = 0.0f;
	float sxx = 0.0f, syy = 0.0f, corr;
	int ns = 0, nq = 0, n = 0;
	uint16_t act, last = 0;

	band_init(&b, 50.0f, 250.0f, 200.0f, (float)EMG_FS_HZ);
	emg_proc_init(&p, true);
	/* 0-1 s quiet, 1-3 s burst, 3-4 s quiet, 4-10 s 0.5 Hz modulation. */
	for (int i = 0; i < 10 * EMG_FS_HZ; i++) {
		float t = (float)i / (float)EMG_FS_HZ;
		float a = (t >= 1.0f && t < 3.0f) ? 1.0f : 0.02f;

		if (t >= 4.0f) {
			a = 0.55f - 0.45f * cosf(TAU * 0.5f * (t - 4.0f));
		}
		if (!emg_proc_sample(&p, to_counts(a * band_next(&b)), &act)) {
			continue;
		}
		CHECK(i % EMG_ACT_DECIM == EMG_ACT_DECIM - 1, "rate at %d", i);
		if (t > 1.5f && t < 3.0f) {
			steady += (float)act;
			ns++;
		} else if (t > 3.6f && t < 4.0f) {
			quiet += (float)act;
			nq++;
		} else if (t > 4.5f) {
			/* compare with the amplitude 100 ms earlier (lag) */
			float x = 0.55f -
				  0.45f * cosf(TAU * 0.5f * (t - 4.1f));
			float y = (float)act;

			sx += x;
			sy += y;
			sxx += x * x;
			syy += y * y;
			sxy += x * y;
			n++;
		}
		last = act;
	}
	(void)last;
	steady /= (float)ns;
	quiet /= (float)nq;
	corr = ((float)n * sxy - sx * sy) /
	       sqrtf(((float)n * sxx - sx * sx) * ((float)n * syy - sy * sy));
	printf("  burst %.0f uV (true 200), after burst %.0f uV, AM correlation %.3f\n",
	       D(steady), D(quiet), D(corr));
	CHECK(fabsf(steady - 200.0f) < 30.0f, "burst level %.1f", D(steady));
	CHECK(quiet < 20.0f, "quiet level %.1f", D(quiet));
	CHECK(corr > 0.95f, "correlation %.3f", D(corr));

	/* Saturation. */
	emg_proc_init(&p, false);
	float ph = 0.0f;

	for (int i = 0; i < EMG_FS_HZ; i++) {
		int32_t c = (int32_t)(8000000.0f * sinf(ph));

		ph += TAU * 100.0f / (float)EMG_FS_HZ;
		if (emg_proc_sample(&p, c, &act)) {
			last = act;
		}
	}
	CHECK(last == UINT16_MAX, "saturation gave %u", (unsigned)last);
}

static struct emg_feat noise_feat(float f1, float f2)
{
	static struct emg_proc p;
	struct band_noise b;
	struct emg_feat ft;
	uint16_t act;

	band_init(&b, f1, f2, 150.0f, (float)EMG_FS_HZ);
	emg_proc_init(&p, true);
	for (int i = 0; i < 14 * EMG_FS_HZ; i++) {
		emg_proc_sample(&p, to_counts(band_next(&b)), &act);
	}
	/* a 3 s window that does not fall on slot edges */
	emg_proc_features(&p, 9 * EMG_FS_HZ + 77, 12 * EMG_FS_HZ + 131, &ft);
	return ft;
}

static void test_median_freq(void)
{
	struct emg_feat lo = noise_feat(70.0f, 130.0f);
	struct emg_feat hi = noise_feat(160.0f, 280.0f);
	struct emg_feat low_band = noise_feat(25.0f, 55.0f);

	printf("  MDF %.1f Hz (true 100), %.1f Hz (true 220); rms %.1f, %.1f uV (true 150)\n",
	       D(lo.mdf_hz), D(hi.mdf_hz), D(lo.rms_uv), D(hi.rms_uv));
	printf("  low/high ratio: 100 Hz noise %.3f, 220 Hz noise %.3f, 40 Hz noise %.1f\n",
	       D(lo.lohi_ratio), D(hi.lohi_ratio), D(low_band.lohi_ratio));
	CHECK(hi.mdf_hz > lo.mdf_hz + 80.0f, "MDF did not move");
	CHECK(fabsf(lo.mdf_hz - 100.0f) < 15.0f, "low MDF %.1f", D(lo.mdf_hz));
	CHECK(fabsf(hi.mdf_hz - 220.0f) < 33.0f, "high MDF %.1f", D(hi.mdf_hz));
	CHECK(fabsf(lo.rms_uv - 150.0f) < 20.0f, "rms %.1f", D(lo.rms_uv));
	CHECK(low_band.lohi_ratio > 10.0f * lo.lohi_ratio, "ratio");
}

/* ---- synthetic movement ---- */

#define MAX_FRAMES (200 * REP_FS_HZ)
static int16_t imu[MAX_FRAMES][6];
static size_t n_frames;

static const float axis[3] = {0.64f, -0.48f, 0.60f}; /* unit, tilted */

static void add_frame(float dps)
{
	if (n_frames >= MAX_FRAMES) {
		abort();
	}
	for (int i = 0; i < 3; i++) {
		float v = dps * axis[i] + 1.5f * (frand() - 0.5f);

		imu[n_frames][i] = (int16_t)lrintf(v * REP_GYRO_LSB_PER_DPS);
	}
	imu[n_frames][SIGPROC_AX] = 200;
	imu[n_frames][SIGPROC_AY] = -300;
	imu[n_frames][SIGPROC_AZ] = (int16_t)(4096 + lrintf(60.0f * (frand() - 0.5f)));
	n_frames++;
}

/* Half-sine angular speed covering `deg` in `sec`. */
static void add_move(float deg, float sec)
{
	int n = (int)(sec * (float)REP_FS_HZ);
	float peak = deg * TAU / (4.0f * sec);

	for (int i = 0; i < n; i++) {
		add_frame(peak * sinf(0.5f * TAU * ((float)i + 0.5f) / (float)n));
	}
}

/* A pause with tremor and one small twitch out and back. */
static void add_rest(float sec)
{
	int n = (int)(sec * (float)REP_FS_HZ);

	for (int i = 0; i < n; i++) {
		float t = (float)i / (float)REP_FS_HZ;
		float v = 4.0f * sinf(TAU * 7.0f * t) * frand();

		if (sec > 0.6f && i >= n / 3 && i < n / 3 + 120) {
			/* 0.3 s twitch, about +2.9 then -2.9 degrees */
			v += 30.0f * sinf(TAU * (float)(i - n / 3) / 120.0f);
		}
		add_frame(v);
	}
}

struct truth {
	float lift, lower, pause;
};

static int detect(bool lower_first, struct rep_event *ev, int max)
{
	static struct rep_detect d;
	int got = 0;

	rep_detect_init(&d, lower_first);
	for (size_t i = 0; i < n_frames; i++) {
		struct rep_event e;

		if (rep_detect_sample(&d, imu[i], &e) && got < max) {
			ev[got++] = e;
		}
	}
	return got;
}

static bool within(float got, float want, float frac)
{
	return fabsf(got - want) <= frac * want;
}

static void check_reps(const struct rep_event *ev, int got,
		       const struct truth *t, int n, float rom)
{
	CHECK(got == n, "counted %d reps, want %d", got, n);
	for (int i = 0; i < got && i < n; i++) {
		const struct rep_event *e = &ev[i];

		printf("  rep %u: lift %.2f (%.2f) lower %.2f (%.2f) pause %.2f (%.2f) rom %.1f peak %.0f dps\n",
		       (unsigned)e->rep_num, D(e->lift_s), D(t[i].lift),
		       D(e->lower_s), D(t[i].lower), D(e->pause_s),
		       D(t[i].pause), D(e->rom_deg), D(e->peak_dps));
		CHECK(within(e->lift_s, t[i].lift, 0.10f), "lift time rep %d", i + 1);
		CHECK(within(e->lower_s, t[i].lower, 0.10f), "lower time rep %d", i + 1);
		/* 10 %, or 100 ms where the pause is very short */
		CHECK(fabsf(e->pause_s - t[i].pause) <=
		      fmaxf(0.10f * t[i].pause, 0.10f), "pause rep %d", i + 1);
		CHECK(within(e->rom_deg, rom, 0.10f), "rom rep %d", i + 1);
		CHECK(e->end_idx > e->start_idx, "indices rep %d", i + 1);
	}
}

static void test_rep_counting(void)
{
	static const struct truth t[8] = {
		{0.6f, 0.7f, 0.3f}, {0.8f, 1.0f, 0.5f}, {1.0f, 1.2f, 0.4f},
		{1.2f, 1.5f, 0.8f}, {1.5f, 1.6f, 0.5f}, {2.0f, 1.8f, 1.0f},
		{2.5f, 2.0f, 0.6f}, {3.0f, 2.2f, 0.8f}
	};
	struct rep_event ev[16];
	uint32_t first_start = 0;

	n_frames = 0;
	add_rest(3.0f);
	for (int i = 0; i < 8; i++) {
		if (i == 0) {
			first_start = (uint32_t)n_frames;
		}
		add_move(60.0f, t[i].lift);
		add_rest(t[i].pause);
		add_move(-60.0f, t[i].lower);
		add_rest(1.2f);
	}
	add_rest(2.0f);
	int got = detect(false, ev, 16);

	check_reps(ev, got, t, 8, 60.0f);
	CHECK(got > 0 && labs((long)ev[0].start_idx - (long)first_start) < 30,
	      "start index %lu vs %lu", (unsigned long)ev[0].start_idx,
	      (unsigned long)first_start);
}

static void test_rep_variants(void)
{
	struct truth t[5];
	struct rep_event ev[16];
	int got;

	/* Touch and go: no pauses at all. */
	n_frames = 0;
	add_rest(1.0f);
	for (int i = 0; i < 5; i++) {
		add_move(55.0f, 1.0f);
		add_move(-55.0f, 1.2f);
		t[i].lift = 1.0f;
		t[i].lower = 1.2f;
		t[i].pause = 0.0f;
	}
	add_rest(2.0f);
	got = detect(false, ev, 16);
	printf("  touch and go:\n");
	check_reps(ev, got, t, 5, 55.0f);

	/* Lower-first ordering. */
	n_frames = 0;
	add_rest(1.0f);
	for (int i = 0; i < 4; i++) {
		add_move(-55.0f, 2.0f); /* lower */
		add_rest(0.5f);
		add_move(55.0f, 1.0f);  /* lift */
		add_rest(1.0f);
		t[i].lift = 1.0f;
		t[i].lower = 2.0f;
		t[i].pause = 0.5f;
	}
	got = detect(true, ev, 16);
	printf("  lower first:\n");
	check_reps(ev, got, t, 4, 55.0f);

	/* Sticking point in rep 3, then a failed 4th press that sinks back. */
	n_frames = 0;
	add_rest(1.0f);
	for (int i = 0; i < 2; i++) {
		add_move(60.0f, 1.0f);
		add_rest(0.4f);
		add_move(-60.0f, 1.2f);
		add_rest(1.0f);
	}
	add_move(35.0f, 1.0f);
	add_rest(0.5f);
	add_move(25.0f, 0.8f);
	add_rest(0.4f);
	add_move(-60.0f, 1.2f);
	add_rest(1.0f);
	add_move(25.0f, 1.5f);
	add_rest(0.3f);
	add_move(-25.0f, 1.0f);
	add_rest(3.0f);
	got = detect(false, ev, 16);
	CHECK(got == 3, "sticking/failed set counted %d, want 3", got);
	if (got == 3) {
		printf("  sticking rep: lift %.2f s (true 2.3) rom %.1f\n",
		       D(ev[2].lift_s), D(ev[2].rom_deg));
		CHECK(within(ev[2].lift_s, 2.3f, 0.10f), "sticking lift time");
		CHECK(within(ev[2].rom_deg, 60.0f, 0.10f), "sticking rom");
	}

	/* Fidgets only: no reps. */
	n_frames = 0;
	for (int i = 0; i < 10; i++) {
		add_rest(1.5f);
		add_move(8.0f, 0.4f);
		add_rest(0.3f);
		add_move(-8.0f, 0.4f);
	}
	got = detect(false, ev, 16);
	CHECK(got == 0, "fidgets counted as %d reps", got);
}

/* ---- model ---- */

static void put_le(uint8_t *p, uint32_t v, int bytes)
{
	for (int i = 0; i < bytes; i++) {
		p[i] = (uint8_t)(v >> (8 * i));
	}
}

static void put_f(uint8_t *p, float f)
{
	uint32_t u;

	memcpy(&u, &f, sizeof(u));
	put_le(p, u, 4);
}

static void seal(uint8_t *b)
{
	put_le(b + FAIL_MODEL_BLOB_LEN - 4,
	       fail_model_crc32(b, FAIL_MODEL_BLOB_LEN - 4), 4);
}

static void make_blob(uint8_t *b, uint16_t version, float bias, const float *w)
{
	put_le(b, version, 2);
	put_le(b + 2, REP_FEAT_COUNT, 2);
	put_f(b + 4, bias);
	for (int i = 0; i < REP_FEAT_COUNT; i++) {
		put_f(b + 8 + 4 * i, w[i]);
		put_f(b + 100 + 4 * i, 0.0f);
		put_f(b + 192 + 4 * i, 1.0f);
	}
	seal(b);
}

static void test_model_blob(void)
{
	uint8_t blob[FAIL_MODEL_BLOB_LEN + 1], bad[FAIL_MODEL_BLOB_LEN + 1];
	float w[REP_FEAT_COUNT] = {0.0f}, x[REP_FEAT_COUNT] = {0.0f};
	bool in_range;

	fail_model_reset();
	CHECK(FAIL_MODEL_BLOB_LEN == 288, "blob len %d", FAIL_MODEL_BLOB_LEN);
	CHECK(fail_model_crc32((const uint8_t *)"123456789", 9) == 0xCBF43926u,
	      "crc32 check value");
	CHECK(fail_model_active()->version == 0, "default version");

	w[F_LIFT_S] = -2.0f;
	w[F_REP_NUM] = -0.5f;
	make_blob(blob, 7, 12.0f, w);
	blob[FAIL_MODEL_BLOB_LEN] = 0;

	memcpy(bad, blob, sizeof(blob));
	bad[40] ^= 1;
	CHECK(fail_model_load(bad, FAIL_MODEL_BLOB_LEN) == FAIL_MODEL_ERR_CRC,
	      "corrupted payload accepted");
	memcpy(bad, blob, sizeof(blob));
	bad[FAIL_MODEL_BLOB_LEN - 1] ^= 0x80;
	CHECK(fail_model_load(bad, FAIL_MODEL_BLOB_LEN) == FAIL_MODEL_ERR_CRC,
	      "corrupted CRC accepted");
	CHECK(fail_model_load(blob, FAIL_MODEL_BLOB_LEN - 1) == FAIL_MODEL_ERR_LEN,
	      "short accepted");
	CHECK(fail_model_load(blob, FAIL_MODEL_BLOB_LEN + 1) == FAIL_MODEL_ERR_LEN,
	      "long accepted");
	CHECK(fail_model_load(NULL, 0) == FAIL_MODEL_ERR_LEN, "NULL accepted");
	memcpy(bad, blob, sizeof(blob));
	put_le(bad + 2, 22, 2);
	seal(bad);
	CHECK(fail_model_load(bad, FAIL_MODEL_BLOB_LEN) == FAIL_MODEL_ERR_NFEAT,
	      "n_feat accepted");
	memcpy(bad, blob, sizeof(blob));
	put_f(bad + 192 + 4 * 22, 0.0f);
	seal(bad);
	CHECK(fail_model_load(bad, FAIL_MODEL_BLOB_LEN) == FAIL_MODEL_ERR_VALUE,
	      "zero scale accepted");
	memcpy(bad, blob, sizeof(blob));
	put_le(bad + 8, 0x7FC00000u, 4);
	seal(bad);
	CHECK(fail_model_load(bad, FAIL_MODEL_BLOB_LEN) == FAIL_MODEL_ERR_VALUE,
	      "NaN accepted");
	CHECK(fail_model_active()->version == 0, "bad blob changed the model");

	CHECK(fail_model_load(blob, FAIL_MODEL_BLOB_LEN) == FAIL_MODEL_OK,
	      "good blob rejected");
	CHECK(fail_model_active()->version == 7, "version");
	CHECK(fail_model_active()->bias == 12.0f &&
	      fail_model_active()->w[F_LIFT_S] == -2.0f, "weights");
	x[F_LIFT_S] = 2.0f;
	x[F_REP_NUM] = 4.0f;
	float y = fail_model_predict(fail_model_active(), x, &in_range);

	CHECK(fabsf(y - 6.0f) < 1e-4f && in_range, "predict %.3f", D(y));
	CHECK(fail_model_load(bad, FAIL_MODEL_BLOB_LEN) != FAIL_MODEL_OK &&
	      fail_model_active()->version == 7, "bad blob replaced a good one");
	fail_model_reset();
}

/* ---- full set ---- */

#define SET_REPS 8
#define EMG_MAX (100 * EMG_FS_HZ)
static int32_t emg[EMG_MAX];

/* Lifts slow from 0.9 to 2.5 s; EMG band falls from about 160 to 80 Hz. */
static void make_set(void)
{
	static struct band_noise b;
	size_t n_emg = 0;

	n_frames = 0;
	add_rest(2.0f);
	for (int i = 0; i <= SET_REPS; i++) {
		float k = (float)i / (float)(SET_REPS - 1);
		float fc = 160.0f - 80.0f * k;

		if (i < SET_REPS) {
			add_move(60.0f, 0.9f + 1.6f * k * k);
			add_rest(0.4f);
			add_move(-60.0f, 1.3f);
			add_rest(1.0f);
		} else {
			add_rest(1.0f);
		}
		band_init(&b, 0.6f * fc, 1.4f * fc, 200.0f + 100.0f * k,
			  (float)EMG_FS_HZ);
		while (n_emg < 5u * n_frames && n_emg < EMG_MAX) {
			emg[n_emg++] = to_counts(band_next(&b));
		}
	}
}

/* Feed the set the way the firmware would: 40 ms of EMG, then of IMU. */
static int play_set(struct sigproc_rep_result *res, int max, int lose_at_rep)
{
	int got = 0;
	size_t acts = 0;

	sigproc_set_begin();
	for (size_t i = 0; i + 16 <= n_frames; i += 16) {
		struct sigproc_rep_result r;

		for (int blk = 0; blk < 4; blk++) {
			uint16_t act[2];
			size_t n = sigproc_feed_emg(&emg[5 * i + 20 * (size_t)blk],
						    20, act, 2);

			CHECK(n <= 1, "activation count %zu", n);
			acts += n;
		}
		if (lose_at_rep && got == lose_at_rep - 1 && i % 800 == 0) {
			sigproc_set_contact(false);
			sigproc_set_contact(true);
		}
		if (sigproc_feed_imu((const int16_t (*)[6])&imu[i], 16, &r) &&
		    got < max) {
			res[got++] = r;
		}
	}
	size_t want = (n_frames / 16 * 16) * 5 / EMG_ACT_DECIM;

	CHECK(acts == want, "activation values %zu, want %zu", acts, want);
	return got;
}

static void print_res(const struct sigproc_rep_result *r, int got)
{
	for (int i = 0; i < got; i++) {
		printf("  rep %u: lift %.2f s, mdf %.0f Hz, rms %.0f uV, left %.2f, confident %d\n",
		       (unsigned)r[i].rep.rep_num, D(r[i].feat[F_LIFT_S]),
		       D(r[i].feat[F_EMG_MDF_HZ]), D(r[i].feat[F_EMG_RMS_UV]),
		       D(r[i].reps_left), r[i].confident);
	}
}

static void test_full_set(void)
{
	static struct sigproc_rep_result r[16];
	uint8_t blob[FAIL_MODEL_BLOB_LEN];
	float w[REP_FEAT_COUNT] = {0.0f};
	int got;

	fail_model_reset();
	sigproc_configure(NULL);
	make_set();

	printf("  built-in model:\n");
	got = play_set(r, 16, 0);
	print_res(r, got);
	CHECK(got == SET_REPS, "reps %d", got);
	CHECK(r[0].reps_left == -1.0f && r[1].reps_left == -1.0f,
	      "prediction before rep 3");
	for (int i = 2; i < got; i++) {
		CHECK(r[i].reps_left >= 0.0f, "no prediction at rep %d", i + 1);
		CHECK(!r[i].confident, "built-in model claims confidence");
		if (i > 2) {
			CHECK(r[i].reps_left < r[i - 1].reps_left,
			      "reps left did not fall at rep %d", i + 1);
		}
	}
	CHECK(r[got - 1].feat[F_EMG_MDF_HZ] < 0.65f * r[0].feat[F_EMG_MDF_HZ],
	      "MDF did not fall");
	CHECK(r[0].feat[F_D_LIFT_S] == 0.0f, "rep 1 trend not zero");
	float ref = 0.5f * (r[0].feat[F_MEAN_DPS] + r[1].feat[F_MEAN_DPS]);

	CHECK(fabsf(r[1].feat[F_D_MEAN_DPS] -
		    (r[1].feat[F_MEAN_DPS] - ref) / ref) < 1e-4f,
	      "rep 2 trend");

	/* An EMG + motion model, as uploaded by the phone. */
	w[F_D_EMG_MDF] = 8.0f;
	w[F_D_MEAN_DPS] = 4.0f;
	make_blob(blob, 2, 8.0f, w);
	CHECK(fail_model_load(blob, sizeof(blob)) == FAIL_MODEL_OK, "load");
	printf("  uploaded model:\n");
	got = play_set(r, 16, 0);
	print_res(r, got);
	CHECK(got == SET_REPS, "reps %d", got);
	for (int i = 2; i < got; i++) {
		CHECK(r[i].confident && r[i].model_version == 2,
		      "rep %d not confident", i + 1);
		CHECK(r[i].reps_left < r[i - 1].reps_left || i == 2,
		      "reps left did not fall at rep %d", i + 1);
	}

	/* Contact lost during rep 4: none for that rep, back afterwards. */
	got = play_set(r, 16, 4);
	CHECK(got == SET_REPS && r[3].reps_left == -1.0f && !r[3].confident,
	      "prediction with bad contact");
	CHECK(got == SET_REPS && r[4].confident, "did not recover");
	/* Contact lost during rep 2 spoils the reference reps. */
	got = play_set(r, 16, 2);
	CHECK(got == SET_REPS && !r[4].confident && r[4].reps_left >= 0.0f,
	      "bad reference reps still confident");
	fail_model_reset();
}

int main(void)
{
	run("emg band-pass gain", test_emg_gain);
	run("emg 60 Hz notch", test_notch);
	run("mmg band-pass and features", test_mmg_band);
	run("emg envelope", test_envelope);
	run("emg median frequency and ratio", test_median_freq);
	run("rep detector, 8 reps with fidgets", test_rep_counting);
	run("rep detector variants", test_rep_variants);
	run("model blob round-trip", test_model_blob);
	run("full set", test_full_set);

	printf("\nsizeof: sigproc_set %zu, emg_proc %zu, mmg_proc %zu, rep_detect %zu,\n"
	       "        rep_features %zu, fail_model %zu, rep_result %zu\n",
	       sizeof(struct sigproc_set), sizeof(struct emg_proc),
	       sizeof(struct mmg_proc), sizeof(struct rep_detect),
	       sizeof(struct rep_features), sizeof(struct fail_model),
	       sizeof(struct sigproc_rep_result));
	printf("%s (%d failed)\n", failures ? "FAILED" : "ALL PASSED", failures);
	return failures ? 1 : 0;
}
