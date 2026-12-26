#!/usr/bin/env python3
"""Record from the EMG patch over Bluetooth on a laptop (Windows, macOS or Linux).

    pip install bleak
    python emg_logger.py --mode training --seconds 30 --out leg_press_01

Writes <out>_emg.csv, <out>_imu.csv, <out>_act.csv and <out>_reps.csv, and prints packet loss
and each sensor's measured sample rate. Take the patch off the charger first: it refuses to
measure while USB power is attached.
"""
import argparse
import asyncio
import csv
import sys
import time

from bleak import BleakClient, BleakScanner

import emgproto as P


async def run(args):
    print("Scanning for the patch...")
    dev = await BleakScanner.find_device_by_filter(
        lambda d, ad: P.UUID_SERVICE in [u.lower() for u in ad.service_uuids]
        or (d.name or "") == "EMG Patch", timeout=20)
    if dev is None:
        sys.exit("No patch found. Is it switched on and off the charger?")

    files = {n: open(f"{args.out}_{n}.csv", "w", newline="") for n in ("emg", "imu", "act", "reps")}
    w = {n: csv.writer(f) for n, f in files.items()}
    w["emg"].writerow(["index", "counts", "uV"])
    w["imu"].writerow(["index", "gx_dps", "gy_dps", "gz_dps", "ax_g", "ay_g", "az_g"])
    w["act"].writerow(["index", "activation_uV"])
    w["reps"].writerow(["rep", "reps_left", "confident", "model", "start_frame", "end_frame"]
                       + P.FEATURE_NAMES)
    ts = open(f"{args.out}_timestamps.csv", "w", newline="")
    wt = csv.writer(ts)
    wt.writerow(["stream", "index", "t_us"])

    seq = {}
    lost = {s: 0 for s in (1, 2, 3, 4)}
    got = {s: 0 for s in (1, 2, 3, 4)}
    fit = {P.STREAM_EMG_RAW: P.RateFit(), P.STREAM_IMU_RAW: P.RateFit()}
    last_status = {}

    def on_status(_, data):
        last_status.update(P.decode_status(bytes(data)))

    def on_data(_, data):
        hdr, body = P.decode_data(bytes(data))
        if hdr.stream in seq:
            lost[hdr.stream] += (hdr.seq - seq[hdr.stream] - 1) & 0xFFFF
        seq[hdr.stream] = hdr.seq
        got[hdr.stream] = got.get(hdr.stream, 0) + 1
        if hdr.flags & P.HDR_T_VALID:
            wt.writerow([hdr.stream, hdr.first_index + hdr.t_index_off, hdr.t_us])
            if hdr.stream in fit and not hdr.flags & P.HDR_LATE:
                fit[hdr.stream].add(hdr.first_index + hdr.t_index_off, hdr.t_us)
        if hdr.stream == P.STREAM_EMG_RAW:
            for i, v in enumerate(body):
                w["emg"].writerow([hdr.first_index + i, v, round(v * P.UV_PER_COUNT, 3)])
        elif hdr.stream == P.STREAM_IMU_RAW:
            for i, f in enumerate(body):
                w["imu"].writerow([hdr.first_index + i]
                                  + [round(x / P.GYRO_LSB_PER_DPS, 3) for x in f[:3]]
                                  + [round(x / P.ACC_LSB_PER_G, 5) for x in f[3:]])
        elif hdr.stream == P.STREAM_ACT:
            for i, v in enumerate(body):
                w["act"].writerow([hdr.first_index + i, v])
        elif hdr.stream == P.STREAM_REP:
            print(f"  rep {body['rep_num']}: reps left {body['reps_left']}"
                  f"{'' if body['confident'] else ' (not confident)'}")
            w["reps"].writerow([body["rep_num"], body["reps_left"], int(body["confident"]),
                                body["model_version"], body["start_frame"], body["end_frame"]]
                               + [body["features"].get(n, "") for n in P.FEATURE_NAMES])

    async with BleakClient(dev) as client:
        print(f"Connected to {dev.name or dev.address}, MTU {client.mtu_size}")
        await client.start_notify(P.UUID_STATUS, on_status)
        await client.start_notify(P.UUID_DATA, on_data)
        if args.no_notch:
            await client.write_gatt_char(P.UUID_CONTROL, bytes([P.OP_SET_NOTCH, 0]), response=True)
        mode = P.MODE_TRAINING if args.mode == "training" else P.MODE_NORMAL
        await client.write_gatt_char(P.UUID_CONTROL, bytes([P.OP_START, mode]), response=True)
        print("Starting (the front end takes about 1.5 s to power up)...")
        await asyncio.sleep(2.5)
        if last_status.get("state") not in ("normal", "training"):
            print(f"Patch did not start: state {last_status.get('state')}, "
                  f"result {last_status.get('result')}")
        else:
            await client.write_gatt_char(P.UUID_CONTROL, bytes([P.OP_SET_BEGIN]), response=True)
            t_end = time.time() + args.seconds
            while time.time() < t_end:
                await asyncio.sleep(1)
                s = last_status
                print(f"  {s.get('batt_mv')} mV  lead-off P/N {int(s.get('leadoff_p', 0))}"
                      f"/{int(s.get('leadoff_n', 0))}  packets emg {got[1]} imu {got[2]}"
                      f"  lost {lost[1] + lost[2] + lost[3] + lost[4]}"
                      f"  dropped on patch {s.get('tx_dropped')}")
        await client.write_gatt_char(P.UUID_CONTROL, bytes([P.OP_STOP]), response=True)
        await asyncio.sleep(0.3)

    for f in list(files.values()) + [ts]:
        f.close()
    print("\nSummary")
    for s, name in ((1, "EMG"), (2, "IMU"), (3, "activation"), (4, "reps")):
        print(f"  {name}: {got[s]} packets, {lost[s]} lost")
    for s, name, nominal in ((P.STREAM_EMG_RAW, "EMG", 2000), (P.STREAM_IMU_RAW, "IMU", 400)):
        r = fit[s].rate_hz()
        if r:
            print(f"  {name} sample rate: {r:.3f} Hz ({(r / nominal - 1) * 1e6:+.0f} ppm from nominal)")
    print(f"  final status: {last_status}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--mode", choices=["normal", "training"], default="training")
    ap.add_argument("--seconds", type=float, default=30)
    ap.add_argument("--out", default="recording")
    ap.add_argument("--no-notch", action="store_true", help="switch the 60 Hz notch off")
    asyncio.run(run(ap.parse_args()))
