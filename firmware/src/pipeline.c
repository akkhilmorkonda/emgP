#include "pipeline.h"
#include "ads1292.h"
#include "ble.h"
#include "bmi270_fifo.h"
#include "tsync.h"

#include <string.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/sys/util.h>
#include <sigproc.h>

LOG_MODULE_REGISTER(pipeline, LOG_LEVEL_INF);

BUILD_ASSERT(EMG_REP_FEAT_COUNT == REP_FEAT_COUNT, "protocol and sigproc disagree on features");
BUILD_ASSERT(FAIL_MODEL_BLOB_LEN <= BLE_MODEL_BUF_LEN);
BUILD_ASSERT(ADS1292_FS_HZ == EMG_FS_HZ);

#define HDR_LEN        sizeof(struct emg_data_hdr)
#define EMG_PKT_MAX    60 /* raw EMG samples per packet: 3 batches, 30 ms */
#define IMU_PKT_MAX    BMI270_WATERMARK
#define ACT_PKT        5  /* activation values per packet: 100 ms */
#define IMU_POLL_MS    100
#define TX_ITEM_MAX    (HDR_LEN + IMU_PKT_MAX * 12)

BUILD_ASSERT(TX_ITEM_MAX >= HDR_LEN + EMG_PKT_MAX * 3);
BUILD_ASSERT(TX_ITEM_MAX >= HDR_LEN + sizeof(struct emg_rep_packet));
BUILD_ASSERT(TX_ITEM_MAX <= EMG_DATA_MAX);

struct tx_item {
	uint8_t len;
	uint8_t data[TX_ITEM_MAX];
};

K_MSGQ_DEFINE(tx_q, sizeof(struct tx_item), CONFIG_EMG_TX_QUEUE_PACKETS, 1);

static K_MUTEX_DEFINE(lock);        /* guards sigproc, the sensors and everything below */
static K_SEM_DEFINE(run_sem, 0, 1); /* wakes the pipeline thread on start */

static bool running;
static bool training;
static bool in_set;
static struct sigproc_cfg cfg = {
	.notch_60hz = true,
	.lower_first = false,
	.mmg_hp_hz = 5.0f,
	.emg_per_imu = 5.0f,
};

static uint16_t seq[5];
static uint16_t tx_dropped;
static uint8_t leadoff;
static uint32_t imu_set_base; /* raw IMU frame index at the last set begin */
static uint32_t imu_next_index;
static uint32_t act_index;
static uint32_t last_imu_ms;
static uint8_t emg_per_pkt;
static uint8_t imu_per_pkt;

/* Each sensor runs on its own oscillator. Both are timestamped by one clock, so their true
 * rates, and from those the EMG-samples-per-IMU-frame ratio the signal processing needs to
 * line the two up, can be measured.
 */
struct rate_track {
	bool have_first;
	uint32_t idx0, t0;
	uint32_t idx1, t1;
};
static struct rate_track emg_rate;
static struct rate_track imu_rate;
#define RATE_MIN_SPAN_US 2000000U

static void rate_note(struct rate_track *r, uint32_t index, uint32_t t_us)
{
	if (!r->have_first) {
		r->have_first = true;
		r->idx0 = index;
		r->t0 = t_us;
	}
	r->idx1 = index;
	r->t1 = t_us;
}

/* Samples per microsecond, or 0 if there is not enough data yet. */
static float rate_get(const struct rate_track *r)
{
	uint32_t dt = r->t1 - r->t0; /* wraps correctly for spans under 71 minutes */

	if (!r->have_first || dt < RATE_MIN_SPAN_US) {
		return 0.0f;
	}
	return (float)(r->idx1 - r->idx0) / (float)dt;
}

static struct tx_item emg_item;
static uint8_t emg_count;
static uint8_t emg_flags;
static uint32_t emg_first;
static struct tx_item act_item;
static uint8_t act_count;
static struct tx_item scratch;

static struct ads1292_batch batch;
static int16_t imu_frames[BMI270_MAX_FRAMES][6];

static void tx_put(struct tx_item *item, uint8_t stream, uint8_t flags, uint32_t first_index,
		   uint32_t t_us, uint16_t t_index_off, uint8_t count, size_t payload_len)
{
	struct emg_data_hdr hdr = {
		.stream = stream,
		.flags = flags,
		.seq = sys_cpu_to_le16(seq[stream]++),
		.first_index = sys_cpu_to_le32(first_index),
		.t_us = sys_cpu_to_le32(t_us),
		.t_index_off = sys_cpu_to_le16(t_index_off),
		.count = count,
	};

	memcpy(item->data, &hdr, HDR_LEN);
	item->len = (uint8_t)(HDR_LEN + payload_len);
	/* A full queue means the radio cannot keep up: drop the packet. The sequence number
	 * still advances, so the app sees the hole.
	 */
	if (k_msgq_put(&tx_q, item, K_NO_WAIT) != 0) {
		tx_dropped++;
	}
}

