#include "probe.h"
#include "controller_core.h"
#include "standby.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "driver/gpio.h"
#include "esp_bt.h"
#include "esp_bt_main.h"
#include "esp_gap_bt_api.h"
#include "esp_console.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs_flash.h"

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static int64_t pairing_until;
static uint16_t acknowledgements;
static uint8_t last_command;

bool probe_pairing_allowed(void)
{
    int64_t now = esp_timer_get_time();
    portENTER_CRITICAL(&lock);
    bool allowed = now < pairing_until;
    portEXIT_CRITICAL(&lock);
    return allowed;
}

void probe_open_pairing(void)
{
    portENTER_CRITICAL(&lock);
    pairing_until = esp_timer_get_time() + 180000000LL;
    portEXIT_CRITICAL(&lock);
    probe_hfp_set_pairing(true);
    ESP_LOGI("probe", "pairing window open for 180s; source is still locally selectable");
}

esp_err_t probe_command(uint8_t command)
{
    if (probe_standby_requested()) return ESP_ERR_INVALID_STATE;
    esp_err_t err = ESP_OK;
    switch (command) {
    case 1: break;
    case 2: err = probe_audio_set_source(SOURCE_MIC); break;
    case 3: err = probe_audio_set_source(SOURCE_MUTE); break;
    case 4: err = probe_audio_set_source(SOURCE_TONE); break;
    case 5: err = probe_hfp_request_audio(true); break;
    case 6: err = probe_hfp_request_audio(false); break;
    default: return ESP_ERR_INVALID_ARG;
    }
    if (err == ESP_OK) {
        portENTER_CRITICAL(&lock);
        last_command = command;
        acknowledgements++;
        portEXIT_CRITICAL(&lock);
    }
    return err;
}

static void put16(uint8_t *p, uint16_t n) { p[0] = n; p[1] = n >> 8; }
static void put32(uint8_t *p, uint32_t n) { put16(p, n); put16(p + 2, n >> 16); }

void probe_pack_status(uint8_t out[PROBE_STATUS_SIZE], uint32_t seq)
{
    probe_audio_stats_t audio = probe_audio_stats();
    probe_hfp_stats_t hfp = probe_hfp_stats();
    memset(out, 0, PROBE_STATUS_SIZE);
    out[0] = 2;
    out[1] = audio.source;
    out[2] = hfp.service;
    out[3] = hfp.audio;
    out[4] = probe_ble_flags() | (probe_pairing_allowed() ? 8 : 0) | PROBE_FLAG_MUX
           | (audio.mic_active ? 16 : 0) | (probe_joy_stats().fault ? PROBE_FLAG_JOY_FAULT : 0);
    portENTER_CRITICAL(&lock);
    out[5] = last_command;
    put16(out + 6, acknowledgements);
    portEXIT_CRITICAL(&lock);
    put32(out + 8, seq);
    put32(out + 12, audio.underruns);
    put16(out + 16, audio.peak);
    put16(out + 18, esp_get_free_heap_size() / 1024);
}

