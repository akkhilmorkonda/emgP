# SPDX-License-Identifier: Apache-2.0
cmake_minimum_required(VERSION 3.20.0)

find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(emg_patch)

target_sources(app PRIVATE
  src/main.c
  src/ads1292.c
  src/bmi270_fifo.c
  src/ble.c
  src/pipeline.c
  src/power.c
  src/tsync.c
)

# Bosch's BMI270 start-up image ships with Zephyr's own driver.
target_include_directories(app PRIVATE ${ZEPHYR_BASE}/drivers/sensor/bosch/bmi270)

add_subdirectory(lib/sigproc)
target_link_libraries(app PRIVATE sigproc)