static void handle_emg(const struct ads1292_batch *b)
{
	uint16_t act[2];
	size_t n_act;

	leadoff = b->leadoff;
	if (b->gap) {
		emg_rate.have_first = false;
	}
	if (!b->late) {
		rate_note(&emg_rate, b->first_index + ADS1292_BATCH - 1, b->t_us);
	}
	sigproc_set_contact(b->leadoff == 0);
	n_act = sigproc_feed_emg(b->ch1, ADS1292_BATCH, act, ARRAY_SIZE(act));

	for (size_t i = 0; i < n_act; i++) {
		sys_put_le16(act[i], &act_item.data[HDR_LEN + 2 * act_count]);
		act_count++;
		act_index++;
		if (act_count == ACT_PKT) {
			/* The newest value ends with this batch's last sample. */
			tx_put(&act_item, EMG_STREAM_ACT, EMG_HDR_FLAG_T_VALID,
			       act_index - act_count, b->t_us, act_count - 1, act_count,
			       2 * act_count);
			act_count = 0;
		}
	}

	if (!training) {
		return;
	}
	if (b->gap && emg_count != 0) {
		/* Samples are missing here: close the packet so indices stay contiguous. */
		tx_put(&emg_item, EMG_STREAM_EMG_RAW, emg_flags, emg_first, 0, 0, emg_count,
		       3 * emg_count);
		emg_count = 0;
	}
	if (emg_count == 0) {
		emg_first = b->first_index;
		emg_flags = b->gap ? EMG_HDR_FLAG_GAP : 0;
	}
	for (int i = 0; i < ADS1292_BATCH; i++) {
		sys_put_le24((uint32_t)b->ch1[i] & 0xFFFFFF, &emg_item.data[HDR_LEN + 3 * emg_count]);
		emg_count++;
	}
	if (b->late) {
		emg_flags |= EMG_HDR_FLAG_LATE;
	}
	if (emg_count + ADS1292_BATCH > emg_per_pkt) {
		tx_put(&emg_item, EMG_STREAM_EMG_RAW, emg_flags | EMG_HDR_FLAG_T_VALID, emg_first,
		       b->t_us, emg_count - 1, emg_count, 3 * emg_count);
		emg_count = 0;
	}
}

static void send_rep(const struct sigproc_rep_result *r)
{
	int16_t reps_left_x100 =
		r->reps_left < 0.0f ? -100 : (int16_t)(r->reps_left * 100.0f + 0.5f);
	struct emg_rep_packet pkt = {
		.rep_num = sys_cpu_to_le16(r->rep.rep_num),
		.confident = r->confident ? 1 : 0,
		.model_version = sys_cpu_to_le16(r->model_version),
		.reps_left_x100 = (int16_t)sys_cpu_to_le16((uint16_t)reps_left_x100),
		.start_frame = sys_cpu_to_le32(imu_set_base + r->rep.start_idx),
		.end_frame = sys_cpu_to_le32(imu_set_base + r->rep.end_idx),
	};
	size_t fixed = offsetof(struct emg_rep_packet, feat);
	size_t room = ble_max_payload();
	size_t n_feat = REP_FEAT_COUNT;

	/* On a small MTU send as many features as fit; the header's count says how many. */
	if (room < HDR_LEN + fixed) {
		return;
	}
	n_feat = MIN(n_feat, (room - HDR_LEN - fixed) / sizeof(float));
	memcpy(pkt.feat, r->feat, sizeof(pkt.feat)); /* float32, little-endian on this CPU */
	memcpy(&scratch.data[HDR_LEN], &pkt, fixed + n_feat * sizeof(float));
	tx_put(&scratch, EMG_STREAM_REP, 0, imu_set_base + r->rep.end_idx, 0, 0, (uint8_t)n_feat,
	       fixed + n_feat * sizeof(float));

	LOG_INF("rep %u: lift %d ms, reps left x100 %d%s", r->rep.rep_num,
		(int)(r->rep.lift_s * 1000.0f), (int)sys_le16_to_cpu(pkt.reps_left_x100),
		r->confident ? "" : " (not confident)");
}

