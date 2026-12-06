/* Pin map. The FPGA side is rtl/w_pins.lpf and tools/check_pins.py keeps both
   sides in step with the top-level ports.
     STROBE 25   ID 5 6 14 12   TAG 13 15 2 4 16 17 18 7
   GPIO26 to GPIO32 are the in-package flash bus on an ESP32-S3, so the id bits
   sit on 5 and 6 and the last tag bit on 7. The driver holds the payload
   stable around the strobe edge so the observer samples one coherent pair. */
#ifndef WITNESS_PROBE_H
#define WITNESS_PROBE_H

#include <stdint.h>

void probe_init(void);
void probe_emit(uint8_t id, uint8_t tag);
void probe_spin(uint32_t cycles);
int  probe_selftest(uint32_t *high, uint32_t *low);

#endif
