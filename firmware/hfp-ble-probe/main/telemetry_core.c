#include "telemetry_core.h"
#include <string.h>

int probe_clock_minute(const probe_telemetry_t *s, uint32_t now)
{
    if (!s || !s->received || s->host_at<1577836800 || s->timezone_minutes < -840 || s->timezone_minutes>840) return -1;
    int64_t at=(int64_t)s->host_at+(uint32_t)(now-s->at_ms)/1000+(int64_t)s->timezone_minutes*60;
    return (int)((at%86400)/60);
}

static uint32_t word(const uint8_t *b)
{
    return b[0]|((uint32_t)b[1]<<8)|((uint32_t)b[2]<<16)|((uint32_t)b[3]<<24);
}
bool probe_telemetry_apply(probe_telemetry_t *s, const uint8_t *b, size_t len, uint32_t now)
{
    if (!s || !b || len!=20 || b[1]!=1) return false;
    if (b[0]==0x31) {
        if (b[18] || b[19]) return false;
        static const char hex[]="0123456789abcdef";
        bool any=false;
        for (int i=2;i<18;i++) any |= b[i]!=0;
        memset(s->short_id,0,sizeof(s->short_id));
        if (any) for (int i=0;i<4;i++) {
            s->short_id[i*2]=hex[b[i+2]>>4];s->short_id[i*2+1]=hex[b[i+2]&15];
        }
        s->identity_received=any;
        memcpy(s->identity,b+2,16);
        s->title_valid=false;s->title_revision++;
        /* Clear previous target's state before accepting its replacement. */
        s->status=0;s->flags &= (uint8_t)~16U;
        return true;
    }
    if (b[0]!=0x30 || b[2]>6 || (b[3]&0xe0) || ((b[3]&1) && b[4]>100) || (!(b[3]&1) && b[4]!=255)) return false;
    if (!(b[3]&16) && b[2]!=0) return false;
    for (int i=15;i<20;i++) if (b[i]) return false;
    int16_t zone=(int16_t)(b[13]|((uint16_t)b[14]<<8));
    if (zone < -840 || zone > 840) return false;
    uint32_t reset=word(b+5),host=word(b+9);
    if (host<1577836800 || ((b[3]&2) && (!(b[3]&1) || reset<=host))) return false;
    s->received=true;s->status=b[2];s->flags=b[3];s->remaining=b[4];s->reset_at=reset;
    s->host_at=host;s->at_ms=now;s->timezone_minutes=zone;
    return true;
}
bool probe_title_apply(probe_telemetry_t *s, probe_title_transfer_t *t, const uint8_t *b, size_t len)
{
    if (!s || !t || !b || len<7 || len>PROBE_TITLE_PACKET_MAX || b[1]!=1 || !s->identity_received) return false;
    if (b[0]==0x32) {
        if (len!=20) return false;
        if (memcmp(s->identity,b+2,16)) return false;
        memcpy(t->identity,b+2,16);t->generation=(uint16_t)(b[18]|((uint16_t)b[19]<<8));
        t->offset=0;t->active=true;return true;
    }
    uint16_t generation=(uint16_t)(b[2]|((uint16_t)b[3]<<8));
    if (!t->active || generation!=t->generation || memcmp(t->identity,s->identity,16)) return false;
    if (b[0]==0x33) {
        uint16_t offset=(uint16_t)(b[4]|((uint16_t)b[5]<<8));
        if (offset!=t->offset || offset>=PROBE_TITLE_BYTES) return false;
        size_t payload=len-6;
        size_t n=PROBE_TITLE_BYTES-offset;if (n>payload) n=payload;
        for (size_t i=n;i<payload;i++) if (b[6+i]) return false;
        memcpy(t->pixels+offset,b+6,n);t->offset+=(uint16_t)n;return true;
    }
    if (b[0]!=0x34 || len!=20 || t->offset!=PROBE_TITLE_BYTES) return false;
    for (int i=8;i<20;i++) if (b[i]) return false;
    uint32_t hash=2166136261U;
    for (size_t i=0;i<PROBE_TITLE_BYTES;i++) hash=(hash^t->pixels[i])*16777619U;
    if (hash!=word(b+4)) return false;
    memcpy(s->title,t->pixels,PROBE_TITLE_BYTES);s->title_valid=true;s->title_revision++;
    t->active=false;return true;
}
probe_telemetry_t probe_telemetry_visible(probe_telemetry_t s, uint32_t now, bool connected)
{
    uint32_t age=now-s.at_ms;
    if (!s.received || !connected || age>15000 || !s.identity_received) { s.status=0;s.flags&=(uint8_t)~16U; }
    if (!s.received || !connected || age>120000 || ((s.flags&2) && (uint64_t)s.host_at+age/1000>=s.reset_at)) {
        s.flags&=(uint8_t)~3U;s.remaining=255;
    }
    return s;
}
