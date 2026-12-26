# Bring-up checklist for the rev 1 board

The firmware has been compiled and its signal processing tested on a PC, but it has never run
on hardware. Go through this in order; each step names what to look at if it fails.

**Before anything else:** patch off the body whenever USB or the debug probe is connected.

## 1. Power, before fitting the module or battery
- Meter the battery lead's polarity against the + mark at J2.
- Switch on. Measure 3.0 V on TP for 3V0_D and 3V0_A.

## 2. First flash
- Wire the probe to J3: SWDIO pin 2, SWCLK pin 4, GND pin 5, with 1 kΩ in each signal wire.
  Switch the board on before connecting the probe.
- `west flash --runner pyocd`, then `pyocd rtt -t nrf52832` for logs.
- Expect `EMG patch firmware, protocol 1` and the green LED flashing every 3 s.
- No boot: rebuild with `fallback-rc.conf` (crystal), then `fallback-ldo.overlay` (DC/DC).

## 3. Bluetooth
- The patch should appear as `EMG Patch` in nRF Connect on a phone.
- Status characteristic: state 0 (idle), a plausible cell voltage.
- Plug USB in: state goes to 3 (charging) and the amber LED lights. Unplug: back to 0.
  If the state does not change, check R7/R8 and P0.19.

## 4. Sensors
Run `python tools/emg_logger.py --mode normal --seconds 10`.

- **State 5, result 3 (front end failed).** The log says which: wrong ID (expect 0x53) means
  SPI wiring, mode or power-up timing; a register read-back mismatch names the register.
- **State 5, result 4 (IMU failed).** Wrong chip ID (expect 0x24) means SPI; "configuration
  load failed" means the start-up image upload.
- **Runs, but `emg_bad_frames` climbs.** The hardware-triggered SPI read is misaligned: scope
  DRDY against SCLK. Each DRDY edge should be followed by 72 clocks.
- **`emg_overruns` climbs.** The processing thread is starved; look for something blocking.

## 5. Things the firmware assumes that only the board can confirm
| Assumption | Where | How to check |
|---|---|---|
| ADS1292 RESP2 = 0x07 selects the internal reference for the driven-reference amplifier | `ads1292.c` `reg_image` | Datasheet register table; reference electrode sits near mid-supply (1.5 V) |
| CS can stay low through continuous reads | `ads1292.c` | `emg_bad_frames` stays 0 |
| Lead-off flags: IN1N is status bit 16, IN1P bit 15 | `ads1292_read()` | Unsnap one electrode at a time and watch the flags |
| BMI270 headerless FIFO order is gyro then accel | `bmi270_fifo.c` | Board flat on a table: one accel axis reads ±1 g, gyro near 0 |
| −Z points at the skin | `sigproc` MMG path | Same test: which axis and sign reads 1 g |
| Timestamp alignment | `tsync.c` | Tap the patch; the spike should land within 1 ms in both streams after fitting rates |
| iPhone grants a 15–30 ms connection interval and a 247-byte MTU | `prj.conf` | Logger prints the MTU; `tx_dropped` stays 0 in training mode |

## 6. Measurements from the design doc's test plan
- IMU noise on a still table, 5–100 Hz: expect about 1.6 mg RMS.
- Raw streaming for 10 minutes at 2 m: zero lost packets.
- EMG noise with the inputs shorted: compare with the 2 µV RMS estimate.
- Battery current in each mode against the 2.1 mA / 2.6 mA estimates.
- Stack and RAM headroom: the build uses 58.7 KB of 64 KB. Enable
  `CONFIG_THREAD_ANALYZER` once to see real stack use.
