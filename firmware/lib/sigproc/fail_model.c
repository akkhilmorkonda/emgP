#include <math.h>
#include <string.h>

#include "fail_model.h"

/*
 * Untrained speed-only baseline: 8 reps left at full speed, about 2 at half
 * speed. A guess to be replaced by training; never reported as confident.
 */
static const struct fail_model builtin = {
	.version = 0,
	.n_feat = REP_FEAT_COUNT,
	.bias = 8.0f,
	.w = { [F_D_MEAN_DPS] = 12.0f },
	.feat_scale = {
		1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f,
		1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f,
		1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f
	},
};

static struct fail_model uploaded;
static const struct fail_model *active = &builtin;

uint32_t fail_model_crc32(const uint8_t *buf, size_t len)
{
	uint32_t c = 0xFFFFFFFFu;

	for (size_t i = 0; i < len; i++) {
		c ^= buf[i];
		for (int b = 0; b < 8; b++) {
			c = (c >> 1) ^ (0xEDB88320u & (0u - (c & 1u)));
		}
	}
	return ~c;
}

static uint16_t le16(const uint8_t *p)
{
	return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t le32(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
	       ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static float lef(const uint8_t *p)
{
	uint32_t u = le32(p);
	float f;

	memcpy(&f, &u, sizeof(f));
	return f;
}

int fail_model_load(const uint8_t *buf, size_t len)
{
	const uint8_t *w, *mean, *scale;

	if (buf == NULL || len != FAIL_MODEL_BLOB_LEN) {
		return FAIL_MODEL_ERR_LEN;
	}
	if (le16(buf + 2) != REP_FEAT_COUNT) {
		return FAIL_MODEL_ERR_NFEAT;
	}
	if (le32(buf + len - 4) != fail_model_crc32(buf, len - 4)) {
		return FAIL_MODEL_ERR_CRC;
	}
	w = buf + 8;
	mean = w + 4 * REP_FEAT_COUNT;
	scale = mean + 4 * REP_FEAT_COUNT;

	/* Check everything before touching the stored model. */
	if (le16(buf) == 0 || !isfinite(lef(buf + 4))) {
		return FAIL_MODEL_ERR_VALUE;
	}
	for (int i = 0; i < REP_FEAT_COUNT; i++) {
		float s = lef(scale + 4 * i);

		if (!isfinite(lef(w + 4 * i)) || !isfinite(lef(mean + 4 * i)) ||
		    !isfinite(s) || !(s > 0.0f)) {
			return FAIL_MODEL_ERR_VALUE;
		}
	}
	uploaded.version = le16(buf);
	uploaded.n_feat = REP_FEAT_COUNT;
	uploaded.bias = lef(buf + 4);
	for (int i = 0; i < REP_FEAT_COUNT; i++) {
		uploaded.w[i] = lef(w + 4 * i);
		uploaded.feat_mean[i] = lef(mean + 4 * i);
		uploaded.feat_scale[i] = lef(scale + 4 * i);
	}
	uploaded.crc32 = le32(buf + len - 4);
	active = &uploaded;
	return FAIL_MODEL_OK;
}

void fail_model_reset(void)
{
	active = &builtin;
}

const struct fail_model *fail_model_active(void)
{
	return active;
}

float fail_model_predict(const struct fail_model *m,
			 const float feat[REP_FEAT_COUNT], bool *in_range)
{
	float y = m->bias;
	bool ok = true;

	for (int i = 0; i < REP_FEAT_COUNT; i++) {
		float z;

		if (m->w[i] == 0.0f) {
			continue;
		}
		z = (feat[i] - m->feat_mean[i]) / m->feat_scale[i];
		if (!(fabsf(z) <= 4.0f)) {
			ok = false;
		}
		y += m->w[i] * z;
	}
	if (!(y >= -1.0f && y <= FAIL_MODEL_MAX_REPS_LEFT)) {
		ok = false;
	}
	if (in_range) {
		*in_range = ok;
	}
	if (!(y > 0.0f)) {
		return 0.0f;
	}
	return y > FAIL_MODEL_MAX_REPS_LEFT ? FAIL_MODEL_MAX_REPS_LEFT : y;
}
