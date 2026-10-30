#include "display_render.h"
#include "display_font.h"
#include <stddef.h>
#include <stdio.h>
#include <time.h>

#define BG 0x0862
#define CARD 0x10e4
#define WHITE 0xef7d
#define MUTED 0x8c92
#define GREEN 0x4ef5
#define AMBER 0xfd48
#define RED 0xf986

typedef struct { uint16_t *pixels; int y, rows; } canvas_t;

static void rect(canvas_t *c, int x, int y, int w, int h, uint16_t color)
{
    int x1 = x < 0 ? 0 : x, x2 = x + w > PROBE_LCD_WIDTH ? PROBE_LCD_WIDTH : x + w;
    int y1 = y < c->y ? c->y : y, y2 = y + h > c->y + c->rows ? c->y + c->rows : y + h;
    for (int row = y1; row < y2; row++) {
        for (int col = x1; col < x2; col++) c->pixels[(row - c->y) * PROBE_LCD_WIDTH + col] = color;
    }
}

static uint32_t next_char(const char **text)
{
    const unsigned char *s = (const unsigned char *)*text;
    uint32_t code = *s++;
    if (code >= 0xe0 && code <= 0xef && s[0] && s[1] && (s[0] & 0xc0) == 0x80 && (s[1] & 0xc0) == 0x80) {
        code = ((code & 15) << 12) | ((s[0] & 63) << 6) | (s[1] & 63);
        s += 2;
    } else if (code >= 0xc2 && code <= 0xdf && s[0] && (s[0] & 0xc0) == 0x80) {
        code = ((code & 31) << 6) | (s[0] & 63);
        s++;
    } else if (code >= 0x80) code = '?';
    *text = (const char *)s;
    return code;
}

static const probe_glyph_t *glyph(uint32_t code)
{
    const probe_glyph_t *fallback = &probe_font[0];
    for (size_t i = 0; i < sizeof(probe_font) / sizeof(probe_font[0]); i++) {
        if (probe_font[i].code == code) return &probe_font[i];
        if (probe_font[i].code == '?') fallback = &probe_font[i];
    }
    return fallback;
}

static int text_width(const char *text, int scale)
{
    int width = 0;
    while (*text) width += glyph(next_char(&text))->width * scale;
    return width;
}

static void label(canvas_t *c, int x, int y, const char *text, int scale, uint16_t color)
{
    while (*text) {
        const probe_glyph_t *g = glyph(next_char(&text));
        for (int row = 0; row < 18; row++) {
            if (y + (row + 1) * scale <= c->y || y + row * scale >= c->y + c->rows) continue;
            for (int col = 0; col < g->width; col++) {
                if (g->rows[row] & (0x8000U >> col)) rect(c, x + col * scale, y + row * scale, scale, scale, color);
            }
        }
        x += g->width * scale;
    }
}

static void line(canvas_t *c,int x,int y,int end_x,int end_y,uint16_t color)
{
    int dx=end_x>x?end_x-x:x-end_x,sx=x<end_x?1:-1;
    int dy=-(end_y>y?end_y-y:y-end_y),sy=y<end_y?1:-1,error=dx+dy;
    for (;;) {
        rect(c,x,y,1,1,color);
        if (x==end_x && y==end_y) break;
        int twice=2*error;
        if (twice>=dy) { error+=dy;x+=sx; }
        if (twice<=dx) { error+=dx;y+=sy; }
    }
}
static void mic_icon(canvas_t *c,int x,int y,bool active,uint16_t color)
{
    rect(c,x+4,y,6,9,color);rect(c,x+5,y+1,4,7,BG);
    rect(c,x+2,y+6,1,5,color);rect(c,x+11,y+6,1,5,color);
    rect(c,x+3,y+11,8,1,color);rect(c,x+6,y+12,1,3,color);rect(c,x+4,y+15,6,1,color);
    if (!active) line(c,x,y+1,x+13,y+14,color);
}
static void joy_icon(canvas_t *c,int x,int y,bool paused,bool fault)
{
    uint16_t color=fault?RED:(paused?AMBER:GREEN);
    rect(c,x,y+11,17,5,color);rect(c,x+1,y+12,15,3,BG);
    rect(c,x+8,y+4,1,8,color);rect(c,x+5,y,7,5,color);
    if (fault) { line(c,x,y,x+16,y+15,RED);line(c,x+16,y,x,y+15,RED); }
    else if (paused) { rect(c,x+1,y+2,2,6,AMBER);rect(c,x+13,y+2,2,6,AMBER); }
}
static void header(canvas_t *c,const probe_screen_state_t *s)
{
    int minute=probe_clock_minute(&s->codex,s->now_ms);
    char clock[8];
    if (minute<0) snprintf(clock,sizeof(clock),"--:--");
    else snprintf(clock,sizeof(clock),"%02u:%02u",((unsigned)minute/60)%24,(unsigned)minute%60);
    label(c,8,3,clock,1,minute<0?MUTED:WHITE);
    char battery[4];
    if (s->power.valid) snprintf(battery,sizeof(battery),"%u",s->power.percent);
    else snprintf(battery,sizeof(battery),"--");
    uint16_t color=!s->power.valid?MUTED:(s->power.percent<=15 && !s->power.charging?RED:WHITE);
    int x=99;
    rect(c,x,4,26,1,color);rect(c,x,20,26,1,color);
    rect(c,x,5,1,15,color);rect(c,x+25,5,1,15,color);rect(c,x+26,9,2,7,color);
    int width=0;
    for (const char *t=battery;*t;t++) for (size_t i=0;i<sizeof(probe_battery_font)/sizeof(probe_battery_font[0]);i++) {
        if (probe_battery_font[i].code==(unsigned char)*t) width+=probe_battery_font[i].width;
    }
    int text_x=x+(26-width)/2;
    for (const char *t=battery;*t;t++) for (size_t i=0;i<sizeof(probe_battery_font)/sizeof(probe_battery_font[0]);i++) {
        const probe_glyph_t *g=&probe_battery_font[i];
        if (g->code!=(unsigned char)*t) continue;
        for (int row=0;row<18;row++) for (int col=0;col<g->width;col++) {
            if (g->rows[row]&(0x8000U>>col)) rect(c,text_x+col,4+row,1,1,color);
        }
        text_x+=g->width;
    }
    if (s->power.valid && s->power.charging) {
        line(c,x-6,5,x-10,12,GREEN);line(c,x-10,12,x-5,12,GREEN);line(c,x-5,12,x-9,19,GREEN);
        line(c,x-5,5,x-9,12,GREEN);line(c,x-9,12,x-4,12,GREEN);line(c,x-4,12,x-8,19,GREEN);
    }
}

