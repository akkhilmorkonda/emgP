# Scope change: add muscle vibration sensing and on-chip failure prediction to rev 1

I'm adding two features to the EMG patch:

- **A. Mechanomyography (MMG):** use the BMI270 to measure muscle vibration, roughly 5-100 Hz, alongside the EMG.
- **B. On-chip failure prediction:** the patch estimates reps left in the set, in real time, on the nRF52832.

Not in scope: the 32-channel array, muscle oxygen (NIRS) and a multi-patch network.

Work through everything below, make the design decisions yourself, and update the design doc. Numbers marked (est.) are estimates to replace with a datasheet value, simulation or measurement.

## 1. What changes, in one table

| Area | Change needed | Blocks the order? |
|---|---|---|
| Schematic, layout, parts | None expected. Confirm the checks in section 2 | Yes, until confirmed |
| Case | **Yes, the biggest change.** The IMU must be rigidly coupled to the skin | Blocks the case order only |
| Front-end setting | 1 kSPS to 2 kSPS | No, firmware |
| IMU setting | Accelerometer and gyro at 400 Hz through the FIFO | No, firmware |
| Timing | Hardware timestamps for both sensors on one clock | No, firmware |
| Battery estimate | 74 h falls to about 52 h (est.) | No |
| BLE protocol and app | New streams, set labels, model upload | No |
| Data collection | New: labelled sets to failure | No |

**Do this first:** the case is being designed now. Apply section 3 before finalizing its geometry.

## 2. Board: keep it, but confirm these before I order

The netlist already has what both features need:

- ADS1292 DRDY goes to P0.15 (module pad 29), so every EMG sample can be timestamped.
- BMI270 INT1 goes to P0.04 (pad 17) and INT2 to P0.03 (pad 16), so FIFO events can be timestamped.
- The front end (P0.11-P0.14) and the IMU (P0.05-P0.08) are on separate SPI pins, so they can use separate SPI peripherals and never wait on each other.
- The 32.768 kHz crystal is fitted.

Confirm in the final routed board, not just the netlist script:

1. DRDY, INT1 and INT2 are routed to those pads, with no open connections.
2. Where U3 (the BMI270) sits relative to the board edges, the support ledges and the three snaps. Report its X/Y position and which axis points into the skin.
3. Board stiffness. A bare 56 x 28 x 1.6 mm FR4 board should have its first bending mode near 1.8 kHz (est.), far above the 100 Hz MMG band. If a check with the parts and real supports still puts it above 500 Hz, do not move the IMU.
4. The independent schematic and layout review is still open. Include these items in it.

**Decision rule:** if all four pass, the Gerbers stay as they are. Respin only if an interrupt is not connected or the IMU cannot be supported rigidly.

## 3. Case: now part of the sensor

For rep counting, the case only had to hold the board. For MMG, the vibration path is:

skin > adhesive or electrode > case floor > ledges > board > BMI270

Anything soft, loose or resonant in that path from 5 to 100 Hz corrupts the signal.

### Required changes

1. **Direct skin coupling.** Do not rely on the three gel electrodes, because the gel is compliant. Make the flat skin face a bonding surface for double-sided skin adhesive around the snaps, and use the strap for preload.
2. **Rigid board support near U3.** Add a support directly below or beside the IMU, joined to the case floor. Clamp the board there from the lid side. Edge ledges alone are not enough.
3. **No board rattle.** Specify a slight preload from the lid ribs, not a clearance gap. Allow for the print service's nylon tolerance, about +/-0.3 mm (est.), with a compliant pad on the lid side only. Keep the skin side of the path hard.
4. **Cell retention.** The 25 x 20 x 5 mm cell under the board is a loose mass if it can move. Fix it to the case floor with thin adhesive and leave room for swelling. It must not press on the board or sit in the IMU support path.
5. **No snap-fit buzz.** The two shells need a preloaded seam so the latches cannot chatter.
6. **Snap wires.** Keep them short and anchor them. Moving wires add artifact to the EMG as well.
7. **Low mass.** Target under 20 g assembled. More mass on soft tissue lowers the mounting resonance.
8. **Repeatable placement.** Keep the fibre-direction arrow and add an edge or centre mark, so the patch can go back to the same spot. The model depends on it.
9. **Programming access.** The model will be reflashed often. Either leave access to the Tag-Connect pads (J3) or commit to wireless updates before the case is closed.

### Checks to run

