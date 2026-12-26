# Built as a plain static library inside the Zephyr app (add_subdirectory(lib/sigproc) after
# find_package(Zephyr)). The host tests use tests/host/Makefile instead.
add_library(sigproc STATIC
  sp_dsp.c
  emg_proc.c
  mmg_proc.c
  rep_detect.c
  rep_features.c
  fail_model.c
  sigproc.c
)
target_include_directories(sigproc PUBLIC .)
# Same compiler flags (CPU, FPU ABI, libc) as the rest of the firmware.
target_link_libraries(sigproc PRIVATE zephyr_interface)