bool probe_screen_render(uint16_t *pixels, int y, int rows, const probe_screen_state_t *s)
{
    if (!pixels || !s || y < 0 || y >= PROBE_LCD_HEIGHT || rows <= 0 || rows > PROBE_LCD_HEIGHT - y) return false;
    canvas_t c = {pixels, y, rows};
    rect(&c, 0, y, PROBE_LCD_WIDTH, rows, BG);
    header(&c,s);
    bool hfp = s->hfp_service == 3, ble = (s->ble_flags & 3) == 3;
    rect(&c, 10, 35, 5, 5, hfp ? GREEN : MUTED);
    label(&c, 20, 28, "HFP", 1, hfp ? WHITE : MUTED);
    rect(&c, 62, 35, 5, 5, ble ? GREEN : MUTED);
    label(&c, 72, 28, "BLE", 1, ble ? WHITE : MUTED);
    rect(&c, 10, 48, 115, 1, CARD);
    /* Small gyro crosshair; no large mode row. */
    uint16_t gyro_color=s->gyro_enabled?(s->gyro_ready?GREEN:AMBER):MUTED;
    rect(&c,116,36,9,1,gyro_color);rect(&c,120,32,1,9,gyro_color);
    rect(&c,117,33,7,1,gyro_color);rect(&c,117,39,7,1,gyro_color);
    const char *notice=s->joy_fault?"摇杆故障":(s->ptt_phase==4?"听写未就绪":
        (s->mic_active?"录音中":(s->ptt_phase==1?"准备中":
        ((!hfp || !ble)?"蓝牙未就绪":(s->calibrating?"校准中":(s->pairing?"可配对":(s->source==2?"测试音":"")))))));
    /* Center the title/status group when no notice needs the lower row. */
    int title_y=*notice?54:60;
    int status_y=*notice?88:106;
    if (s->codex.title_valid) {
        for (int row=0;row<PROBE_TITLE_HEIGHT;row++) for (int col=0;col<PROBE_TITLE_WIDTH;col++) {
            unsigned bit=(unsigned)(row*PROBE_TITLE_WIDTH+col);
            if (s->codex.title[bit/8] & (0x80U>>(bit%8))) rect(&c,8+col,title_y+row,1,1,WHITE);
        }
    } else label(&c,8,title_y+2,s->codex.identity_received?"名称同步中":"未同步",1,MUTED);
    static const char *states[]={"未知","空闲","运行中","待批准","待输入","异常","未加载"};
    unsigned status=s->codex.status<=6?s->codex.status:0;
    /* Reserve a narrow right column; even three large CJK glyphs stay clear. */
    label(&c,(108-text_width(states[status],2))/2,status_y,states[status],2,status==2?GREEN:(status>=3?AMBER:WHITE));
    mic_icon(&c,113,status_y,s->mic_active,s->mic_active?GREEN:(s->ptt_phase==1?AMBER:MUTED));
    joy_icon(&c,110,status_y+22,s->mic_active,s->joy_fault);
    if (s->mic_active) rect(&c,9,137,5,5,GREEN);
    label(&c,s->mic_active?20:8,132,notice,1,s->mic_active?GREEN:(s->joy_fault || s->ptt_phase==4?RED:AMBER));
    rect(&c,8,155,119,1,CARD);
    label(&c,8,160,"周剩余",1,WHITE);
    label(&c,98,160,"CLI",1,MUTED);
    char quota[12];
    bool valid=(s->codex.flags&1)!=0;
    if (valid) snprintf(quota,sizeof(quota),"%u%%",s->codex.remaining);
    else snprintf(quota,sizeof(quota),"--%%");
    label(&c,8,180,quota,2,valid?(s->codex.remaining<=10?AMBER:GREEN):MUTED);
    if (s->codex.flags&4) label(&c,88,195,"短限",1,AMBER);
    char reset[48];
    if (s->codex.flags&2) {
        time_t at=(time_t)((int64_t)s->codex.reset_at+(int64_t)s->codex.timezone_minutes*60);
        struct tm value;
        if (gmtime_r(&at,&value)) snprintf(reset,sizeof(reset),"重置%02d/%02d %02d:%02d",value.tm_mon+1,value.tm_mday,value.tm_hour,value.tm_min);
        else snprintf(reset,sizeof(reset),"重置未知");
    } else snprintf(reset,sizeof(reset),"重置未知");
    label(&c,8,218,reset,1,MUTED);
    return true;
}
