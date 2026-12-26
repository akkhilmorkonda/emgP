# Wireless EMG patch

A single-muscle surface EMG patch for strength training: it measures muscle activation
(ADS1292, 2 kSPS), motion and muscle vibration (BMI270, 400 Hz), streams to a phone over
Bluetooth LE (nRF52832), and estimates reps left before failure on the chip.

| Folder | What is in it |
|---|---|
| `firmware/` | Zephyr / nRF Connect SDK firmware for the rev 1 board |
| `firmware/lib/sigproc/` | Portable signal processing (filters, activation, rep detection, features, failure model). Also builds on a PC |
| `firmware/tests/host/` | PC tests for the signal processing and the packet layouts |
| `app/` | iPhone app: recorder, set labelling, live view. Its non-UI code builds and is tested on Linux or Mac |
| `tools/` | Laptop recorder (`emg_logger.py`) and protocol decoders |
| `docs/` | Bluetooth protocol, bring-up checklist, design notes |
| `hardware/` | Netlist snapshot the firmware's pin map was taken from |

## Status

- Builds for the rev 1 board with nRF Connect SDK v3.4.3: 183 KB of the 217 KB image slot,
  58.7 KB of 64 KB RAM.
- Signal-processing and packet-layout tests pass on a PC.
- The iPhone app's protocol, recording and mock-patch code passes its tests; its screens and
  Bluetooth layer have not been compiled for iOS yet (see `app/README.md`).
- **Nothing here has run on the board yet.** The drivers are written from the datasheets and the
  netlist. Work through `docs/bring-up.md` when the boards arrive.

## Build

Install nRF Connect SDK **v3.4.3** (nRF Connect for VS Code, or `west init -m
https://github.com/nrfconnect/sdk-nrf --mr v3.4.3`), then from the SDK's shell:

```
cd firmware
west build -b emg_patch --sysbuild -- -DBOARD_ROOT=.
```

Outputs in `firmware/build/`:

- `merged_emg_patch_nrf52832.hex`: bootloader + firmware, for the first flash over SWD.
- `dfu_application.zip`: for later updates over Bluetooth (nRF Connect Device Manager app).

Flash with the Raspberry Pi Debug Probe wired to J3 (SWDIO pin 2, SWCLK pin 4, GND pin 5, a
1 kΩ resistor in each signal wire, board running from its battery, **patch off the body**):

```
pip install pyocd
west flash --runner pyocd
```

Logs come out over SEGGER RTT (`pyocd rtt -t nrf52832`).

If the board does not start, two fallbacks exist:

```
# 32.768 kHz crystal not oscillating
west build -b emg_patch --sysbuild -- -DBOARD_ROOT=. -DEXTRA_CONF_FILE=fallback-rc.conf
# DC/DC inductors not working
west build -b emg_patch --sysbuild -- -DBOARD_ROOT=. -DEXTRA_DTC_OVERLAY_FILE=fallback-ldo.overlay
```

## Tests on a PC

```
make -C firmware/tests/host        # signal processing
python tools/test_emgproto.py      # packet layouts and model blob, C against Python
```

## Record from a laptop

```
pip install bleak
python tools/emg_logger.py --mode training --seconds 30 --out leg_press_01
```

## How the firmware works

- **Sampling without per-sample code.** The front end's data-ready pin starts each SPI read
  and captures a 1 MHz timer through the nRF52832's PPI. A counter interrupts once per 20
  samples (10 ms). The IMU's FIFO watermark is captured by the same timer, so both sensors are
  timed on one crystal clock (`src/ads1292.c`, `src/bmi270_fifo.c`, `src/tsync.c`).
- **Pipeline.** `src/pipeline.c` feeds both streams to `lib/sigproc`, which outputs activation
  at 50 Hz and, at the end of each rep, its features and the reps-left estimate. In training
  mode the raw EMG and IMU streams are sent too.
- **Safety rules** (`src/main.c`): no measuring while USB power is attached, none below 3.3 V
  on the cell, and the front end is powered down whenever it is not measuring.
- **Updates.** MCUboot with image swap and revert; a new image is confirmed only after
  Bluetooth comes up.

This is a personal training aid, not a medical device.
