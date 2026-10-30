#include "ptt_core.h"
#include <assert.h>
#include <stdio.h>
int main(void)
{
    ptt_state_t s = {0};
    ptt_begin(&s, 0); uint32_t first = s.session;
    assert(s.phase == PTT_REQUESTED && s.held);
    assert(!ptt_ready(&s, first+1, 100));
    ptt_release(&s); assert(!ptt_ready(&s, first, 101));
    ptt_tick(&s, 102, true, false, true); assert(s.phase == PTT_IDLE);
    ptt_begin(&s, 200); assert(!ptt_ready(&s, first, 300));
    assert(ptt_ready(&s, s.session, 300));
    assert(ptt_lease(&s, s.session, 2000));
    ptt_release(&s); ptt_tick(&s, 2100, true, true, false); assert(s.phase == PTT_ENDING);
    ptt_tick(&s, 2120, true, false, true); assert(s.phase == PTT_IDLE);
    ptt_begin(&s, 3000); ptt_tick(&s, 8000, true, false, true); assert(s.phase == PTT_ERROR);
    assert(!ptt_ready(&s,s.session,8001)); ptt_release(&s); ptt_tick(&s,8002,true,false,true);
    ptt_begin(&s,9000); assert(ptt_ready(&s,s.session,9100));
    ptt_tick(&s,12100,true,true,false); assert(s.phase == PTT_ERROR);
    assert(!ptt_lease(&s,s.session,12101));
    ptt_release(&s); ptt_tick(&s,12200,true,false,true);
    ptt_begin(&s,13000); assert(ptt_ready(&s,s.session,13100));
    ptt_tick(&s,13101,false,true,false); assert(s.phase == PTT_ERROR);
    ptt_release(&s); ptt_tick(&s,13200,true,false,true);
    ptt_begin(&s,14000); assert(ptt_ready(&s,s.session,14100));
    for (unsigned long long t = 16000; t < 74000; t += 2000) assert(ptt_lease(&s,s.session,t));
    ptt_tick(&s,74100,true,true,false); assert(s.phase == PTT_ERROR);
    puts("PASS: release-before-READY, stale session, mic/joystick restore order, prepare timeout, lease loss, disconnect");
}
