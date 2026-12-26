/* Cell voltage, charger detection and the status LED. */
#ifndef EMG_POWER_H
#define EMG_POWER_H

#include <stdbool.h>
#include <stdint.h>

#define POWER_CUTOFF_MV 3300 /* stop measuring below this cell voltage */
#define POWER_RESUME_MV 3500

int power_init(void);
/* Cell voltage in mV, or a negative error. */
int power_batt_mv(void);
uint8_t power_batt_percent(int mv);
/* True while USB power is attached. */
bool power_vbus_present(void);
/* One short LED flash. */
void power_led_flash(void);

#endif
