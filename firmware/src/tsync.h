/* One 1 MHz hardware clock for both sensors (TIMER1), crystal-timed while measuring. */
#ifndef EMG_TSYNC_H
#define EMG_TSYNC_H

#include <stdbool.h>
#include <stdint.h>

#define TSYNC_CC_EMG 0 /* captured by ADS1292 DRDY through PPI */
#define TSYNC_CC_IMU 1 /* captured by BMI270 INT1 through PPI */
#define TSYNC_CC_NOW 3 /* software capture */

void tsync_init(void);
/* Starts the 16 MHz crystal and the timer. Returns true if the crystal is running. */
bool tsync_start(void);
void tsync_stop(void);
uint32_t tsync_now(void);
uint32_t tsync_captured(uint8_t cc);
uint32_t tsync_capture_task_addr(uint8_t cc);
bool tsync_on_crystal(void);

#endif
