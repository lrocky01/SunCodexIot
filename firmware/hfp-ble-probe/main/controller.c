#include "probe.h"
#include "controller_core.h"
#include "power_core.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "esp_log.h"
#include "freertos/FreeRTOS.h"
#include <string.h>

typedef struct { uint32_t id; uint8_t code; uint64_t at; } action_t;
static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;
static action_t actions[8];
static unsigned action_count;
static uint32_t boot_id, event_id;
static uint8_t snapshot[20];
static probe_controller_stats_t state;
static probe_motion_sample_t motion;
static bool a_down, center_armed, center_down;
static unsigned center_stable, center_samples;
static int32_t center_sum[2];
static uint16_t center_min[2], center_max[2], center[2];
static uint32_t last_poll;
static uint64_t last_poll_at;
static ctrl_tilt_t tilt;
static unsigned fine_speed_percent=80;
static uint64_t now_ms(void) { return esp_timer_get_time()/1000; }
static void put32(uint8_t *p, uint32_t v) { for (unsigned i=0;i<4;i++) p[i]=v>>(8*i); }
void probe_controller_init(void)
{
    boot_id = esp_random(); event_id = esp_random();
    state.imu_ready = probe_imu_init() == ESP_OK;
    ESP_LOGI("controller", "input boot=%lu; keep stick centered at startup; B double toggles gyro", (unsigned long)boot_id);
}
probe_controller_stats_t probe_controller_stats(void)
{
    portENTER_CRITICAL(&lock); probe_controller_stats_t copy=state; portEXIT_CRITICAL(&lock); return copy;
}
probe_motion_sample_t probe_controller_motion(void)
{
    portENTER_CRITICAL(&lock); probe_motion_sample_t copy=motion; portEXIT_CRITICAL(&lock); return copy;
}
unsigned probe_controller_fine_speed(void)
{
    portENTER_CRITICAL(&lock);unsigned value=fine_speed_percent;portEXIT_CRITICAL(&lock);return value;
}
esp_err_t probe_controller_set_fine_speed(unsigned percent)
{
    if(percent<25 || percent>100) return ESP_ERR_INVALID_ARG;
    portENTER_CRITICAL(&lock);fine_speed_percent=percent;portEXIT_CRITICAL(&lock);return ESP_OK;
}
void probe_controller_set_a(bool down) { a_down=down; }
void probe_controller_action(uint8_t code)
{
    if ((probe_ble_flags() & 7) != 7) return;
    portENTER_CRITICAL(&lock);
    if (action_count < 8) actions[action_count++] = (action_t){++event_id, code, now_ms()};
    portEXIT_CRITICAL(&lock);
    ESP_LOGI("controller", "physical action=%u event=%lu", code, (unsigned long)event_id);
}
esp_err_t probe_controller_ack(uint32_t id)
{
    portENTER_CRITICAL(&lock);
    if (action_count && actions[0].id == id) {
        memmove(actions, actions+1, --action_count*sizeof(*actions));
    }
    portEXIT_CRITICAL(&lock);
    return ESP_OK; /* Late ACK is harmless; never apply it to a different event. */
}
void probe_controller_toggle_gyro(void)
{
    portENTER_CRITICAL(&lock);
    state.gyro_enabled = !state.gyro_enabled;
    state.gyro_calibrated=false;
    ctrl_tilt_reset(&tilt);
    bool enabled=state.gyro_enabled;
    portEXIT_CRITICAL(&lock);
    ESP_LOGI("controller", "gyro=%u; tilt: hold current grip for 0.4s to center", enabled);
}
void probe_controller_pack(uint8_t out[20])
{
    portENTER_CRITICAL(&lock); memcpy(out,snapshot,20); portEXIT_CRITICAL(&lock);
}
void probe_controller_tick(void)
{
    probe_joy_stats_t joy=probe_joy_stats();
    probe_controller_stats_t copy=probe_controller_stats();
    uint64_t now=now_ms();
    bool blocked=a_down || probe_ptt_phase()!=0;
    int8_t x=0,y=0,gx=0,gy=0;
    if (joy.polls != last_poll) { last_poll=joy.polls; last_poll_at=now; }
    bool valid=joy.ready && !joy.fault && now-last_poll_at<100;
    if (valid && !blocked) {
        uint16_t raw[2]={(uint16_t)joy.x,(uint16_t)joy.y};
        if (!copy.joy_calibrated && joy.button && raw[0]>512 && raw[0]<3583 && raw[1]>512 && raw[1]<3583) {
            if (!center_samples) {
                for(unsigned i=0;i<2;i++) {center_sum[i]=0;center_min[i]=center_max[i]=raw[i];}
            }
            bool stable=true;
            for(unsigned i=0;i<2;i++) {
                if(raw[i]<center_min[i]) center_min[i]=raw[i];
                if(raw[i]>center_max[i]) center_max[i]=raw[i];
                if(center_max[i]-center_min[i]>96) stable=false;
                center_sum[i]+=raw[i];
            }
            if(!stable) center_samples=0;
            else if(++center_samples>=40) {
                center[0]=center_sum[0]/40;center[1]=center_sum[1]/40;
                portENTER_CRITICAL(&lock);state.joy_calibrated=true;portEXIT_CRITICAL(&lock);
                copy.joy_calibrated=true;
                ESP_LOGI("controller","software ADC center=%u,%u; HAT calibration not written",center[0],center[1]);
            }
        }
        if(copy.joy_calibrated) {x=ctrl_axis(raw[0],center[0]);y=ctrl_axis(raw[1],center[1]);}
        bool down=joy.button==0;
        if(!center_armed) {if(!down) {center_armed=true;center_down=false;center_stable=0;}}
        else if(down==center_down) center_stable=0;
        else if(++center_stable>=3) {
            center_down=down;center_stable=0;
            if(!down) probe_controller_action(3);
        }
    } else {center_armed=false;center_stable=0;}
    if(blocked && copy.gyro_enabled) {
        ctrl_tilt_reset(&tilt);
        portENTER_CRITICAL(&lock);state.gyro_calibrated=false;portEXIT_CRITICAL(&lock);
    }
    if(copy.gyro_enabled && copy.imu_ready && !blocked) {
        float rates[3],gravity[3];
        if(probe_imu_read(rates,gravity)==ESP_OK) {
            bool was_ready=tilt.ready;
            ctrl_tilt_step(&tilt,gravity,&gx,&gy);
            unsigned speed=probe_controller_fine_speed();
            gx=ctrl_tilt_speed_command(gx,speed);gy=ctrl_tilt_speed_command(gy,speed);
            portENTER_CRITICAL(&lock);state.gyro_calibrated=tilt.ready;portEXIT_CRITICAL(&lock);
            if(!was_ready && tilt.ready) ESP_LOGI("controller","tilt center ready roll=%.1f pitch=%.1f",tilt.roll,tilt.pitch);
            portENTER_CRITICAL(&lock);
            motion.valid=true;motion.at_ms=(uint32_t)now;
            memcpy(motion.rates,rates,sizeof(rates));memcpy(motion.gravity,gravity,sizeof(gravity));
            memset(motion.bias,0,sizeof(motion.bias)); /* Tilt uses gravity; no gyro bias estimate. */
            portEXIT_CRITICAL(&lock);
        } else {gx=gy=0;}
    }
    if (probe_motion_active(x,y,gx,gy,center_down && center_armed)) probe_display_activity();
    uint8_t out[20]={3,0,0,0};
    copy=probe_controller_stats();
    out[1]=(valid && copy.joy_calibrated ? 1:0)|(copy.gyro_enabled?2:0)|(copy.imu_ready?4:0)|
           (blocked?8:0)|(center_down && center_armed?16:0)|
           ((!copy.joy_calibrated || (copy.gyro_enabled && !copy.gyro_calibrated))?32:0)|(a_down?64:0);
    out[16]=(uint8_t)x;out[17]=(uint8_t)y;out[18]=(uint8_t)gx;out[19]=(uint8_t)gy;
    put32(out+4,boot_id);put32(out+12,(uint32_t)now);
    bool connected=(probe_ble_flags()&1)!=0;
    portENTER_CRITICAL(&lock);
    while(action_count && (now-actions[0].at>2000 || !connected))
        memmove(actions,actions+1,--action_count*sizeof(*actions));
    if(action_count) {
        out[2]=actions[0].code;out[3]=(now-actions[0].at)/100;
        put32(out+8,actions[0].id);
    }
    memcpy(snapshot,out,20);
    portEXIT_CRITICAL(&lock);
}
