#include "standby_core.h"
#include <assert.h>
#include <stdio.h>

int main(void)
{
    assert(standby_action(599999,0,true,false)==STANDBY_ACTIVE);
    assert(standby_action(600000,0,true,false)==STANDBY_SLEEP);
    assert(standby_action(3599999,0,true,false)==STANDBY_SLEEP);
    assert(standby_action(3600000,0,true,false)==STANDBY_OFF);
    assert(standby_action(9999999,0,false,false)==STANDBY_ACTIVE);
    assert(standby_action(9999999,0,true,true)==STANDBY_ACTIVE);
    assert(standby_action(600000,599999,true,false)==STANDBY_ACTIVE);
    assert(standby_action(600000,600001,true,false)==STANDBY_ACTIVE);
    assert(standby_action(599899,UINT32_MAX-100,true,false)==STANDBY_SLEEP);
    assert(standby_action(3599899,UINT32_MAX-100,true,false)==STANDBY_OFF);
    assert(standby_action(100,UINT32_MAX-100,true,false)==STANDBY_ACTIVE);
    uint32_t last=0;
    assert(standby_step(7200000,&last,false,false)==STANDBY_ACTIVE && last==7200000);
    assert(standby_step(7200001,&last,true,false)==STANDBY_ACTIVE);
    assert(standby_step(7799999,&last,true,false)==STANDBY_ACTIVE);
    assert(standby_step(7800000,&last,true,false)==STANDBY_SLEEP);
    assert(standby_step(8000000,&last,true,true)==STANDBY_ACTIVE && last==8000000);
    assert(standby_step(8599999,&last,true,false)==STANDBY_ACTIVE);
    assert(standby_step(8600000,&last,true,false)==STANDBY_SLEEP);
    for (uint32_t idle=600000;idle<3600000;idle+=11111) {
        standby_retained_t s=standby_save(idle,80,true);
        assert(standby_saved_valid(&s));
        assert(s.idle_ms+s.sleep_ms==3600000);
        unsigned char *bytes=(unsigned char *)&s;
        for (unsigned byte=0;byte<sizeof(s);byte++) for (unsigned bit=0;bit<8;bit++) {
            bytes[byte]^=1U<<bit;assert(!standby_saved_valid(&s));bytes[byte]^=1U<<bit;
        }
    }
    standby_retained_t bad=standby_save(3600000,80,false);assert(!standby_saved_valid(&bad));
    bad=standby_save(0,80,false);assert(!standby_saved_valid(&bad));
    bad=standby_save(600000,101,false);assert(!standby_saved_valid(&bad));
    bad=standby_save(600000,24,false);assert(!standby_saved_valid(&bad));
    assert(!standby_saved_valid(NULL));
    standby_retained_t s=standby_save(600000,80,false);assert(s.sleep_ms==3000000);
    bool guard=true;
    for (unsigned i=0;i<1000;i++) assert(standby_consume_wake(&guard,true,false) && guard);
    assert(standby_consume_wake(&guard,false,true) && guard);
    assert(standby_consume_wake(&guard,false,false) && !guard);
    assert(!standby_consume_wake(&guard,true,false));
    for (unsigned n=0;n<256;n++) {
        assert((standby_outputs(n)&~0x0cU)==(n&~0x0cU));
        assert(!(standby_outputs(n)&0x0cU));
        assert((standby_mic_power(n)&~7U)==(n&~7U));
        assert(!(standby_mic_power(n)&7U));
    }
    puts("PASS:10min/1h exact boundaries, activity/concurrent/wrap, USB/unknown and busy inhibition");
    puts("PASS:50min timer remainder, retained state corruption rejection, full wake-press consumption");
    puts("PASS:peripheral rail masks preserve unrelated AXP outputs and mic control bits");
}
