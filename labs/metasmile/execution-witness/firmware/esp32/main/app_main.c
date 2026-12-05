/* Scenario: hold a four phase contract under real interrupt and radio load.
   Phase ids 0..3 cycle in order; 0/1 and 2/3 are enter/exit pairs, so the
   observer also checks the pairing. The deadline budgets in the bitstream are
   2000 and 8000 observer cycles for phases 1 and 3. */
#include "witness_probe.h"

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs_flash.h"
#include "esp_event.h"
#include "esp_netif.h"
#include "esp_wifi.h"

static void scenario(void *arg) {
    (void)arg;
    uint8_t n = 0;
    for (;;) {
        probe_emit(0, n);
        probe_emit(1, n);
        probe_spin(40);
        probe_emit(2, n);
        probe_emit(3, n);
        n++;
    }
}

void app_main(void) {
    nvs_flash_init();
    probe_init();

    esp_netif_init();
    esp_event_loop_create_default();
    wifi_init_config_t cfg = WIFI_INIT_CONFIG_DEFAULT();
    esp_wifi_init(&cfg);
    esp_wifi_set_mode(WIFI_MODE_STA);
    esp_wifi_start();

    xTaskCreatePinnedToCore(scenario, "scenario", 4096, NULL, 5, NULL, 1);
}
