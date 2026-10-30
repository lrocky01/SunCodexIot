/* Offline contract counterexample, NOT an ESP32/radio simulation.
 * Uses the real input scheduler. The SDK immediately reports local completion
 * after accepting a notification into lower layers; delivery can happen later.
 */
#include "input_tx_core.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static unsigned queued_before_delivery(bool local_completion)
{
    input_tx_t scheduler={0};
    bool pending=false;
    unsigned queued=0, peak=0;
    for (int64_t ms=0;ms<1000;ms+=20) {
        /* Local completion can release pending before any packet is delivered.
           The peer-gated control model keeps it until delivery, instead. */
        if(local_completion) pending=false;
        uint8_t sample[20]={3,5};
        sample[16]=ms<900?80:0;
        uint32_t timestamp=(uint32_t)ms;
        memcpy(sample+12,&timestamp,sizeof(timestamp));
        input_tx_normalize(sample);
        /* Chosen finite budget for the counterexample, not measured hardware
           credits. A local budget greater than one cannot enforce peer age. */
        unsigned credits=13-queued;
        if(!pending && credits && input_tx_due(&scheduler,sample,ms*1000,36,false,false)) {
            pending=true;
            input_tx_sent(&scheduler,sample,ms*1000);
            queued++;
            if(queued>peak) peak=queued;
        }
        assert(queued<=13);
    }
    return peak;
}

int main(void)
{
    unsigned local=queued_before_delivery(true), peer=queued_before_delivery(false);
    assert(local==10 && peer==1);
    printf("PASS: real scheduler + SDK completion contract allows %u queued snapshots despite one local pending; peer-gated control model %u. Not hardware proof.\n",local,peer);
    return 0;
}