- Modal analysis of the assembled case, board and cell. Target: no structural mode below 300 Hz.
- A spring-mass estimate of the whole patch on skin. This mode may fall inside 5-100 Hz and cannot be designed out completely, so estimate it, then measure it with a tap test.
- Worst-case tolerance stack at the IMU support, to prove it stays in contact.

## 4. Sensor settings

### EMG: ADS1292

- Change the data rate from 1 kSPS to **2 kSPS** (CONFIG1 data-rate bits; expected value 100, confirm).
- Why: our own noise simulation used the datasheet's 262 Hz bandwidth at 1 kSPS. EMG extends to about 450 Hz, so 1 kSPS removes the top of the band and skews the fatigue frequency. At 2 kSPS the bandwidth should be about 524 Hz.
- Re-run the noise budget. The 2.08 uV figure scaled the 262 Hz noise up to 440 Hz as white noise, but the chip could not have passed 440 Hz at 1 kSPS. Use the datasheet's 2 kSPS, gain 6 noise figure.
- Keep gain 6 and the 100 kohm input resistors.
- Filter to 20-450 Hz in firmware, with a mains notch that can be switched off.
- Use lead-off detection as a quality gate. No prediction when contact is poor.

### Vibration and motion: BMI270

- Accelerometer and gyro both at **400 Hz**, performance mode, accelerometer range +/-8 g. Confirm that the filter setting passes 100 Hz with little loss.
- Read through the 2 KB FIFO. At 13 bytes per frame it holds 157 frames, or about 390 ms. Set the watermark at 20 frames (50 ms).
- Low-power and duty-cycled modes cannot be used while a set is being recorded.
- MMG path: use the axis into the skin, band-pass 5-100 Hz, then RMS and mean frequency.
- Motion path: low-pass the same data for rep detection and tempo.

### Main MMG risk: noise and motion

- Accelerometer noise is 160 ug/sqrt(Hz), which gives about **1.6 mg RMS** over 5-100 Hz. Light contractions may be close to that.
- Lifting motion and weight impacts overlap the bottom of the band. Expect clean MMG during holds and slow reps, not fast ones.
- Try high-pass corners of 5, 10, 15 and 20 Hz and choose from data.
- If MMG cannot be separated from motion during reps, report it only for isometric holds and leave it out of the model. That is an acceptable result if it is documented.

## 5. One clock for both sensors

The ADS1292 and BMI270 each run on their own oscillator. A 1% rate error (est.) is 600 ms of misalignment after a 60 s set.

1. Run one nRF52832 timer from the crystal-driven high-frequency clock.
2. Capture DRDY (P0.15) and the FIFO watermark (P0.04) in hardware through PPI, not in interrupt code.
3. Fit each sensor's true sample rate against that timer and resample onto a common time base.
4. Correct for the fixed filter delay of each sensor.
5. **Target:** EMG-to-IMU alignment under 1 ms over a 2-minute set.
6. **Test:** tap the patch so both sensors see the same event at the start and end of a recording, then compare the offsets.

## 6. Processor, memory and power

### Data rates

| Stream | Calculation | Rate |
|---|---|---|
| Raw EMG | 2,000 x 3 bytes | 6.0 kB/s |
| Raw IMU | 400 x 6 axes x 2 bytes | 4.8 kB/s |
| Total raw | | 10.8 kB/s, about 86 kbit/s |

That is 45 notifications a second at 240 bytes. It should fit BLE to an iPhone, but test it with several packets per connection event. Raw streaming is needed for training. Normal use sends only features and the prediction.

### Memory budget, 64 KB RAM (est.)

| Use | KB |
|---|---|
| Zephyr and Bluetooth stack | 30 |
| BLE transmit buffers | 8 |
| EMG window and spectrum | 12 |
| IMU buffers | 3 |
| Per-rep features | 2 |
| Model | 2-4 |
| **Total** | **57-59** |

This is tight. Measure the stack size first. If it does not fit, use fixed-point spectra and shorter windows, and replace the FFT with a small filter bank.

Wireless updates need space for two firmware images in 512 KB of flash, so cap each image at about 230 KB.

### Battery (est., 108 mAh usable, same basis as the 74 h figure)

| Change | Current |
|---|---|
| Previous: activation and reps, gyro on | 1.46 mA |
| Double the EMG sample interrupts | +0.22 mA |
| Extra signal processing, 1% to 4% duty | +0.11 mA |
| High-frequency clock and timer always on | +0.30 mA |
| **New normal mode** | **2.09 mA, about 52 h** |
| Raw streaming of both sensors | +0.54 mA |
| **New training mode** | **2.63 mA, about 41 h** |

