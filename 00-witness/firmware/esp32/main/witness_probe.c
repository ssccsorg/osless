#include "witness_probe.h"

#include "esp32/rom/gpio.h"
#include "soc/gpio_reg.h"
#include "soc/gpio_struct.h"

#define STROBE 25
#define ID0 26
#define ID1 27
#define ID2 14
#define ID3 12
#define TAG0 13
#define TAG1 15
#define TAG2 2
#define TAG3 4
#define TAG4 16
#define TAG5 17
#define TAG6 18
#define TAG7 19

static uint32_t data_mask(uint8_t id, uint8_t tag) {
    static const uint8_t id_pin[4] = {ID0, ID1, ID2, ID3};
    static const uint8_t tag_pin[8] = {TAG0, TAG1, TAG2, TAG3, TAG4, TAG5, TAG6, TAG7};
    uint32_t m = 0;
    for (int i = 0; i < 4; i++) if (id & (1u << i)) m |= 1u << id_pin[i];
    for (int i = 0; i < 8; i++) if (tag & (1u << i)) m |= 1u << tag_pin[i];
    return m;
}

static inline void drive(uint32_t mask) {
    uint32_t cur = REG_READ(GPIO_OUT_REG);
    GPIO_OUT_W1TS_REG = mask & ~cur;
    GPIO_OUT_W1TC_REG = ~mask & cur;
}

void probe_init(void) {
    static const uint8_t pins[] = {STROBE, ID0, ID1, ID2, ID3,
                                   TAG0, TAG1, TAG2, TAG3, TAG4, TAG5, TAG6, TAG7};
    for (unsigned i = 0; i < sizeof pins; i++) {
        gpio_matrix_out(pins[i], SIG_GPIO_OUT_IDX, 0, 0);
        GPIO.enable_w1ts = 1u << pins[i];
    }
    drive(0);
}

void probe_emit(uint8_t id, uint8_t tag) {
    uint32_t m = data_mask(id, tag);
    drive(m);
    __asm__ __volatile__("nop; nop; nop; nop;");
    drive(m | (1u << STROBE));
    __asm__ __volatile__("nop; nop; nop; nop; nop; nop; nop; nop;");
    drive(m);
}

void probe_spin(uint32_t cycles) {
    for (volatile uint32_t i = 0; i < cycles; i++) __asm__ __volatile__("nop");
}
