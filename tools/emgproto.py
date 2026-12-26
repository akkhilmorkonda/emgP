"""Decoders for the EMG patch's Bluetooth protocol (firmware/src/proto.h, docs/ble-protocol.md)."""
import struct
import zlib
from dataclasses import dataclass

UUID_BASE = "e316%04x-7a2c-4b5e-9d1f-6c8a5b3e4f10"
UUID_SERVICE = UUID_BASE % 1
UUID_CONTROL = UUID_BASE % 2
UUID_STATUS = UUID_BASE % 3
UUID_DATA = UUID_BASE % 4

OP_START, OP_STOP, OP_SET_NOTCH, OP_SET_BEGIN, OP_SET_END, OP_SET_LOWER_FIRST = 1, 2, 3, 4, 5, 6
OP_MODEL_BEGIN, OP_MODEL_DATA, OP_MODEL_COMMIT = 0x10, 0x11, 0x12
MODE_NORMAL, MODE_TRAINING = 1, 2
STREAM_EMG_RAW, STREAM_IMU_RAW, STREAM_ACT, STREAM_REP = 1, 2, 3, 4
HDR_T_VALID, HDR_LATE, HDR_GAP = 1, 2, 4

STATES = ["idle", "normal", "training", "charging", "low battery", "fault"]
RESULTS = ["ok", "bad argument", "refused (charging or low battery)", "EMG front end failed",
           "IMU failed", "model rejected", "MTU too small for raw streaming"]

UV_PER_COUNT = 2.42e6 / (6 * 8388607)  # gain 6, 2.42 V reference
GYRO_LSB_PER_DPS = 16.4
ACC_LSB_PER_G = 4096.0
REP_FEAT_COUNT = 23
MODEL_BLOB_LEN = 8 + 3 * 4 * REP_FEAT_COUNT + 4

FEATURE_NAMES = [
    "lift_s", "lower_s", "pause_s", "peak_dps", "mean_dps", "rom_deg",
    "emg_rms_uv", "emg_median_hz", "emg_lo_hi_ratio", "mmg_rms_mg", "mmg_mean_hz",
] + ["d_" + n for n in [
    "lift_s", "lower_s", "pause_s", "peak_dps", "mean_dps", "rom_deg",
    "emg_rms_uv", "emg_median_hz", "emg_lo_hi_ratio", "mmg_rms_mg", "mmg_mean_hz"]] + ["rep_num"]

_HDR = struct.Struct("<BBHIIHBB")
_STATUS = struct.Struct("<BBBBHHHHHHI")
_REP = struct.Struct("<HBBHhII")


@dataclass
class Header:
    stream: int
    flags: int
    seq: int
    first_index: int
    t_us: int
    t_index_off: int
    count: int


def decode_status(data: bytes) -> dict:
    (proto, state, flags, result, batt_mv, model_version, bad_frames, emg_overruns,
     imu_overruns, tx_dropped, t_us) = _STATUS.unpack_from(data)
    return {
        "proto": proto,
        "state": STATES[state] if state < len(STATES) else str(state),
        "result": RESULTS[result] if result < len(RESULTS) else str(result),
        "leadoff_p": bool(flags & 1), "leadoff_n": bool(flags & 2), "notch": bool(flags & 4),
        "in_set": bool(flags & 8), "vbus": bool(flags & 16), "crystal_time": bool(flags & 32),
        "batt_mv": batt_mv, "model_version": model_version, "emg_bad_frames": bad_frames,
        "emg_overruns": emg_overruns, "imu_overruns": imu_overruns, "tx_dropped": tx_dropped,
        "t_us": t_us,
    }


def decode_data(data: bytes):
    """Returns (Header, payload). Payload is a list of ints (EMG counts or activation uV),
    a list of 6-tuples (IMU: gx, gy, gz, ax, ay, az), or a dict (rep result)."""
    hdr = Header(*_HDR.unpack_from(data)[:7])
    body = data[_HDR.size:]
    if hdr.stream == STREAM_EMG_RAW:
        out = []
        for i in range(hdr.count):
            v = int.from_bytes(body[3 * i:3 * i + 3], "little")
            out.append(v - (1 << 24) if v & 0x800000 else v)
        return hdr, out
    if hdr.stream == STREAM_IMU_RAW:
        return hdr, [struct.unpack_from("<6h", body, 12 * i) for i in range(hdr.count)]
    if hdr.stream == STREAM_ACT:
        return hdr, list(struct.unpack_from("<%dH" % hdr.count, body))
    if hdr.stream == STREAM_REP:
        rep_num, confident, _, model_version, left, start, end = _REP.unpack_from(body)
        feat = struct.unpack_from("<%df" % hdr.count, body, _REP.size)
        return hdr, {
            "rep_num": rep_num, "confident": bool(confident), "model_version": model_version,
            "reps_left": None if left < 0 else left / 100.0,
            "start_frame": start, "end_frame": end,
            "features": dict(zip(FEATURE_NAMES, feat)),
        }
    return hdr, body


def pack_model(version: int, bias: float, weights, means, scales) -> bytes:
    """Builds the 288-byte model blob the patch accepts (lib/sigproc/fail_model.h)."""
    assert len(weights) == len(means) == len(scales) == REP_FEAT_COUNT
    body = struct.pack("<HHf", version, REP_FEAT_COUNT, bias)
    body += struct.pack("<%df" % REP_FEAT_COUNT, *weights)
    body += struct.pack("<%df" % REP_FEAT_COUNT, *means)
    body += struct.pack("<%df" % REP_FEAT_COUNT, *scales)
    return body + struct.pack("<I", zlib.crc32(body) & 0xFFFFFFFF)


class RateFit:
    """Least-squares sample rate from (sample index, hardware timestamp) pairs."""

    def __init__(self):
        self.pairs = []
        self._wraps = 0
        self._last = None

    def add(self, index: int, t_us: int):
        if self._last is not None and t_us < self._last - (1 << 31):
            self._wraps += 1
        self._last = t_us
        self.pairs.append((index, t_us + (self._wraps << 32)))

    def rate_hz(self):
        n = len(self.pairs)
        if n < 3:
            return None
        mx = sum(p[0] for p in self.pairs) / n
        my = sum(p[1] for p in self.pairs) / n
        sxx = sum((p[0] - mx) ** 2 for p in self.pairs)
        sxy = sum((p[0] - mx) * (p[1] - my) for p in self.pairs)
        return 1e6 * sxx / sxy if sxy else None
