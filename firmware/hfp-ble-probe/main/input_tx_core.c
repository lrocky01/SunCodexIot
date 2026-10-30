#include "input_tx_core.h"
#include <string.h>

void input_tx_normalize(uint8_t value[20])
{
    for (unsigned i=16;i<20;i++) {
        int axis=(int8_t)value[i];
        int dead=i<18?10:(value[0]==3?20:1);
        if (axis>=-dead && axis<=dead) value[i]=0;
    }
}

static bool moving(const uint8_t value[20])
{
    return value[16] || value[17] || value[18] || value[19];
}

bool input_tx_due(const input_tx_t *s,const uint8_t v[20],int64_t now,
                  uint16_t interval,bool sco,bool speaking)
{
    if (!s->valid) return true;
    int64_t elapsed=now-s->sent_us;
    bool changed=memcmp(s->last,v,12) || memcmp(s->last+16,v+16,4);
    bool motion=moving(v);
    if (speaking) return elapsed>=500000 && (changed || elapsed>=2000000);
    /* A stop and a new button state must not wait behind periodic movement. */
    bool stop=moving(s->last) && !motion;
    bool button=s->last[1]!=v[1] || v[2]!=0;
    if (stop) return true;
    if (button) return elapsed>=40000;
    int64_t minimum=(int64_t)interval*2500; /* two negotiated connection events */
    if (minimum<80000) minimum=80000;
    if (minimum>100000 || sco) minimum=100000;
    int64_t heartbeat=motion?100000:500000;
    return elapsed>=minimum && (changed || elapsed>=heartbeat);
}

void input_tx_sent(input_tx_t *s,const uint8_t v[20],int64_t now)
{
    memcpy(s->last,v,20);s->sent_us=now;s->valid=true;
}
