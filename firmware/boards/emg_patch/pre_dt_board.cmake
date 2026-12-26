# SPIM0/TWIM0 and SPIM1/TWIM1 share addresses; only one of each pair is enabled.
list(APPEND EXTRA_DTC_FLAGS "-Wno-unique_unit_address_if_enabled")
