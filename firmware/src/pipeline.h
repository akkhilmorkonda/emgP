/* Sensors -> signal processing -> Bluetooth packets. */
#ifndef EMG_PIPELINE_H
#define EMG_PIPELINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "proto.h"

struct pipeline_info {
	uint8_t leadoff; /* ADS1292_LEADOFF_* from the latest batch */
	bool in_set;
	bool notch;
	uint16_t model_version;
	uint16_t emg_bad_frames;
	uint16_t emg_overruns;
	uint16_t imu_overruns;
	uint16_t tx_dropped;
};

int pipeline_init(void);
/* Starts the timestamp clock and both sensors. Returns an enum emg_result. */
int pipeline_start(enum emg_mode mode);
void pipeline_stop(void);
bool pipeline_running(void);
void pipeline_set_begin(void);
void pipeline_set_end(void);
void pipeline_set_notch(bool on);
void pipeline_set_lower_first(bool on);
int pipeline_model_load(const uint8_t *blob, size_t len);
void pipeline_get_info(struct pipeline_info *out);

#endif