Both clear the 10 h requirement, so the 120 mAh cell stays. Reduce the interrupt cost by reading the ADS1292 in batches with DMA. Turn the timer and sensors off between sets.

## 7. Failure prediction

### Definition

Output: **reps left before failure**, updated after each rep from rep 3 onward, with a confidence flag. Failure means the last rep I could not complete.

### Start with one exercise and one muscle

Use **leg press, patch on the outer quad (vastus lateralis)**. The thigh rotates on every rep, so the gyro sees it, and the machine has safety stops.

Do not start with curls or leg extensions. The upper arm or thigh barely moves in those, so the IMU cannot measure rep speed well. They need EMG-based rep detection, which can come later. They are good for MMG tests during holds.

### Features for each rep

- **Motion:** lifting time, lowering time, peak and mean angular speed, pause time, range of motion.
- **EMG:** RMS, median frequency, a low-to-high frequency power ratio.
- **MMG:** RMS and mean frequency, only if it passes section 4.
- **Trend:** change of each feature from the average of reps 1-2, plus rep number.

Normalize to the first 2 reps of the same set. This reduces the effect of placement and skin changes from day to day.

Use gyro angular speed, not velocity integrated from the accelerometer, which drifts.

### Model order

1. Baseline 1: always predict the average number of reps left.
2. Baseline 2: rep speed only.
3. Ridge regression on all features.
4. A small tree model or neural network, only if it beats ridge on unseen sessions.

Export the winner as plain C with fixed weights. Let the app upload new weights over BLE, with a version number and checksum, so retraining does not need a reflash.

### Data and testing

- Aim for at least 40 sets to failure across 10 or more sessions and 3 loads.
- Hold out whole sessions, never random reps. Reps from one set are too alike, and mixing them inflates the score.
- Remove and reapply the patch between sessions.
- Label each set in the app: exercise, load, reps, failure reached or not, and my own estimate of reps left.
- Report the result as valid for me only until other people are tested.
- **Targets:** average error of 1.5 reps or less overall and 1 rep or less in the last 3 reps, and better than the speed-only baseline.
- Run an ablation: motion only, motion + EMG, motion + EMG + MMG. This shows whether each sensor earns its place.
- Processing time: under 50 ms after each rep ends.

## 8. Firmware and app additions

**Firmware**
- Two modes: training (raw streams) and normal (features and prediction).
- Every packet carries a stream ID, sequence number and timestamp.
- Rep detector, feature extractor and model as separate modules that also compile on a PC, so recorded sets can be replayed through the exact firmware code.
- Keep the existing rules: stop measuring at 3.3 V and while a charger is attached.

**iPhone app**
- Record raw data to a file with lost-packet counts.
- Label sets, mark failure and export files.
- Plot EMG, MMG and rep speed on one time axis.
- Show reps left and the confidence flag.
- Upload model weights.

## 9. Tests that prove it works

| Test | Pass |
|---|---|
| IMU noise on a still table, 5-100 Hz | Within 25% of 1.6 mg RMS |
| Tap test on skin | Mounting resonance measured and reported |
| Relaxed vs. 20, 40, 60, 80% effort holds | MMG RMS separates from relaxed at 40% and above |
| Same test with the patch on a passive leg being moved | Shows how much "MMG" is only motion |
| Sensor alignment, 2 min | Under 1 ms |
| Raw streaming, 10 min at 2 m | Zero lost packets |
| Re-placement: 3 removals, 3 repeats each | Variation reported for each feature |
| Firmware vs. PC model output | Match within 0.1 rep |
| Unseen-session prediction | Meets the section 7 targets |

## 10. Order of work

1. Confirm the four board checks in section 2 and give me a clear "order" or "don't order".
2. Update the case for section 3, then run the modal and tolerance checks.
3. Re-run the noise, battery and memory estimates at the new settings.
4. Update the design doc: scope, sensor settings, battery, case requirements, test plan.
5. Write the firmware in this order: drivers, timestamps, raw streaming, features, model.
6. Build the app's recording and labelling screens before the prediction screen.
7. Bring up the board, run the sensor tests, collect data, train, then deploy the model.

Reply first with the result of step 1 and the list of case changes you are making.
