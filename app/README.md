# EMG Patch for iPhone

Records from the EMG patch: connects over Bluetooth, shows activation and reps live, saves
leg-press sets with their labels for training the reps-left model, and exports them.

**Status:** the package (`EMGPatchKit`) builds and is unit-tested on Linux. The app itself has
never been compiled for iOS or run on a phone, and nothing has talked to a real patch.

| Folder | What is in it |
|---|---|
| `EMGPatchKit/` | Swift package, Foundation only: protocol, session, recorder, exporter, mock patch, tests |
| `EMGPatch/` | SwiftUI app (iOS 17+) and the CoreBluetooth transport |
| `project.yml` | XcodeGen spec that makes the Xcode project |

## Using it

1. **Train** tab: tap **Connect patch**. The chip at the top right shows the patch and its
   battery; tap it for the connection, electrode contact and settings. Take the patch off the
   charger: it does not measure on USB power. With no patch, switch on **Demo mode** there.
2. **Start workout**. It takes about 2.5 s for the patch to wake.
3. **Start set**, lift, **End set**. The ring fills with how hard the muscle is working, with
   the rep count inside it; between sets it shows a rest timer. After each set a log opens:
   reps (filled in from the patch's count), weight, whether you hit failure, and how many more
   you could have done. Exercise, weight and unit carry over from the last set.
4. **Finish** ends the workout.
5. **History** tab: your workouts as cards. Open one to edit a set, share the CSV files or the
   raw recording as a zip, or delete it. Recordings are also in the Files app under On My
   iPhone > EMG Patch.

Recording continues with the screen locked. Swiping the app away stops it. If the connection
drops, the patch stops measuring: the recording is closed and kept, the app reconnects by
itself, and you start a new workout.

"Reps start by lowering" (patch settings) is off by default, as in the firmware. A leg press
that starts with the legs extended lowers first, so turn it on for that. "Save raw sensor data"
(Advanced) is on by default; it is what the reps-left model is trained from.

## Test the package

On a Mac with Xcode, or on Linux with a Swift 5.9+ toolchain from swift.org:

```
cd EMGPatchKit
swift test
```

Some tests compare against the rest of the repository and need `gcc` and `python3`: the
firmware's C packet layouts and model loader, `tools/emgproto.py`, and
`tools/emg_logger.py` (run on the same packets, with a stand-in for `bleak`; the CSV files
must match byte for byte). Without the tool they are skipped.

## Install on your iPhone without a Mac

Every push to `main` is built on one of GitHub's Macs (`.github/workflows/ios.yml`). The
result is published as an unsigned app file:

    https://github.com/akkhilmorkonda/emgP/releases/download/latest-build/EMGPatch.ipa

[Sideloadly](https://sideloadly.org) signs that file with your Apple ID and installs it from a
Windows PC. It is a third-party tool, and it asks for an Apple ID: its own site suggests using
a separate one made for this.

1. On Windows, install iTunes and iCloud **from apple.com**, not the Microsoft Store, then
   restart. Install Sideloadly.
2. Plug the iPhone in with a cable, unlock it, and tap **Trust**.
3. Download `EMGPatch.ipa` from the link above and drag it onto Sideloadly. Enter the Apple ID,
   leave automatic refresh on, and press Start.
4. On the iPhone: Settings > General > **VPN & Device Management** > trust your Apple ID, and
   Settings > Privacy & Security > **Developer Mode** > on (the phone restarts).
5. Open EMG Patch and allow Bluetooth.

With a free Apple ID the app stops opening after 7 days. Sideloadly re-signs it by itself when
the PC is on and the phone is on the same Wi-Fi or plugged in; otherwise repeat step 3. Your
recordings are kept. To update to a newer build, repeat step 3 with the new file.

## Build the app on a Mac

You need Xcode 16 or later (from the App Store). The Xcode project is checked in, so nothing
else has to be installed:

```
git clone https://github.com/akkhilmorkonda/emgP.git
open emgP/app/EMGPatch.xcodeproj
```

The project and `Info.plist` are generated from `project.yml` by
[XcodeGen](https://github.com/yonaskolb/XcodeGen). After adding or removing source files, or to
change a setting, edit `project.yml` and run `xcodegen` in `app/` (`brew install xcodegen`),
then commit the result.

### In the simulator

Pick an iPhone simulator at the top of the Xcode window and press Run (⌘R). The simulator has
no Bluetooth, so **Demo mode** is on by default there. Press **Start workout**, then
**Start set**: the demo patch lifts 10 reps that slow down to failure in about 35 s.

### On your iPhone, with a free Apple ID

1. Xcode > Settings > Accounts: add your Apple ID.
2. Select the EMGPatch project > target **EMGPatch** > **Signing & Capabilities** > Team:
   your "(Personal Team)". `xcodegen` clears this; to keep it, put your team ID in
   `DEVELOPMENT_TEAM` in `project.yml`.
3. Plug in the iPhone, tap **Trust** on it, and pick it as the run destination.
4. On the iPhone: Settings > Privacy & Security > **Developer Mode** > on (it restarts). The
   switch appears once the phone has been connected to Xcode.
5. Press Run. The first time, allow your developer certificate on the phone under Settings >
   General > **VPN & Device Management**, then Run again.
6. Allow Bluetooth when the app asks.

An app installed with a free Apple ID **expires after 7 days**. Plug in and press Run again;
recordings stay as long as you do not delete the app.

## Recording folder

One folder per Start, named `yyyy-MM-dd_HH-mm-ss_<mode>`. All binary numbers are
little-endian.

| File | Contents |
|---|---|
| `meta.json` | Settings, loss counts, fitted rates, sets and labels |
| `emg.bin` | Raw EMG (training mode) |
| `imu.bin` | Raw IMU (training mode) |
| `timestamps.bin` | (sample index, patch clock) pairs |
| `act.csv` | `index,activation_uV`, 50 per second |
| `reps.csv` | `set,rep,reps_left,confident,model,start_frame,end_frame` and the 23 features |

### Binary files

Each starts with 8 bytes: 4 ASCII characters (`EMG1`, `IMU1`, `TSP1`), `u16` version (1),
`u16` bytes per sample or record (3, 12, 12).

`emg.bin` and `imu.bin` are then a run of blocks, one per packet received:

| Type | Field |
|---|---|
| u32 | index of the first sample since START |
| u16 | sample count |
| u16 | packet header flags: 1 timestamp valid, 2 late, 4 samples lost before this block |
| count × sample | EMG: int24 ADS1292 counts (× 0.048081 = µV). IMU: 6 × int16: gyro x y z (16.4 per °/s), accel x y z (4096 per g) |

A lost packet shows as a jump in the index. The IMU stream does not start at 0 (the patch
discards the frames from its 1.5 s start-up, so the first is near 600), and frames lost to a
FIFO overflow on the patch show only as flag 4.

`timestamps.bin` records: `u8` stream (1 EMG, 2 IMU, 3 activation), `u8` header flags, `u16`
zero, `u32` sample index, `u32` t_us. The clock wraps every 71.6 minutes. Fit a line through
each stream's pairs, leaving out the late ones (flag 2), to put both sensors on one time base.

A record cut off at the end of a file (the app was killed) can be ignored.

### meta.json

```json
{
  "formatVersion": 1, "appVersion": "1.0", "protocolVersion": 1,
  "startTime": "2026-12-26T22:30:00Z", "endTime": "2026-12-26T22:41:12Z",
  "deviceName": "EMG Patch", "mode": "training", "notch": true, "lowerFirst": true,
  "modelVersion": 0, "complete": true,
  "streams": {"emg": {"packets": 1, "lostPackets": 0, "samples": 40,
                      "missingSamples": 0, "gapFlags": 0},
              "imu": {}, "activation": {}, "reps": {}},
  "emgRateHz": 2000.6, "imuRateHz": 399.4, "patchDroppedPackets": 0,
  "sets": [{"number": 1,
            "emgStart": 2000, "emgEnd": 92000, "imuStart": 1000, "imuEnd": 19000,
            "activationStart": 50, "activationEnd": 2300,
            "startSeconds": 3.5, "endSeconds": 48.5, "detectedReps": 10,
            "label": {"exercise": "Leg press", "load": 270, "loadUnit": "lb", "reps": 10,
                      "reachedFailure": true, "repsLeftGuess": 0, "notes": ""}}]
}
```

(`imu`, `activation` and `reps` have the same fields as `emg`.) Start indices are inclusive,
end indices exclusive, in the patch's sample numbering. Unknown values are left out, not
written as null: `emgStart` and friends in normal mode, `label` on an unlabelled set,
`stopReason` after a normal stop, `complete` stays false if the app was killed.

Set boundaries are the last samples the phone had received when the button was tapped, so
they trail the patch by the Bluetooth delay (expected to be under 0.1 s, not measured).

### CSV export

The export writes the files `tools/emg_logger.py` writes (`_emg`, `_imu`, `_act`, `_reps`,
`_timestamps`, same columns and number formatting) plus `_sets.csv` with the labels.