static esp_err_t board_init(void)
{
    /* Boot without driving shared pins; capture task later owns I2C/PDM. */
    gpio_config_t shared = {
        .pin_bit_mask = (1ULL << 0) | (1ULL << 26) | (1ULL << 34), .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE, .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    esp_err_t err = gpio_config(&shared);
    if (err != ESP_OK) return err;
    gpio_config_t buttons = {
        .pin_bit_mask = (1ULL << 37) | (1ULL << 39), .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE, .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    err = gpio_config(&buttons);
    if (err != ESP_OK) return err;
    gpio_config_t led = { .pin_bit_mask = 1ULL << 10, .mode = GPIO_MODE_OUTPUT };
    err = gpio_config(&led);
    if (err == ESP_OK) gpio_set_level(GPIO_NUM_10, 1);
    return err;
}

static void monitor_task(void *arg)
{
    (void)arg;
    bool pairing_was_open = true;
    unsigned tick=0;
    ctrl_buttons_t buttons={0};
    for (;;) {
        if (probe_standby_gate(STANDBY_MONITOR)) {
            vTaskDelay(pdMS_TO_TICKS(20));continue;
        }
        bool a_down=gpio_get_level(GPIO_NUM_37)==0,b_down=gpio_get_level(GPIO_NUM_39)==0;
        bool consume=probe_standby_consume_buttons(a_down,b_down);
        unsigned actions=ctrl_buttons_step(&buttons,!consume && a_down,
                                           !consume && b_down,esp_timer_get_time()/1000);
        if (consume) { memset(&buttons,0,sizeof(buttons));actions=0; }
        if (buttons.a.down || buttons.b.down || actions) probe_display_activity();
        probe_controller_set_a(consume || buttons.a.down);
        if(actions & CTRL_A_HOLD) {
            probe_ptt_begin();
            ESP_LOGI("probe", "A long press: requesting Mac Dictate READY");
        }
        if(actions & CTRL_A_UP) {
            probe_ptt_release();
            ESP_LOGI("probe", "A released; stop mic and restore JoyC");
        }
        probe_ptt_tick();
        if((actions & CTRL_A_CLICK) && probe_ptt_phase()==0) probe_controller_action(1);
        if((actions & CTRL_B_CLICK) && probe_ptt_phase()==0 && !buttons.a.down) probe_controller_action(2);
        if(actions & CTRL_B_DOUBLE) probe_controller_toggle_gyro();
        if(actions & CTRL_B_HOLD) probe_open_pairing();
        probe_controller_tick();
        probe_ble_publish_input();
        bool pairing = probe_pairing_allowed();
        if (pairing_was_open && !pairing) probe_hfp_set_pairing(false);
        pairing_was_open = pairing;
        probe_audio_stats_t audio = probe_audio_stats();
        gpio_set_level(GPIO_NUM_10, audio.source == SOURCE_MUTE ? 1 : (tick / 10) % 2);
        if (tick % 5 == 0) probe_ble_publish_ptt();
        if (++tick % 50 == 0) probe_ble_publish();
        if (tick % 250 == 0) {
            probe_hfp_stats_t hfp = probe_hfp_stats();
            probe_joy_stats_t joy = probe_joy_stats();
            ESP_LOGI("probe", "JOY ready=%u paused=%u fault=%u x=%d y=%d button=%u polls=%"PRIu32" errors=%"PRIu32" resumes=%"PRIu32,
                joy.ready, joy.paused, joy.fault, joy.x, joy.y, joy.button, joy.polls, joy.errors, joy.resumes);
            ESP_LOGI("probe", "source=%u PDM=%u HFP=%u audio=%u BLE=0x%02x peak=%u underrun=%"PRIu32
                " dropped=%"PRIu32" readerr=%"PRIu32" heap=%"PRIu32" min=%"PRIu32" largest=%u stack=%u",
                audio.source, audio.mic_active, hfp.service, hfp.audio, probe_ble_flags(), audio.peak,
                audio.underruns, audio.dropped_samples, audio.read_errors,
                esp_get_free_heap_size(), esp_get_minimum_free_heap_size(),
                (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_8BIT),
                (unsigned)uxTaskGetStackHighWaterMark(NULL));
        }
        vTaskDelay(pdMS_TO_TICKS(20));
    }
}

static int source_command(int argc, char **argv)
{
    if (argc != 2) { printf("source mute|mic|tone (mic needs Mac HFP audio open; 60s limit)\n"); return 1; }
    if (!strcmp(argv[1], "mute")) return probe_command(3) == ESP_OK ? 0 : 1;
    if (!strcmp(argv[1], "mic")) return probe_command(2) == ESP_OK ? 0 : 1;
    if (!strcmp(argv[1], "tone")) return probe_command(4) == ESP_OK ? 0 : 1;
    return 1;
}

static int audio_command(int argc, char **argv)
{
    if (argc != 2 || (strcmp(argv[1], "on") && strcmp(argv[1], "off"))) {
        printf("audio on|off (requires HFP SLC)\n"); return 1;
    }
    esp_err_t err = probe_command(!strcmp(argv[1], "on") ? 5 : 6);
    printf("%s\n", esp_err_to_name(err));
    return err == ESP_OK ? 0 : 1;
}

static int pair_command(int argc, char **argv)
{
    (void)argc; (void)argv;
    probe_open_pairing();
    return 0;
}

static int inputs_command(int argc, char **argv)
{
    long seconds=0;
    if(argc>2) {printf("inputs [1..120 seconds]\n");return 1;}
    if(argc==2) {
        char *end=NULL;seconds=strtol(argv[1],&end,10);
        if(!argv[1][0] || *end || seconds<1 || seconds>120) {printf("inputs [1..120 seconds]\n");return 1;}
    }
    for(long sample=0;sample<(seconds ? seconds*10:1);sample++) {
        uint8_t value[20];probe_controller_pack(value);
        uint32_t input_ms=(uint32_t)value[12]|((uint32_t)value[13]<<8)|((uint32_t)value[14]<<16)|((uint32_t)value[15]<<24);
        printf("input flags=0x%02x event=%u age=%ums joy=%d,%d gyro=%d,%d at=%"PRIu32"\n",value[1],value[2],value[3]*100,
            (int8_t)value[16],(int8_t)value[17],(int8_t)value[18],(int8_t)value[19],input_ms);
        probe_input_tx_stats_t tx=probe_ble_input_tx_stats();
        printf("input_tx sent=%"PRIu32" no_credit=%"PRIu32" failed=%"PRIu32" interval=%u credits=%u\n",
            tx.submitted,tx.no_credit,tx.failed,tx.interval,tx.credits);
        probe_motion_sample_t m=probe_controller_motion();
        printf("motion ms=%"PRIu32" valid=%u age=%"PRIu32" raw=%.3f,%.3f,%.3f bias=%.3f,%.3f,%.3f g=%.3f,%.3f,%.3f\n",
            m.at_ms,m.valid,(uint32_t)(esp_timer_get_time()/1000)-m.at_ms,
            m.rates[0],m.rates[1],m.rates[2],m.bias[0],m.bias[1],m.bias[2],
            m.gravity[0],m.gravity[1],m.gravity[2]);
        if(seconds) vTaskDelay(pdMS_TO_TICKS(100));
    }
    return 0;
}
static int fine_speed_command(int argc,char **argv)
{
    if(argc>2) {printf("fine_speed [25..100 percent]\n");return 1;}
    if(argc==2) {
        char *end=NULL;long value=strtol(argv[1],&end,10);
        if(!argv[1][0] || *end || value<25 || value>100) {printf("fine_speed [25..100 percent]\n");return 1;}
        if(probe_controller_set_fine_speed((unsigned)value)!=ESP_OK) return 1;
    }
    printf("fine_speed=%u%%; RAM only, boot default=80%%; direction and neutral unchanged\n",probe_controller_fine_speed());
    return 0;
}

static int connect_command(int argc, char **argv)
{
    unsigned bytes[6];
    int consumed = 0;
    if (argc != 2 || sscanf(argv[1], "%2x:%2x:%2x:%2x:%2x:%2x%n",
        &bytes[0], &bytes[1], &bytes[2], &bytes[3], &bytes[4], &bytes[5], &consumed) != 6 ||
        argv[1][consumed] != '\0') {
        printf("connect aa:bb:cc:dd:ee:ff (your Mac Bluetooth address)\n"); return 1;
    }
    uint8_t address[6];
    for (unsigned i = 0; i < 6; i++) address[i] = (uint8_t)bytes[i];
    esp_err_t err = probe_hfp_connect(address);
    printf("%s\n", esp_err_to_name(err));
    return err == ESP_OK ? 0 : 1;
}

static void console_init(void)
{
    esp_console_repl_t *repl;
    esp_console_repl_config_t repl_config = ESP_CONSOLE_REPL_CONFIG_DEFAULT();
    repl_config.prompt = "stickc>";
    repl_config.task_stack_size = 4096;
    esp_console_dev_uart_config_t uart = ESP_CONSOLE_DEV_UART_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_console_new_repl_uart(&uart, &repl_config, &repl));
    const esp_console_cmd_t commands[] = {
        {.command = "source", .help = "Select mute, onboard mic (pauses JoyC), or 1kHz tone", .func = source_command},
        {.command = "audio", .help = "Request HFP audio on/off after SLC", .func = audio_command},
        {.command = "pair", .help = "Open 180s pairing window", .func = pair_command},
        {.command = "inputs", .help = "Read calibrated controller flags/axes; never inject input", .func = inputs_command},
        {.command = "fine_speed", .help = "Read/set tilt speed 25..100 percent; RAM only, boot default 80", .func = fine_speed_command},
        {.command = "connect", .help = "Connect HFP service to a known Mac Bluetooth address", .func = connect_command},
    };
    for (size_t i = 0; i < sizeof(commands)/sizeof(commands[0]); i++) {
        ESP_ERROR_CHECK(esp_console_cmd_register(&commands[i]));
    }
    ESP_ERROR_CHECK(esp_console_start_repl(repl));
}

void app_main(void)
{
    probe_standby_boot();
    ESP_LOGI("probe", "%s v%s; HAT ATTACHED / PTT MIC + JOYC MUX; boot source=MUTE", PROBE_NAME, PROBE_VERSION);
    /* Preserve existing bonds/data: never automatically erase NVS on failure. */
    ESP_ERROR_CHECK(nvs_flash_init());
    ESP_ERROR_CHECK(board_init());
    ESP_ERROR_CHECK(probe_display_init());
    probe_controller_init();
    probe_standby_restore_controller();
    esp_bt_controller_config_t config = BT_CONTROLLER_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_bt_controller_init(&config));
    ESP_ERROR_CHECK(esp_bt_controller_enable(ESP_BT_MODE_BTDM));
    ESP_ERROR_CHECK(esp_bt_sleep_disable());
    ESP_LOGI("probe", "controller modem sleep disabled; classic ACL policy keeps active");
    ESP_ERROR_CHECK(esp_bluedroid_init());
    ESP_ERROR_CHECK(esp_bluedroid_enable());
    ESP_ERROR_CHECK(esp_bt_gap_set_device_name(PROBE_NAME));
    ESP_ERROR_CHECK(probe_hfp_init());
    ESP_ERROR_CHECK(probe_audio_init());
    ESP_ERROR_CHECK(probe_ble_init());
    probe_ptt_init();
    probe_open_pairing();
    if (xTaskCreate(monitor_task, "probe_monitor", 4096, NULL, 3, NULL) != pdPASS) {
        ESP_LOGE("probe", "cannot create monitor task");
        abort();
    }
    console_init();
}