static void handle_imu(void)
{
	struct bmi270_read info;
	struct sigproc_rep_result rep;

	last_imu_ms = k_uptime_get_32();
	if (bmi270_fifo_read(imu_frames, ARRAY_SIZE(imu_frames), &info) != 0 || info.count == 0) {
		return;
	}
	imu_next_index = info.first_index + info.count;
	if (info.overflow) {
		imu_rate.have_first = false;
	} else if (info.t_valid) {
		rate_note(&imu_rate, info.first_index + info.t_index_off, info.t_us);
	}

	if (sigproc_feed_imu((const int16_t (*)[6])imu_frames, info.count, &rep)) {
		send_rep(&rep);
	}

	if (!training) {
		return;
	}
	for (uint16_t off = 0; off < info.count; off += imu_per_pkt) {
		uint8_t n = (uint8_t)MIN((uint16_t)imu_per_pkt, info.count - off);
		uint8_t flags = (off == 0 && info.overflow) ? EMG_HDR_FLAG_GAP : 0;
		uint16_t t_off = 0;

		/* The watermark capture marks one frame; it rides in the packet holding it. */
		if (info.t_valid && info.t_index_off >= off && info.t_index_off < off + n) {
			flags |= EMG_HDR_FLAG_T_VALID;
			t_off = info.t_index_off - off;
		}
		memcpy(&scratch.data[HDR_LEN], imu_frames[off], n * 12U);
		tx_put(&scratch, EMG_STREAM_IMU_RAW, flags, info.first_index + off, info.t_us, t_off,
		       n, n * 12U);
	}
}

static void pipeline_thread(void *a, void *b, void *c)
{
	struct k_poll_event ev[2] = {
		K_POLL_EVENT_STATIC_INITIALIZER(K_POLL_TYPE_MSGQ_DATA_AVAILABLE,
						K_POLL_MODE_NOTIFY_ONLY, &ads1292_ready_q, 0),
		K_POLL_EVENT_STATIC_INITIALIZER(K_POLL_TYPE_SEM_AVAILABLE,
						K_POLL_MODE_NOTIFY_ONLY, &bmi270_fifo_sem, 0),
	};

	ARG_UNUSED(a);
	ARG_UNUSED(b);
	ARG_UNUSED(c);

	for (;;) {
		if (!running) {
			k_sem_take(&run_sem, K_FOREVER);
			continue;
		}
		(void)k_poll(ev, ARRAY_SIZE(ev), K_MSEC(IMU_POLL_MS));
		ev[0].state = K_POLL_STATE_NOT_READY;
		ev[1].state = K_POLL_STATE_NOT_READY;

		k_mutex_lock(&lock, K_FOREVER);
		if (running) {
			while (ads1292_read(&batch, K_NO_WAIT) == 0) {
				handle_emg(&batch);
			}
			/* Normally woken by the watermark; the timeout covers a missed edge. */
			if (k_sem_take(&bmi270_fifo_sem, K_NO_WAIT) == 0 ||
			    k_uptime_get_32() - last_imu_ms >= IMU_POLL_MS) {
				handle_imu();
			}
		}
		k_mutex_unlock(&lock);
	}
}

static void tx_thread(void *a, void *b, void *c)
{
	static struct tx_item item;

	ARG_UNUSED(a);
	ARG_UNUSED(b);
	ARG_UNUSED(c);

	for (;;) {
		k_msgq_get(&tx_q, &item, K_FOREVER);
		(void)ble_data_send(item.data, item.len);
	}
}

K_THREAD_DEFINE(pipeline_tid, CONFIG_EMG_PIPELINE_STACK_SIZE, pipeline_thread, NULL, NULL, NULL,
		2, 0, 0);
K_THREAD_DEFINE(tx_tid, 1536, tx_thread, NULL, NULL, NULL, 5, 0, 0);

static void begin_set_locked(void)
{
	float fe = rate_get(&emg_rate);
	float fi = rate_get(&imu_rate);

	/* Use the measured ratio once both sensors have been timed; nominal is 2000/400 = 5. */
	if (fe > 0.0f && fi > 0.0f) {
		float ratio = fe / fi;

		if (ratio > 4.8f && ratio < 5.2f) {
			cfg.emg_per_imu = ratio;
		}
	}
	sigproc_configure(&cfg);
	sigproc_set_begin();
	imu_set_base = imu_next_index;
}

int pipeline_init(void)
{
	int ret;

	tsync_init();
	ret = ads1292_init();
	if (ret != 0) {
		LOG_ERR("ADS1292 setup failed (%d)", ret);
		return ret;
	}
	ret = bmi270_fifo_init();
	if (ret != 0) {
		LOG_ERR("BMI270 setup failed (%d)", ret);
		return ret;
	}
	sigproc_configure(&cfg);
	sigproc_set_begin();
	return 0;
}

