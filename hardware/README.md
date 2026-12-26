# Hardware

`emg_patch.py` generates `emg_patch.net` and `bom.csv`. This is the netlist snapshot of
24 December 2026 that the firmware's pin map (`firmware/boards/emg_patch/emg_patch.dts`) was
taken from. Later part-value changes (R14 to 100 kΩ, R7/R8 to 1 MΩ, input resistors to 100 kΩ,
the P512KV2 module) did not move any pin, and are not reflected here.

The KiCad project, Gerbers and order files live on the laptop in `Documents\Projects\EMG`.
Add them here to make this repository the full record.
