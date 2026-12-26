# SPDX-License-Identifier: Apache-2.0
# First runner listed is the default. The Raspberry Pi Debug Probe is a CMSIS-DAP probe,
# so pyOCD and OpenOCD both work with it; J-Link works if you have one.
board_runner_args(pyocd "--target=nrf52832" "--frequency=1000000")
board_runner_args(jlink "--device=nRF52832_xxAA" "--speed=4000")
set(OPENOCD_NRF5_INTERFACE "cmsis-dap")
include(${ZEPHYR_BASE}/boards/common/pyocd.board.cmake)
include(${ZEPHYR_BASE}/boards/common/openocd-nrf5.board.cmake)
include(${ZEPHYR_BASE}/boards/common/jlink.board.cmake)
include(${ZEPHYR_BASE}/boards/common/nrfutil.board.cmake)