int pipeline_start(enum emg_mode mode)
{
	int res = EMG_RES_OK;
	uint16_t room = ble_max_payload();

	if (mode != EMG_MODE_NORMAL && mode != EMG_MODE_TRAINING) {
		return EMG_RES_BAD_ARG;
	}
	/* Raw streaming needs room for at least one 10 ms batch per packet. */
	if (mode == EMG_MODE_TRAINING && room < HDR_LEN + 3 * ADS1292_BATCH) {
		return EMG_RES_MTU_SMALL;
	}

	k_mutex_lock(&lock, K_FOREVER);
	if (running) {
		ads1292_stop();
		bmi270_fifo_stop();
		tsync_stop();
		running = false;
	}

	size_t pay = room > HDR_LEN ? MIN(room, (uint16_t)TX_ITEM_MAX) - HDR_LEN : 0;

	emg_per_pkt = (uint8_t)CLAMP((pay / 3 / ADS1292_BATCH) * ADS1292_BATCH, ADS1292_BATCH,
				     EMG_PKT_MAX);
	imu_per_pkt = (uint8_t)CLAMP(pay / 12, 1, IMU_PKT_MAX);

	memset(seq, 0, sizeof(seq));
	tx_dropped = 0;
	emg_count = 0;
	act_count = 0;
	act_index = 0;
	imu_next_index = 0;
	leadoff = 0;
	in_set = false;
	emg_rate.have_first = false;
	imu_rate.have_first = false;
	cfg.emg_per_imu = 5.0f;
	k_msgq_purge(&tx_q);

	(void)tsync_start();
	/* Start the IMU first: the front end takes over a second to power up. */
	if (bmi270_fifo_start() != 0) {
		res = EMG_RES_IMU_FAIL;
	} else if (ads1292_start() != 0) {
		res = EMG_RES_ADS_FAIL;
	}
	if (res != EMG_RES_OK) {
		ads1292_stop();
		bmi270_fifo_stop();
		tsync_stop();
		k_mutex_unlock(&lock);
		return res;
	}

	/* Drop what the IMU collected while the front end powered up, so both streams and the
	 * signal processing start together.
	 */
	struct bmi270_read info;

	do {
		(void)bmi270_fifo_read(imu_frames, ARRAY_SIZE(imu_frames), &info);
		imu_next_index = info.first_index + info.count;
	} while (info.count == ARRAY_SIZE(imu_frames));
	begin_set_locked();

	training = (mode == EMG_MODE_TRAINING);
	last_imu_ms = k_uptime_get_32();
	running = true;
	k_mutex_unlock(&lock);
	k_sem_give(&run_sem);
	return EMG_RES_OK;
}

void pipeline_stop(void)
{
	k_mutex_lock(&lock, K_FOREVER);
	if (running) {
		running = false;
		ads1292_stop();
		bmi270_fifo_stop();
		tsync_stop();
	}
	in_set = false;
	k_mutex_unlock(&lock);
}

bool pipeline_running(void)
{
	return running;
}

void pipeline_set_begin(void)
{
	k_mutex_lock(&lock, K_FOREVER);
	begin_set_locked();
	in_set = true;
	k_mutex_unlock(&lock);
}

void pipeline_set_end(void)
{
	in_set = false;
}

void pipeline_set_notch(bool on)
{
	k_mutex_lock(&lock, K_FOREVER);
	cfg.notch_60hz = on;
	sigproc_configure(&cfg); /* the notch switches at once */
	k_mutex_unlock(&lock);
}

void pipeline_set_lower_first(bool on)
{
	k_mutex_lock(&lock, K_FOREVER);
	cfg.lower_first = on;
	sigproc_configure(&cfg); /* applies from the next set begin */
	k_mutex_unlock(&lock);
}

int pipeline_model_load(const uint8_t *blob, size_t len)
{
	int ret;

	k_mutex_lock(&lock, K_FOREVER);
	ret = fail_model_load(blob, len);
	k_mutex_unlock(&lock);
	if (ret != 0) {
		LOG_WRN("model rejected (%d)", ret);
		return EMG_RES_MODEL_BAD;
	}
	LOG_INF("model version %u loaded", fail_model_active()->version);
	return EMG_RES_OK;
}

void pipeline_get_info(struct pipeline_info *out)
{
	struct ads1292_stats st;

	ads1292_get_stats(&st);
	out->leadoff = running ? leadoff : 0;
	out->in_set = in_set;
	out->notch = cfg.notch_60hz;
	out->model_version = fail_model_active()->version;
	out->emg_bad_frames = (uint16_t)MIN(st.bad_frames, UINT16_MAX);
	out->emg_overruns = (uint16_t)MIN(st.overruns, UINT16_MAX);
	out->imu_overruns = (uint16_t)MIN(bmi270_fifo_overflows(), UINT16_MAX);
	out->tx_dropped = tx_dropped;
}
