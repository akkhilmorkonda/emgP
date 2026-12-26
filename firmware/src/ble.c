#include "ble.h"

#include <string.h>
#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/conn.h>
#include <zephyr/bluetooth/gatt.h>
#include <zephyr/bluetooth/uuid.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/byteorder.h>

LOG_MODULE_REGISTER(ble, LOG_LEVEL_INF);

static const struct bt_uuid_128 uuid_svc = BT_UUID_INIT_128(EMG_UUID_SERVICE);
static const struct bt_uuid_128 uuid_ctrl = BT_UUID_INIT_128(EMG_UUID_CONTROL);
static const struct bt_uuid_128 uuid_status = BT_UUID_INIT_128(EMG_UUID_STATUS);
static const struct bt_uuid_128 uuid_data = BT_UUID_INIT_128(EMG_UUID_DATA);

K_MSGQ_DEFINE(ble_cmd_q, sizeof(struct ble_cmd), 8, 1);

static struct bt_conn *cur_conn;
static K_MUTEX_DEFINE(conn_lock);
static struct emg_status status;
static bool status_notify;
static bool data_notify;

static uint8_t model_buf[BLE_MODEL_BUF_LEN];
static uint16_t model_len;

static void push_cmd(uint8_t op, uint8_t arg)
{
	struct ble_cmd cmd = {.op = op, .arg = arg};

	if (k_msgq_put(&ble_cmd_q, &cmd, K_NO_WAIT) != 0) {
		LOG_WRN("command queue full, dropped op 0x%02x", op);
	}
}

static ssize_t ctrl_write(struct bt_conn *conn, const struct bt_gatt_attr *attr, const void *buf,
			  uint16_t len, uint16_t offset, uint8_t flags)
{
	const uint8_t *p = buf;

	ARG_UNUSED(conn);
	ARG_UNUSED(attr);
	ARG_UNUSED(flags);

	if (offset != 0) {
		return BT_GATT_ERR(BT_ATT_ERR_INVALID_OFFSET);
	}
	if (len < 1) {
		return BT_GATT_ERR(BT_ATT_ERR_INVALID_ATTRIBUTE_LEN);
	}

	switch (p[0]) {
	case EMG_OP_MODEL_BEGIN:
		if (len < 3 || sys_get_le16(&p[1]) > sizeof(model_buf)) {
			return BT_GATT_ERR(BT_ATT_ERR_INVALID_ATTRIBUTE_LEN);
		}
		model_len = sys_get_le16(&p[1]);
		memset(model_buf, 0, sizeof(model_buf));
		break;
	case EMG_OP_MODEL_DATA: {
		if (len < 4) {
			return BT_GATT_ERR(BT_ATT_ERR_INVALID_ATTRIBUTE_LEN);
		}
		uint16_t off = sys_get_le16(&p[1]);
		uint16_t n = len - 3;

		if ((uint32_t)off + n > model_len) {
			return BT_GATT_ERR(BT_ATT_ERR_INVALID_OFFSET);
		}
		memcpy(&model_buf[off], &p[3], n);
		break;
	}
	default:
		push_cmd(p[0], len > 1 ? p[1] : 0);
		break;
	}
	return len;
}

static ssize_t status_read(struct bt_conn *conn, const struct bt_gatt_attr *attr, void *buf,
			   uint16_t len, uint16_t offset)
{
	return bt_gatt_attr_read(conn, attr, buf, len, offset, &status, sizeof(status));
}

static void status_ccc_changed(const struct bt_gatt_attr *attr, uint16_t value)
{
	ARG_UNUSED(attr);
	status_notify = (value == BT_GATT_CCC_NOTIFY);
}

static void data_ccc_changed(const struct bt_gatt_attr *attr, uint16_t value)
{
	ARG_UNUSED(attr);
	data_notify = (value == BT_GATT_CCC_NOTIFY);
}

BT_GATT_SERVICE_DEFINE(emg_svc,
	BT_GATT_PRIMARY_SERVICE(&uuid_svc),
	BT_GATT_CHARACTERISTIC(&uuid_ctrl.uuid,
			       BT_GATT_CHRC_WRITE | BT_GATT_CHRC_WRITE_WITHOUT_RESP,
			       BT_GATT_PERM_WRITE, NULL, ctrl_write, NULL),
	BT_GATT_CHARACTERISTIC(&uuid_status.uuid, BT_GATT_CHRC_READ | BT_GATT_CHRC_NOTIFY,
			       BT_GATT_PERM_READ, status_read, NULL, NULL),
	BT_GATT_CCC(status_ccc_changed, BT_GATT_PERM_READ | BT_GATT_PERM_WRITE),
	BT_GATT_CHARACTERISTIC(&uuid_data.uuid, BT_GATT_CHRC_NOTIFY, BT_GATT_PERM_NONE,
			       NULL, NULL, NULL),
	BT_GATT_CCC(data_ccc_changed, BT_GATT_PERM_READ | BT_GATT_PERM_WRITE),
);
#define ATTR_STATUS (&emg_svc.attrs[4])
#define ATTR_DATA   (&emg_svc.attrs[7])

