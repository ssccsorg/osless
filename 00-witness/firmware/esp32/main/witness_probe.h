/* Pin map. Mirror any change here in the board constraint file.
     STROBE 25   ID 26 27 14 12   TAG 13 15 2 4 16 17 18 19
   The driver holds the payload stable around the strobe edge so the observer
   samples one coherent (id, tag) pair. */
#ifndef WITNESS_PROBE_H
#define WITNESS_PROBE_H

#include <stdint.h>

void probe_init(void);
void probe_emit(uint8_t id, uint8_t tag);
void probe_spin(uint32_t cycles);

#endif
