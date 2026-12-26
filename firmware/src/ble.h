/* Bluetooth: advertising, the EMG service, and the queue of commands from the phone. */
#ifndef EMG_BLE_H
#define EMG_BLE_H

#include <zephyr/kernel.h>
#include "proto.h"

#define BLE_OP_DISCONNECTED 0xF0 /* internal: the phone went away */
#define BLE_MODEL_BUF_LEN   512

struct ble_cmd {
	uint8_t op;
	uint8_t arg;
};

extern struct k_msgq ble_cmd_q;

int ble_init(void);
bool ble_connected(void);
/* Largest notification payload the current connection can carry (0 when not connected). */
uint16_t ble_max_payload(void);
/* Sends one data notification; blocks while the radio's buffers are full. */
int ble_data_send(const uint8_t *data, uint16_t len);
void ble_status_set(const struct emg_status *st);
/* The model blob assembled from MODEL_BEGIN/MODEL_DATA writes. */
const uint8_t *ble_model_blob(size_t *len);

#endif