static const struct bt_data ad[] = {
	BT_DATA_BYTES(BT_DATA_FLAGS, (BT_LE_AD_GENERAL | BT_LE_AD_NO_BREDR)),
	BT_DATA_BYTES(BT_DATA_UUID128_ALL, EMG_UUID_SERVICE),
};
static const struct bt_data sd[] = {
	BT_DATA(BT_DATA_NAME_COMPLETE, CONFIG_BT_DEVICE_NAME, sizeof(CONFIG_BT_DEVICE_NAME) - 1),
};

static void adv_start(struct k_work *work)
{
	ARG_UNUSED(work);
	int err = bt_le_adv_start(BT_LE_ADV_CONN_FAST_2, ad, ARRAY_SIZE(ad), sd, ARRAY_SIZE(sd));

	if (err != 0 && err != -EALREADY) {
		LOG_ERR("advertising failed to start (%d)", err);
	}
}
static K_WORK_DEFINE(adv_work, adv_start);

static void on_connected(struct bt_conn *conn, uint8_t err)
{
	if (err != 0) {
		return;
	}
	k_mutex_lock(&conn_lock, K_FOREVER);
	if (cur_conn == NULL) {
		cur_conn = bt_conn_ref(conn);
	}
	k_mutex_unlock(&conn_lock);
	LOG_INF("connected");
}

static void on_disconnected(struct bt_conn *conn, uint8_t reason)
{
	k_mutex_lock(&conn_lock, K_FOREVER);
	if (conn == cur_conn) {
		bt_conn_unref(cur_conn);
		cur_conn = NULL;
		status_notify = false;
		data_notify = false;
	}
	k_mutex_unlock(&conn_lock);
	LOG_INF("disconnected (0x%02x)", reason);
	push_cmd(BLE_OP_DISCONNECTED, 0);
}

static void on_recycled(void)
{
	k_work_submit(&adv_work);
}

BT_CONN_CB_DEFINE(conn_cbs) = {
	.connected = on_connected,
	.disconnected = on_disconnected,
	.recycled = on_recycled,
};

static struct bt_conn *conn_get(void)
{
	struct bt_conn *c = NULL;

	k_mutex_lock(&conn_lock, K_FOREVER);
	if (cur_conn != NULL) {
		c = bt_conn_ref(cur_conn);
	}
	k_mutex_unlock(&conn_lock);
	return c;
}

int ble_init(void)
{
	int err = bt_enable(NULL);

	if (err != 0) {
		LOG_ERR("Bluetooth failed to start (%d)", err);
		return err;
	}
	status.proto = EMG_PROTO_VERSION;
	k_work_submit(&adv_work);
	return 0;
}

bool ble_connected(void)
{
	return cur_conn != NULL;
}

uint16_t ble_max_payload(void)
{
	struct bt_conn *c = conn_get();
	uint16_t mtu = 0;

	if (c != NULL) {
		mtu = bt_gatt_get_mtu(c);
		bt_conn_unref(c);
	}
	if (mtu < 3) {
		return 0;
	}
	return MIN(mtu - 3, EMG_DATA_MAX);
}

int ble_data_send(const uint8_t *data, uint16_t len)
{
	struct bt_conn *c;
	int err;

	if (!data_notify) {
		return -ENOTCONN;
	}
	c = conn_get();
	if (c == NULL) {
		return -ENOTCONN;
	}
	err = bt_gatt_notify(c, ATTR_DATA, data, len);
	bt_conn_unref(c);
	return err;
}

void ble_status_set(const struct emg_status *st)
{
	struct bt_conn *c;

	status = *st;
	status.proto = EMG_PROTO_VERSION;
	if (!status_notify) {
		return;
	}
	c = conn_get();
	if (c != NULL) {
		(void)bt_gatt_notify(c, ATTR_STATUS, &status, sizeof(status));
		bt_conn_unref(c);
	}
}

const uint8_t *ble_model_blob(size_t *len)
{
	*len = model_len;
	return model_buf;
}
