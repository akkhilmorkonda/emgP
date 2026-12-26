/*
 * Bluetooth protocol shared by the firmware and the phone app. See docs/ble-protocol.md.
 * All multi-byte fields are little-endian.
 */
#ifndef EMG_PROTO_H
#define EMG_PROTO_H

#include <stdint.h>

#define EMG_PROTO_VERSION 1

/* 128-bit UUIDs: e316xxxx-7a2c-4b5e-9d1f-6c8a5b3e4f10 */
#define EMG_UUID_ENCODE(first) BT_UUID_128_ENCODE(first, 0x7a2c, 0x4b5e, 0x9d1f, 0x6c8a5b3e4f10)
#define EMG_UUID_SERVICE EMG_UUID_ENCODE(0xe3160001)
#define EMG_UUID_CONTROL EMG_UUID_ENCODE(0xe3160002) /* write */
#define EMG_UUID_STATUS  EMG_UUID_ENCODE(0xe3160003) /* read, notify */
#define EMG_UUID_DATA    EMG_UUID_ENCODE(0xe3160004) /* notify */

/* Control characteristic: first byte is the opcode. */
enum emg_opcode {
	EMG_OP_START = 0x01,       /* arg: u8 mode (enum emg_mode) */
	EMG_OP_STOP = 0x02,
	EMG_OP_SET_NOTCH = 0x03,   /* arg: u8 0 = off, 1 = 60 Hz notch on */
	EMG_OP_SET_BEGIN = 0x04,   /* a training set starts: resets rep count and baselines */
	EMG_OP_SET_END = 0x05,
	EMG_OP_SET_LOWER_FIRST = 0x06, /* arg: u8 1 = each rep starts with the lowering phase */
	EMG_OP_MODEL_BEGIN = 0x10, /* arg: u16 total length of the model blob */
	EMG_OP_MODEL_DATA = 0x11,  /* arg: u16 offset, then bytes */
	EMG_OP_MODEL_COMMIT = 0x12,
};

enum emg_mode {
	EMG_MODE_NORMAL = 1,   /* activation + rep results only */
	EMG_MODE_TRAINING = 2, /* the above plus raw EMG and raw IMU */
};

enum emg_state {
	EMG_STATE_IDLE = 0,
	EMG_STATE_NORMAL = 1,
	EMG_STATE_TRAINING = 2,
	EMG_STATE_CHARGING = 3, /* USB attached: measuring is refused */
	EMG_STATE_LOW_BATT = 4, /* cell under 3.3 V: measuring is refused */
	EMG_STATE_FAULT = 5,    /* a sensor failed to start; see result */
};

/* Status flags */
#define EMG_FLAG_LEADOFF_P BIT(0) /* IN1P electrode off */
#define EMG_FLAG_LEADOFF_N BIT(1) /* IN1N electrode off */
#define EMG_FLAG_NOTCH     BIT(2)
#define EMG_FLAG_IN_SET    BIT(3)
#define EMG_FLAG_VBUS      BIT(4)
#define EMG_FLAG_HFXO      BIT(5) /* timestamps are crystal-timed */

/* Result of the last control command (0 = OK). */
enum emg_result {
	EMG_RES_OK = 0,
	EMG_RES_BAD_ARG = 1,
	EMG_RES_REFUSED = 2,    /* charging or low battery */
	EMG_RES_ADS_FAIL = 3,   /* front end did not answer or failed register read-back */
	EMG_RES_IMU_FAIL = 4,
	EMG_RES_MODEL_BAD = 5,  /* model blob failed its length, feature count or CRC check */
	EMG_RES_MTU_SMALL = 6,  /* the connection's MTU is too small for raw streaming */
};

struct emg_status {
	uint8_t proto;
	uint8_t state;
	uint8_t flags;
	uint8_t result;
	uint16_t batt_mv;
	uint16_t model_version;
	uint16_t emg_bad_frames; /* samples whose status word was not 1100b */
	uint16_t emg_overruns;   /* 10 ms batches dropped before processing */
	uint16_t imu_overruns;   /* IMU FIFO overflows */
	uint16_t tx_dropped;     /* packets dropped because the radio queue was full */
	uint32_t t_us;           /* timestamp clock now */
} __packed;

/* Data characteristic: every notification starts with this 16-byte header. */
enum emg_stream {
	EMG_STREAM_EMG_RAW = 1, /* count x int24, ADS1292 counts, 0.04808 uV per count at gain 6 */
	EMG_STREAM_IMU_RAW = 2, /* count x 6 x int16: gyro xyz (16.4 LSB/dps), accel xyz (4096 LSB/g) */
	EMG_STREAM_ACT = 3,     /* count x uint16 activation in uV, 50 per second */
	EMG_STREAM_REP = 4,     /* one struct emg_rep_packet */
};

#define EMG_HDR_FLAG_T_VALID BIT(0) /* t_us/t_index_off are valid */
#define EMG_HDR_FLAG_LATE    BIT(1) /* timestamp was corrected for a late interrupt */
#define EMG_HDR_FLAG_GAP     BIT(2) /* samples were lost before this packet */

struct emg_data_hdr {
	uint8_t stream;       /* enum emg_stream */
	uint8_t flags;
	uint16_t seq;         /* per-stream packet counter, to detect lost packets */
	uint32_t first_index; /* index of the first sample in this packet since START */
	uint32_t t_us;        /* 1 MHz hardware capture of sample first_index + t_index_off */
	uint16_t t_index_off;
	uint8_t count;        /* samples in this packet */
	uint8_t reserved;
} __packed;

#define EMG_DATA_MAX 244 /* ATT MTU 247 - 3 */

/* Payload of an EMG_STREAM_REP packet. hdr.first_index is the raw IMU frame index at which
 * the rep ended; hdr.count is how many of feat[] are present (fewer if the MTU is small).
 */
#define EMG_REP_FEAT_COUNT 23
struct emg_rep_packet {
	uint16_t rep_num;       /* 1, 2, ... within the set */
	uint8_t confident;      /* 1 = prediction passed the model's own checks */
	uint8_t reserved;
	uint16_t model_version; /* 0 = built-in baseline */
	int16_t reps_left_x100; /* reps left before failure x 100; -100 = no prediction */
	uint32_t start_frame;   /* raw IMU frame index of the rep's start */
	uint32_t end_frame;     /* raw IMU frame index one past its end */
	float feat[EMG_REP_FEAT_COUNT]; /* order: lib/sigproc/rep_features.h */
} __packed;

#endif /* EMG_PROTO_H */
