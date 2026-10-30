#include "standby_core.h"
#include <stddef.h>

#define STANDBY_MAGIC 0x53544231U
static uint32_t checksum(const standby_retained_t *s)
{
    const uint32_t words[]={s->magic,s->idle_ms,s->sleep_ms,s->fine_speed,s->gyro};
    uint32_t hash=2166136261U;
    for (unsigned i=0;i<5;i++) for (unsigned byte=0;byte<4;byte++)
        hash=(hash^(uint8_t)(words[i]>>(byte*8)))*16777619U;
    return hash;
}
standby_action_t standby_action(uint32_t now,uint32_t last,bool battery,bool busy)
{
    uint32_t elapsed=now-last;
    if (!battery || busy || elapsed>INT32_MAX || elapsed<STANDBY_IDLE_MS) return STANDBY_ACTIVE;
    return elapsed>=STANDBY_OFF_MS ? STANDBY_OFF:STANDBY_SLEEP;
}
standby_action_t standby_step(uint32_t now,uint32_t *last,bool battery,bool busy)
{
    /* Charging, uncertain power and an in-progress recording are not unattended
       battery time. Unplugging after hours on USB must not switch off at once. */
    if (!battery || busy) *last=now;
    return standby_action(now,*last,battery,busy);
}
standby_retained_t standby_save(uint32_t idle,unsigned speed,bool gyro)
{
    standby_retained_t s={.magic=STANDBY_MAGIC,.idle_ms=idle,
        .sleep_ms=idle<STANDBY_OFF_MS?STANDBY_OFF_MS-idle:0,.fine_speed=speed,.gyro=gyro};
    s.checksum=checksum(&s);
    return s;
}
bool standby_saved_valid(const standby_retained_t *s)
{
    return s && s->magic==STANDBY_MAGIC && s->idle_ms>=STANDBY_IDLE_MS && s->idle_ms<STANDBY_OFF_MS &&
        s->sleep_ms==STANDBY_OFF_MS-s->idle_ms && s->fine_speed>=25 && s->fine_speed<=100 &&
        s->gyro<=1 && s->checksum==checksum(s);
}
bool standby_consume_wake(bool *guard,bool a,bool b)
{
    if (!*guard) return false;
    if (!a && !b) *guard=false;
    return true;
}
uint8_t standby_outputs(uint8_t outputs) { return outputs & (uint8_t)~0x0cU; }
uint8_t standby_mic_power(uint8_t control) { return control & (uint8_t)~0x07U; }
