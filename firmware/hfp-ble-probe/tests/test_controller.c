#include "controller_core.h"
#include <assert.h>
#include <stdio.h>
#include <math.h>
static void gravity(float roll,float pitch,float g[3])
{
    roll/=57.2957795f;pitch/=57.2957795f;
    g[0]=-sinf(roll);g[1]=cosf(roll)*sinf(pitch);g[2]=cosf(roll)*cosf(pitch);
}
static void settle(ctrl_tilt_t *s,float roll,float pitch,int8_t *x,int8_t *y)
{
    float g[3];gravity(roll,pitch,g);
    for(unsigned n=0;n<50;n++) ctrl_tilt_step(s,g,x,y);
}
static void test_tilt(void)
{
    ctrl_tilt_t s={0};int8_t x,y;float g[3];gravity(0,60,g);
    for(unsigned n=0;n<19;n++) assert(!ctrl_tilt_step(&s,g,&x,&y) && x==0 && y==0);
    assert(ctrl_tilt_step(&s,g,&x,&y) && s.ready && x==0 && y==0);
    settle(&s,6,60,&x,&y);assert(x>=59 && x<=61 && y==0);
    settle(&s,-6,60,&x,&y);assert(x<=-59 && x>=-61 && y==0);
    settle(&s,0,66,&x,&y);assert(x==0 && y<=-59 && y>=-61);
    settle(&s,0,54,&x,&y);assert(x==0 && y>=59 && y<=61);
    settle(&s,6,61,&x,&y);assert(x>0 && y==0); /* cross-axis suppression */
    settle(&s,6,66,&x,&y);assert(x>0 && y<0); /* deliberate diagonal */
    settle(&s,0,60,&x,&y);assert(x==0 && y==0); /* neutral stops */
    ctrl_tilt_reset(&s);settle(&s,8,88,&x,&y);assert(x==0 && y==0);
    settle(&s,8,94,&x,&y);assert(x==0 && y<=-59 && y>=-61); /* crosses upright */
    ctrl_tilt_reset(&s);settle(&s,0,179,&x,&y);settle(&s,0,-176,&x,&y);
    assert(x==0 && y<=-49 && y>=-51); /* angle wrap */
    float bad[3]={NAN,0,1};assert(!ctrl_tilt_step(&s,bad,&x,&y) && x==0 && y==0);
    ctrl_tilt_reset(&s);
    for(unsigned n=0;n<100;n++) {gravity(0,n*.3f,g);ctrl_tilt_step(&s,g,&x,&y);assert(!s.ready);}
    settle(&s,0,65,&x,&y);assert(s.ready && x==0 && y==0);
    ctrl_tilt_reset(&s); /* PTT pause or B toggle must require a new center. */
    assert(!s.ready);settle(&s,-5,80,&x,&y);assert(s.ready && x==0 && y==0);
    settle(&s,30,80,&x,&y);assert(x==127);
    puts("PASS: tilt current-grip center, upright/wrap, four directions, deadzone, cross-axis, diagonal, reset and malformed input");
}
static uint64_t now;
static unsigned drive(ctrl_buttons_t *s,bool a,bool b,unsigned ticks)
{
    unsigned events=0;
    for(unsigned i=0;i<ticks;i++) {now+=20;events|=ctrl_buttons_step(s,a,b,now);}
    return events;
}
int main(void)
{
    test_tilt();
    assert(ctrl_tilt_speed_command(127,80)==110 && ctrl_tilt_speed_command(-127,80)==-110);
    for(int v=0;v<=127;v++) {
        int slow=ctrl_tilt_speed_command(v,80);
        assert(slow>=0 && slow<=v && ctrl_tilt_speed_command(-v,80)==-slow);
        if(v<=20) assert(slow==0);
        if(v>20) assert(ctrl_tilt_speed_command(v,100)==v);
    }
    puts("PASS: runtime fine speed preserves sign/neutral, bounded 80-percent curve, 100-percent restoration");
    ctrl_buttons_t s={0};
    assert(!drive(&s,true,false,1));assert(!drive(&s,false,false,3)); /* bounce */
    assert(!drive(&s,true,false,5));assert(drive(&s,false,false,3)==CTRL_A_CLICK);
    assert(!drive(&s,false,false,20));
    assert(drive(&s,true,false,30)==CTRL_A_HOLD);
    assert(!drive(&s,true,false,100));
    assert(drive(&s,false,false,3)==CTRL_A_UP); /* Never CLICK on long release. */
    s=(ctrl_buttons_t){0};
    assert(!drive(&s,false,true,5));assert(!drive(&s,false,false,3));
    assert(!drive(&s,false,false,10));assert(!drive(&s,false,true,5));
    assert(drive(&s,false,false,3)==CTRL_B_DOUBLE);
    assert(!drive(&s,false,false,30)); /* No delayed B single after double. */
    assert(!drive(&s,false,true,5));assert(!drive(&s,false,false,3));
    assert(drive(&s,false,false,18)==CTRL_B_CLICK);
    assert(!drive(&s,false,false,20));
    assert(drive(&s,false,true,160)==CTRL_B_HOLD);
    assert(!drive(&s,false,false,30)); /* Pairing must not also switch chats. */
    s=(ctrl_buttons_t){0};
    assert(!drive(&s,false,true,5));assert(!drive(&s,false,false,3));
    assert(!drive(&s,false,false,5));
    assert(drive(&s,false,true,160)==CTRL_B_HOLD); /* second press held -> pair only */
    assert(!drive(&s,false,false,30));
    assert(ctrl_axis(2000,2000)==0 && ctrl_axis(4095,2000)==127 && ctrl_axis(0,2000)==-127);
    assert(ctrl_axis(65535,2000)==0 && ctrl_axis(2000,0)==0);
    puts("PASS: A tap/hold exclusion, debounce, B single/double/hold exclusion, ADC bounds");
}
