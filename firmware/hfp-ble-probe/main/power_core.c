#include "power_core.h"
#include <stddef.h>

static uint8_t estimate(unsigned voltage, unsigned charge)
{
    /* M5Unified AXP192_Class::getBatteryLevel voltage approximation.
       Derived approximation retains upstream MIT terms: third_party/m5unified/LICENSE.
       This is a shared-rail estimate, not two independent cell fuel gauges. */
    int level=voltage>3150 ? ((int)voltage-3075)*16/100 :
              (voltage>2690 ? ((int)voltage-2690)*27/1000 : 0);
    if (charge>16) level-=16; /* charge-current compensation, 0.5mA/LSB */
    return (uint8_t)(level<0 ? 0 : (level>100 ? 100 : level));
}
bool probe_power_sample(probe_power_t *s, const uint8_t status[2], const uint8_t adc[6], bool ok, uint32_t now)
{
    if (!s || !status || !adc || !ok) return false;
    unsigned voltage=((unsigned)adc[0]<<4)|(adc[1]&15U);
    unsigned charge=((unsigned)adc[2]<<5)|(adc[3]&31U);
    unsigned mv=(voltage*11U+5U)/10U;
    if (!(status[1]&0x20) || mv<2800 || mv>4450) { s->valid=false;s->filtered_voltage_q8=0;return false; }
    bool fresh=s->valid && (uint32_t)(now-s->at_ms)<=15000;
    s->filtered_voltage_q8=fresh ? (s->filtered_voltage_q8*3+voltage*256U)/4 : voltage*256U;
    uint8_t value=estimate((s->filtered_voltage_q8+128U)/256U,charge);
    if (fresh) {
        if (value>s->percent+2) value=s->percent+2;
        else if (s->percent>value+2) value=s->percent-2;
    }
    s->valid=true;s->charging=(status[1]&0x40)!=0;s->external_power=(status[0]&0xa0)!=0;
    s->percent=value;s->millivolts=(uint16_t)mv;s->charge_raw=(uint16_t)charge;s->discharge_raw=((uint16_t)adc[4]<<5)|(adc[5]&31U);s->at_ms=now;
    return true;
}
probe_power_t probe_power_visible(probe_power_t s, uint32_t now)
{
    if (!s.valid || (uint32_t)(now-s.at_ms)>15000) { s.valid=false;s.charging=false;s.external_power=false; }
    return s;
}

unsigned probe_backlight_target(uint32_t now,uint32_t last_activity,bool busy)
{
    (void)now;(void)last_activity;(void)busy;
    return PROBE_BACKLIGHT_MV;
}

bool probe_motion_active(int8_t x,int8_t y,int8_t gx,int8_t gy,bool center_down)
{
    return center_down || x>10 || x < -10 || y>10 || y < -10 ||
        gx>20 || gx < -20 || gy>20 || gy < -20;
}
