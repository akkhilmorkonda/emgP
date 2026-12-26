/*
 * Ridge regression for reps left before failure:
 *   y = bias + sum_i w[i] * (x[i] - feat_mean[i]) / feat_scale[i]
 *
 * Upload blob, FAIL_MODEL_BLOB_LEN = 288 bytes, little-endian, no padding:
 *   offset  size  field
 *        0     2  u16 version (>= 1; 0 is the built-in model)
 *        2     2  u16 n_feat (must be REP_FEAT_COUNT, 23)
 *        4     4  f32 bias
 *        8    92  f32 w[23]           (order: enum rep_feat_index)
 *      100    92  f32 feat_mean[23]
 *      192    92  f32 feat_scale[23]  (each > 0)
 *      284     4  u32 crc32 of bytes 0..283
 * CRC-32 is the IEEE/zlib one (reflected 0xEDB88320, init and final XOR
 * 0xFFFFFFFF): Python zlib.crc32, Zephyr crc32_ieee.
 * Python: b = struct.pack('<HHf69f', ver, 23, bias, *w, *mean, *scale)
 *         b += struct.pack('<I', zlib.crc32(b))
 */
#ifndef FAIL_MODEL_H
#define FAIL_MODEL_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "rep_features.h"

#define FAIL_MODEL_BLOB_LEN (8 + 3 * 4 * REP_FEAT_COUNT + 4)
#define FAIL_MODEL_MIN_REP 3
#define FAIL_MODEL_MAX_REPS_LEFT 30.0f

struct fail_model {
	uint16_t version;
	uint16_t n_feat;
	float bias;
	float w[REP_FEAT_COUNT];
	float feat_mean[REP_FEAT_COUNT];
	float feat_scale[REP_FEAT_COUNT];
	uint32_t crc32; /* from the blob; 0 for the built-in model */
};

enum {
	FAIL_MODEL_OK = 0,
	FAIL_MODEL_ERR_LEN = -1,
	FAIL_MODEL_ERR_NFEAT = -2,
	FAIL_MODEL_ERR_CRC = -3,
	FAIL_MODEL_ERR_VALUE = -4, /* version 0, non-finite, or scale <= 0 */
};

/*
 * Validate a blob and make it the active model. On error the active model is
 * unchanged. Not thread safe against prediction: call from the same thread as
 * sigproc_feed_imu(), or lock. The model is in RAM only; store the blob in
 * flash and load it again after reset.
 */
int fail_model_load(const uint8_t *buf, size_t len);
/* Go back to the built-in speed-only baseline. */
void fail_model_reset(void);
const struct fail_model *fail_model_active(void);

/*
 * Reps left, clamped to 0..30. *in_range (may be NULL) is false when a used
 * feature is more than 4 scales from its mean or the unclamped output is
 * implausible.
 */
float fail_model_predict(const struct fail_model *m,
			 const float feat[REP_FEAT_COUNT], bool *in_range);

uint32_t fail_model_crc32(const uint8_t *buf, size_t len);

#endif
