#include "witness_probe.h"

#include "sdkconfig.h"
#include "esp_rom_gpio.h"
#include "soc/gpio_reg.h"
#include "soc/gpio_sig_map.h"
#include "soc/soc.h"

/* ESP32-S3. GPIO26 to GPIO32 are the in-package flash bus, GPIO19 and GPIO20
   are native USB, and GPIO0, 3, 45, 46 strap the boot mode, so none of them
   can carry an event line. */
#define STROBE 25
#define ID0 5
#define ID1 6
#define ID2 14
#define ID3 12
#define TAG0 13
#define TAG1 15
#define TAG2 2
#define TAG3 4
#define TAG4 16
#define TAG5 17
#define TAG6 18
#define TAG7 7

static const uint8_t k_pin_all[] = {STROBE, ID0, ID1, ID2, ID3,
                                    TAG0, TAG1, TAG2, TAG3, TAG4, TAG5, TAG6, TAG7};

static uint32_t all_mask(void) {
    uint32_t m = 0;
    for (unsigned i = 0; i < sizeof k_pin_all; i++) m |= 1u << k_pin_all[i];
    return m;
}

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
    REG_WRITE(GPIO_OUT_W1TS_REG, mask & ~cur);
    REG_WRITE(GPIO_OUT_W1TC_REG, ~mask & cur);
}

void probe_init(void) {
    for (unsigned i = 0; i < sizeof k_pin_all; i++) {
        esp_rom_gpio_pad_select_gpio(k_pin_all[i]);
        esp_rom_gpio_connect_out_signal(k_pin_all[i], SIG_GPIO_OUT_IDX, false, false);
        REG_WRITE(GPIO_ENABLE_W1TS_REG, 1u << k_pin_all[i]);
    }
    drive(0);
}

/* The observer samples through two flops at 25 MHz, so a level needs 80 ns to
   resolve. Holding 1 us on both sides of the edge leaves an order of
   magnitude of margin and costs 2 us per event. */
#define PROBE_HOLD_NS 1000
#define PROBE_HOLD_CYCLES \
    ((CONFIG_ESP_DEFAULT_CPU_FREQ_MHZ * PROBE_HOLD_NS + 999) / 1000)

static inline void hold(void) {
    for (uint32_t i = 0; i < PROBE_HOLD_CYCLES; i++) __asm__ __volatile__("nop");
}

/* A pad that cannot read back what it drives is not an event line, whatever
   the wire says, so the boot path checks all thirteen before a run starts. */
int probe_selftest(uint32_t *high, uint32_t *low) {
    uint32_t m = all_mask();
    drive(m);
    hold();
    *high = REG_READ(GPIO_IN_REG) & m;
    drive(0);
    hold();
    *low = REG_READ(GPIO_IN_REG) & m;
    return (*high == m) && (*low == 0);
}

void probe_emit(uint8_t id, uint8_t tag) {
    uint32_t m = data_mask(id, tag);
    drive(m);
    hold();
    drive(m | (1u << STROBE));
    hold();
    drive(m);
}

void probe_spin(uint32_t cycles) {
    for (volatile uint32_t i = 0; i < cycles; i++) __asm__ __volatile__("nop");
}
