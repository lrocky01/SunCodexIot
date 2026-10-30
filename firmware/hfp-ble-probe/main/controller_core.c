#include "controller_core.h"
#include <math.h>
#include <string.h>
static bool debounce(ctrl_button_t *b, bool raw, uint64_t now)
{
    if (raw == b->down) b->stable = 0;
    else if (++b->stable >= 3) {
        b->down = raw; b->stable = 0;
        if (raw) { b->pressed_at = now; b->long_sent = false; }
        return true;
    }
    return false;
}
unsigned ctrl_buttons_step(ctrl_buttons_t *s, bool a, bool b, uint64_t now)
{
    unsigned out = 0;
    bool ac = debounce(&s->a, a, now), bc = debounce(&s->b, b, now);
    if (s->a.down && !s->a.long_sent && now - s->a.pressed_at >= 450) {
        s->a.long_sent = true; out |= CTRL_A_HOLD;
    }
    if (ac && !s->a.down) out |= s->a.long_sent ? CTRL_A_UP : CTRL_A_CLICK;
    if (bc && s->b.down) {
        s->b_second = s->b_pending && now - s->b_released_at <= 320;
        if (s->b_second) s->b_pending = false;
    }
    if (s->b.down && !s->b.long_sent && now - s->b.pressed_at >= 3000) {
        s->b.long_sent = true; s->b_pending = false; s->b_second = false;
        out |= CTRL_B_HOLD;
    }
    if (bc && !s->b.down && !s->b.long_sent) {
        if (s->b_second) { out |= CTRL_B_DOUBLE; s->b_second = false; }
        else { s->b_pending = true; s->b_released_at = now; }
    }
    if (s->b_pending && !s->b.down && now - s->b_released_at > 320) {
        s->b_pending = false; out |= CTRL_B_CLICK;
    }
    return out;
}
int8_t ctrl_axis(uint16_t raw, uint16_t center)
{
    if (raw > 4095 || center < 256 || center > 3839) return 0;
    int delta = (int)raw - center;
    int span = delta < 0 ? center : 4095 - center;
    int value = delta * 127 / span;
    return value < -127 ? -127 : (value > 127 ? 127 : value);
}
void ctrl_tilt_reset(ctrl_tilt_t *s) { memset(s,0,sizeof(*s)); }
int8_t ctrl_tilt_speed_command(int8_t value, unsigned speed_percent)
{
    int a=value<0 ? -(int)value:value;
    if(a<=20) return 0;
    if(a>127) a=127;
    if(speed_percent<25) speed_percent=25;
    if(speed_percent>100) speed_percent=100;
    /* Mac's existing v3 curve has exponent 1.3. Scale the distance beyond
       its neutral zone so speed changes without changing the physical center. */
    int scaled=20+lroundf((a-20)*powf(speed_percent/100.0f,1/1.3f));
    return value<0 ? -scaled:scaled;
}
static float tilt_roll(const float g[3])
{
    return -asinf(fminf(1,fmaxf(-1,g[0])))*57.2957795f;
}
static float tilt_pitch(const float g[3]) { return atan2f(g[1],g[2])*57.2957795f; }
static int8_t tilt_encode(float degrees)
{
    long v=lroundf(degrees*10);return v < -127 ? -127 : (v > 127 ? 127 : v);
}
bool ctrl_tilt_step(ctrl_tilt_t *s, const float gravity[3], int8_t *x, int8_t *y)
{
    *x=*y=0;
    float norm=0,g[3];
    for(unsigned i=0;i<3;i++) {
        if(!isfinite(gravity[i])) return false;
        norm+=gravity[i]*gravity[i];
    }
    if(norm<0.01f) return false;
    norm=sqrtf(norm);for(unsigned i=0;i<3;i++) g[i]=gravity[i]/norm;
    if(!s->ready) {
        for(unsigned i=0;i<3;i++) if(s->samples && fabsf(g[i]-s->first[i])>0.04f) {
            s->samples=0;memset(s->sum,0,sizeof(s->sum));break;
        }
        if(!s->samples) memcpy(s->first,g,sizeof(g));
        for(unsigned i=0;i<3;i++) s->sum[i]+=g[i];
        if(++s->samples<20) return false; /* 0.4s at 50Hz, in the user's current grip. */
        norm=0;for(unsigned i=0;i<3;i++) {s->filtered[i]=s->sum[i]/20;norm+=s->filtered[i]*s->filtered[i];}
        norm=sqrtf(norm);for(unsigned i=0;i<3;i++) s->filtered[i]/=norm;
        s->roll=tilt_roll(s->filtered);s->pitch=tilt_pitch(s->filtered);s->ready=true;
        return true;
    }
    norm=0;
    for(unsigned i=0;i<3;i++) {s->filtered[i]+=0.25f*(g[i]-s->filtered[i]);norm+=s->filtered[i]*s->filtered[i];}
    if(norm<0.01f) {ctrl_tilt_reset(s);return false;}
    norm=sqrtf(norm);for(unsigned i=0;i<3;i++) s->filtered[i]/=norm;
    float dx=tilt_roll(s->filtered)-s->roll,dy=tilt_pitch(s->filtered)-s->pitch;
    while(dy>180) dy-=360;
    while(dy < -180) dy+=360;
    float ax=fmaxf(0,fabsf(dx)-2),ay=fmaxf(0,fabsf(dy)-2);
    /* Suppress small cross-axis motion; deliberate diagonals remain possible. */
    *x=(ax==0 || ax<ay*0.55f) ? 0:tilt_encode(dx);
    *y=(ay==0 || ay<ax*0.55f) ? 0:tilt_encode(-dy);
    return true;
}
