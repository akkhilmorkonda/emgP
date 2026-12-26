#!/usr/bin/env python3
"""Checks the Python decoders against packets laid out by the firmware's own C structs, and
that a model blob packed here is accepted by the firmware's loader.  Run: python test_emgproto.py"""
import os
import subprocess
import sys

import emgproto as P

here = os.path.dirname(os.path.abspath(__file__))
fw = os.path.join(here, "..", "firmware")
exe = os.path.join(fw, "tests", "host", "build", "test_proto")
os.makedirs(os.path.dirname(exe), exist_ok=True)
subprocess.check_call(["gcc", "-std=c11", "-Wall", "-Wextra", "-Werror",
                       "-I", os.path.join(fw, "lib", "sigproc"),
                       os.path.join(fw, "tests", "host", "test_proto.c"),
                       os.path.join(fw, "lib", "sigproc", "fail_model.c"),
                       os.path.join(fw, "lib", "sigproc", "sp_dsp.c"), "-lm", "-o", exe])

blob = P.pack_model(7, 8.0, [0.1 * i for i in range(23)], [1.0] * 23, [2.0] * 23)
assert len(blob) == P.MODEL_BLOB_LEN == 288
out = subprocess.run([exe], input=blob.hex() + "\n", capture_output=True, text=True, check=True).stdout
pk = {}
for line in out.splitlines():
    k, v = line.split(" ", 1)
    pk[k] = v

fails = 0


def check(name, cond):
    global fails
    print(("PASS " if cond else "FAIL ") + name)
    fails += 0 if cond else 1


st = P.decode_status(bytes.fromhex(pk["status"]))
check("status", st["state"] == "training" and st["batt_mv"] == 3912 and st["leadoff_n"]
      and not st["leadoff_p"] and st["notch"] and st["crystal_time"] and st["model_version"] == 7
      and (st["emg_bad_frames"], st["emg_overruns"], st["imu_overruns"], st["tx_dropped"]) == (1, 2, 3, 4)
      and st["t_us"] == 123456789)

h, body = P.decode_data(bytes.fromhex(pk["emg"]))
check("emg", (h.stream, h.seq, h.first_index, h.t_us, h.t_index_off, h.count) ==
      (1, 513, 100000, 0xFFFFFF00, 2, 3) and body == [-1, 8388607, -8388608] and h.flags & P.HDR_T_VALID)

h, body = P.decode_data(bytes.fromhex(pk["imu"]))
check("imu", h.stream == 2 and h.first_index == 42 and h.t_index_off == 1 and
      body == [(1, -2, 3, -4, 5, -6), (16400, -16400, 0, 4096, -4096, 32767)])

h, body = P.decode_data(bytes.fromhex(pk["act"]))
check("activation", h.stream == 3 and body == [0, 1, 250, 65535, 12])

h, body = P.decode_data(bytes.fromhex(pk["rep"]))
check("rep", body["rep_num"] == 4 and body["confident"] and body["reps_left"] == 5.26 and
      body["start_frame"] == 4000 and body["end_frame"] == 4900 and len(body["features"]) == 23 and
      body["features"]["rep_num"] == 11.0 and body["features"]["emg_median_hz"] == 3.5)

h, body = P.decode_data(bytes.fromhex(pk["rep_short"]))
check("rep on a small MTU", body["reps_left"] is None and not body["confident"] and
      list(body["features"]) == P.FEATURE_NAMES[:6])

check("model blob accepted by the firmware loader", pk["model_load"] == "0 7")

fit = P.RateFit()
for i in range(200):
    fit.add(i * 20 + 19, (0xFFFFF000 + int((i * 20 + 19) * 500.25)) & 0xFFFFFFFF)  # wraps mid-run
check("rate fit across a timestamp wrap", abs(fit.rate_hz() - 1e6 / 500.25) < 0.01)

print("ALL PASSED" if not fails else f"{fails} FAILED")
sys.exit(1 if fails else 0)
