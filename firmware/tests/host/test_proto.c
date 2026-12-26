/*
 * Emits one packet of each kind exactly as the firmware lays them out, as hex lines, so
 * tools/test_emgproto.py can check the Python decoders against the C structs.
 */
#include <stdio.h>
#include <string.h>

#define BIT(n) (1u << (n))
#define __packed __attribute__((packed))
#include "../../src/proto.h"
#include "fail_model.h"

_Static_assert(sizeof(struct emg_data_hdr) == 16, "header is 16 bytes");
_Static_assert(sizeof(struct emg_status) == 20, "status is 20 bytes");
_Static_assert(sizeof(struct emg_rep_packet) == 16 + 4 * EMG_REP_FEAT_COUNT, "rep packet size");
_Static_assert(EMG_REP_FEAT_COUNT == REP_FEAT_COUNT, "feature count");

static void hex(const char *name, const void *p, size_t n)
{
	printf("%s ", name);
	for (size_t i = 0; i < n; i++) {
		printf("%02x", ((const unsigned char *)p)[i]);
	}
	printf("\n");
}

int main(void)
{
	unsigned char buf[256];
	struct emg_status st = {
		.proto = EMG_PROTO_VERSION, .state = EMG_STATE_TRAINING,
		.flags = EMG_FLAG_LEADOFF_N | EMG_FLAG_NOTCH | EMG_FLAG_HFXO, .result = EMG_RES_OK,
		.batt_mv = 3912, .model_version = 7, .emg_bad_frames = 1, .emg_overruns = 2,
		.imu_overruns = 3, .tx_dropped = 4, .t_us = 123456789,
	};
	hex("status", &st, sizeof(st));

	struct emg_data_hdr h = {
		.stream = EMG_STREAM_EMG_RAW, .flags = EMG_HDR_FLAG_T_VALID, .seq = 513,
		.first_index = 100000, .t_us = 0xFFFFFF00u, .t_index_off = 2, .count = 3,
	};
	const int emg[3] = {-1, 8388607, -8388608};

	memcpy(buf, &h, sizeof(h));
	for (int i = 0; i < 3; i++) {
		buf[16 + 3 * i] = (unsigned char)(emg[i] & 0xFF);
		buf[17 + 3 * i] = (unsigned char)((emg[i] >> 8) & 0xFF);
		buf[18 + 3 * i] = (unsigned char)((emg[i] >> 16) & 0xFF);
	}
	hex("emg", buf, 16 + 9);

	const short imu[2][6] = {{1, -2, 3, -4, 5, -6}, {16400, -16400, 0, 4096, -4096, 32767}};

	h.stream = EMG_STREAM_IMU_RAW; h.count = 2; h.t_index_off = 1; h.first_index = 42;
	memcpy(buf, &h, sizeof(h));
	memcpy(buf + 16, imu, sizeof(imu));
	hex("imu", buf, 16 + sizeof(imu));

	const unsigned short act[5] = {0, 1, 250, 65535, 12};

	h.stream = EMG_STREAM_ACT; h.count = 5; h.t_index_off = 4; h.first_index = 50;
	memcpy(buf, &h, sizeof(h));
	memcpy(buf + 16, act, sizeof(act));
	hex("act", buf, 16 + sizeof(act));

	struct emg_rep_packet rp = {
		.rep_num = 4, .confident = 1, .model_version = 7, .reps_left_x100 = 526,
		.start_frame = 4000, .end_frame = 4900,
	};
	for (int i = 0; i < EMG_REP_FEAT_COUNT; i++) {
		rp.feat[i] = 0.5f * (float)i;
	}
	h.stream = EMG_STREAM_REP; h.flags = 0; h.count = EMG_REP_FEAT_COUNT; h.first_index = 4900;
	memcpy(buf, &h, sizeof(h));
	memcpy(buf + 16, &rp, sizeof(rp));
	hex("rep", buf, 16 + sizeof(rp));

	rp.reps_left_x100 = -100; rp.confident = 0;
	h.count = 6; /* small MTU: only six features sent */
	memcpy(buf, &h, sizeof(h));
	memcpy(buf + 16, &rp, 16 + 4 * 6);
	hex("rep_short", buf, 16 + 16 + 4 * 6);

	/* A model blob in a file given on stdin as hex is checked by the firmware's loader. */
	char line[1024];
	if (fgets(line, sizeof(line), stdin) != NULL) {
		unsigned char blob[FAIL_MODEL_BLOB_LEN + 8];
		size_t n = 0;
		unsigned int v;

		while (n < sizeof(blob) && sscanf(line + 2 * n, "%2x", &v) == 1) {
			blob[n++] = (unsigned char)v;
		}
		int ret = fail_model_load(blob, n);

		printf("model_load %d %u\n", ret, fail_model_active()->version);
	}
	return 0;
}
