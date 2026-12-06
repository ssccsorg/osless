/* One run per 'G' on the console, so the host can arm the observer first and
   the event count is fixed. The deadline and order contracts are evaluated
   from the arm, so a run that starts anywhere else would begin mid section. */
#include "witness_probe.h"

#include <stdio.h>

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs_flash.h"
#include "esp_event.h"
#include "esp_netif.h"
#include "esp_wifi.h"

#define LOOP_COUNT 300

static void scenario(void *arg) {
    (void)arg;
    for (;;) {
        int c;
        while ((c = fgetc(stdin)) != 'G') {
            if (c == EOF) vTaskDelay(pdMS_TO_TICKS(10));
        }
        for (uint32_t i = 0; i < LOOP_COUNT; i++) {
            uint8_t tag = (uint8_t)i;
            probe_emit(0, tag);
            probe_emit(1, tag);
            probe_spin(40);
            probe_emit(2, tag);
            probe_emit(3, tag);
        }
        printf("run: %d loops, %d events\n", LOOP_COUNT, LOOP_COUNT * 4);
        fflush(stdout);
    }
}

void app_main(void) {
    nvs_flash_init();
    probe_init();

    uint32_t high = 0, low = 0;
    int ok = probe_selftest(&high, &low);
    printf("probe ready: pads %s, driven 0x%05x read 0x%05x, released read 0x%05x\n",
           ok ? "ok" : "DEAD", (unsigned)(high | low), (unsigned)high, (unsigned)low);
    fflush(stdout);

    esp_netif_init();
    esp_event_loop_create_default();
    wifi_init_config_t cfg = WIFI_INIT_CONFIG_DEFAULT();
    esp_wifi_init(&cfg);
    esp_wifi_set_mode(WIFI_MODE_STA);
    esp_wifi_start();

    xTaskCreatePinnedToCore(scenario, "scenario", 4096, NULL, 5, NULL, 1);
}
