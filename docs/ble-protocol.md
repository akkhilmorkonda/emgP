# Bluetooth protocol (version 1)

Source of truth: `firmware/src/proto.h`. Python decoders: `tools/emgproto.py`. All fields are
little-endian.

Device name `EMG Patch`. Also exposes the standard Battery and Device Information services and
MCUmgr (SMP) for firmware updates.

| Characteristic | UUID | Properties |
|---|---|---|
| Service | `e3160001-7a2c-4b5e-9d1f-6c8a5b3e4f10` | |
| Control | `e3160002-…` | write |
| Status | `e3160003-…` | read, notify (once a second and after each command) |
| Data | `e3160004-…` | notify |

## Control

First byte is the opcode.

| Opcode | Name | Arguments |
|---|---|---|
| `0x01` | START | `u8` mode: 1 = normal, 2 = training (adds raw EMG and IMU) |
| `0x02` | STOP | |
| `0x03` | SET_NOTCH | `u8` 0/1: 60 Hz notch (on by default) |
| `0x04` | SET_BEGIN | a set starts: rep count and baselines reset |
| `0x05` | SET_END | |
| `0x06` | SET_LOWER_FIRST | `u8` 1 = each rep starts with the lowering phase |
| `0x10` | MODEL_BEGIN | `u16` blob length (288) |
| `0x11` | MODEL_DATA | `u16` offset, then bytes |
| `0x12` | MODEL_COMMIT | validates and activates the model |

START takes about 1.5 s (the front end powers up). The patch stops by itself when the phone
disconnects, USB power is attached, or the cell reaches 3.3 V. The uploaded model is kept in
RAM only: upload it again after the patch has been switched off.

## Status (20 bytes)

| Offset | Type | Field |
|---|---|---|
| 0 | u8 | protocol version |
| 1 | u8 | state: 0 idle, 1 normal, 2 training, 3 charging, 4 low battery, 5 fault |
| 2 | u8 | flags: bit0 lead-off IN1P, bit1 lead-off IN1N, bit2 notch on, bit3 in a set, bit4 USB power, bit5 timestamps crystal-timed |
| 3 | u8 | result of the last command: 0 ok, 1 bad argument, 2 refused, 3 front end failed, 4 IMU failed, 5 model rejected, 6 MTU too small |
| 4 | u16 | cell voltage, mV |
| 6 | u16 | model version (0 = built-in baseline) |
| 8 | u16 | EMG samples with a bad status word |
| 10 | u16 | EMG batches dropped before processing |
| 12 | u16 | IMU FIFO overflows |
| 14 | u16 | packets dropped because the radio queue was full |
| 16 | u32 | timestamp clock now, µs |

## Data

Every notification starts with a 16-byte header.

| Offset | Type | Field |
|---|---|---|
| 0 | u8 | stream: 1 raw EMG, 2 raw IMU, 3 activation, 4 rep result |
| 1 | u8 | flags: bit0 timestamp valid, bit1 timestamp corrected for a late interrupt, bit2 samples were lost before this packet |
| 2 | u16 | packet counter for this stream |
| 4 | u32 | index of the first sample in the packet since START |
| 8 | u32 | `t_us`: hardware capture time on the 1 MHz clock (wraps every 71.6 min) |
| 12 | u16 | `t_index_off`: the capture belongs to sample `first_index + t_index_off` |
| 14 | u8 | count |
| 15 | u8 | reserved |

Payloads:

- **Raw EMG:** `count` × int24, ADS1292 counts. 0.04808 µV per count (gain 6, 2.42 V reference).
  Nominally 2000 samples/s, up to 60 per packet.
- **Raw IMU:** `count` × 6 × int16: gyro x, y, z (16.4 LSB per °/s) then accel x, y, z (4096
  LSB per g). Nominally 400 frames/s, up to 16 per packet. Z points through the board.
- **Activation:** `count` × uint16, smoothed EMG amplitude in µV, 50 values/s.
- **Rep result:** see `struct emg_rep_packet`: rep number, reps left × 100 (−100 = no
  prediction), confidence flag, model version, the rep's raw IMU frame span, then `count`
  float32 features in the order of `firmware/lib/sigproc/rep_features.h`.

## Lining the sensors up

Each sensor runs on its own oscillator, so do not assume 2000 Hz and 400 Hz. Fit a line through
each stream's (sample index, `t_us`) pairs: that gives the true rate and puts both streams on
one time base. `tools/emgproto.py` (`RateFit`) does this. Fixed filter delays inside each
sensor are not removed; measure them once with a tap test.

## Model blob (288 bytes)

| Offset | Type | Field |
|---|---|---|
| 0 | u16 | version (1 or more) |
| 2 | u16 | feature count (23) |
| 4 | f32 | bias |
| 8 | f32 × 23 | weights |
| 100 | f32 × 23 | feature means |
| 192 | f32 × 23 | feature scales (each > 0) |
| 284 | u32 | CRC-32 (zlib) of bytes 0–283 |

Prediction = bias + Σ w·(x − mean)/scale, clamped to 0–30. `tools/emgproto.py` `pack_model()`
builds it.
