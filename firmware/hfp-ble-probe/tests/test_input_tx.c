#include "input_tx_core.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void base(uint8_t v[20]) {memset(v,0,20);v[0]=3;v[1]=5;}

int main(int argc,char **argv)
{
    input_tx_t s={0};uint8_t v[20];base(v);
    unsigned count=0;
    for(int i=0;i<=500;i++) {
        v[16]=(uint8_t)(i%2?1:-1);v[17]=(uint8_t)(i%3-1);
        v[18]=(uint8_t)(i%2?20:-20);v[19]=0;
        input_tx_normalize(v);
        assert(!v[16] && !v[17] && !v[18]);
        if(input_tx_due(&s,v,(int64_t)i*20000,36,false,false)) {
            input_tx_sent(&s,v,(int64_t)i*20000);count++;
        }
    }
    assert(count==21); /* first snapshot plus 2Hz, despite continuous ADC jitter */
    v[16]=11;v[17]=(uint8_t)-11;v[18]=21;v[19]=(uint8_t)-21;
    input_tx_normalize(v);
    assert(v[16]==11 && (int8_t)v[17]==-11 && v[18]==21 && (int8_t)v[19]==-21);
    puts("PASS: idle noise becomes a 2Hz heartbeat; every effective axis value is preserved");

    s=(input_tx_t){0};base(v);v[16]=100;
    assert(input_tx_due(&s,v,0,36,false,false));input_tx_sent(&s,v,0);
    assert(!input_tx_due(&s,v,80000,36,false,false));
    assert(input_tx_due(&s,v,100000,36,false,false));input_tx_sent(&s,v,100000);
    v[16]=0;
    assert(input_tx_due(&s,v,110000,36,false,false));input_tx_sent(&s,v,110000);
    v[2]=3;v[8]=1;
    assert(!input_tx_due(&s,v,130000,36,false,false));
    assert(input_tx_due(&s,v,150000,36,false,false));input_tx_sent(&s,v,150000);
    assert(input_tx_due(&s,v,190000,36,false,false));
    puts("PASS: moving snapshots stay within 100ms; release bypasses pacing; button retry remains 40ms");

    base(v);s=(input_tx_t){0};input_tx_sent(&s,v,1000000);
    v[16]=127;
    assert(!input_tx_due(&s,v,1020000,24,false,false));
    v[16]=0;v[17]=(uint8_t)-127;
    assert(input_tx_due(&s,v,1080000,24,false,false));
    assert(s.last[16]==0 && s.last[17]==0); /* unsent state never enters a FIFO */
    input_tx_sent(&s,v,1080000);assert(s.last[16]==0 && (int8_t)s.last[17]==-127);
    s.valid=false;assert(input_tx_due(&s,v,1080001,24,false,false));
    puts("PASS: delayed transmission uses the newest axes; reconnect starts with a fresh snapshot");

    base(v);s=(input_tx_t){0};input_tx_sent(&s,v,0);v[1]|=8;
    assert(!input_tx_due(&s,v,499999,36,true,true));
    assert(input_tx_due(&s,v,500000,36,true,true));input_tx_sent(&s,v,500000);
    assert(!input_tx_due(&s,v,2499999,36,true,true));
    assert(input_tx_due(&s,v,2500000,36,true,true));
    puts("PASS: native-dictation input pacing and paused heartbeat stay unchanged");

    if(argc==2) {
        FILE *f=fopen(argv[1],"r");assert(f);s=(input_tx_t){0};
        long long ms=0,first=-1,last=0;int x,y,gx,gy,flags,event;
        unsigned incoming=0,outgoing=0;
        while(fscanf(f,"%lld %d %d %d %d %d %d",&ms,&x,&y,&gx,&gy,&flags,&event)==7) {
            if(first<0) first=ms;last=ms;base(v);v[1]=(uint8_t)flags;v[2]=(uint8_t)event;
            v[16]=(uint8_t)x;v[17]=(uint8_t)y;v[18]=(uint8_t)gx;v[19]=(uint8_t)gy;
            input_tx_normalize(v);incoming++;
            if(input_tx_due(&s,v,ms*1000,36,false,false)) {
                input_tx_sent(&s,v,ms*1000);outgoing++;
            }
        }
        fclose(f);assert(incoming>0);
        printf("REPLAY: incoming=%u output=%u span_ms=%lld\n",incoming,outgoing,last-first);
    }
    return 0;
}
