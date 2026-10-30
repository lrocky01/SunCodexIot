#include "display_render.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PIXELS (PROBE_LCD_WIDTH * PROBE_LCD_HEIGHT)
static uint16_t guarded[PIXELS + 2], pieces[PIXELS], muted[PIXELS];

static void test_power_clock(void)
{
    probe_power_t s={0};uint8_t status[]={0x20,0x60},adc[]={0xe1,0,1,0,3,0xff}; /* 3600 raw, 3960mV, 16mA charge */
    assert(probe_power_sample(&s,status,adc,true,1000));
    assert(s.discharge_raw==127);
    assert(s.valid && s.percent==68 && s.millivolts==3960 && s.charging && s.external_power);
    status[0]=0;status[1]=0x20;adc[2]=0;
    assert(probe_power_sample(&s,status,adc,true,6000));
    assert(s.percent==70 && !s.charging && !s.external_power); /* bounded transition */
    assert(!probe_power_sample(&s,status,adc,false,11000));
    assert(probe_power_visible(s,21000).valid && !probe_power_visible(s,21001).valid);
    status[1]=0;assert(!probe_power_sample(&s,status,adc,true,22000));assert(!s.valid);
    status[1]=0x20;adc[0]=0;assert(!probe_power_sample(&s,status,adc,true,23000));
    adc[0]=0xef;adc[1]=15;assert(probe_power_sample(&s,status,adc,true,24000));assert(s.percent==100);
    s.valid=false;adc[0]=0xa0;adc[1]=0;assert(probe_power_sample(&s,status,adc,true,25000));assert(s.percent==0);
    s.at_ms=UINT32_MAX-100;assert(probe_power_visible(s,100).valid);
    probe_telemetry_t time={.received=true,.host_at=1800057540,.at_ms=1000}; /* UTC 23:59 */
    assert(probe_clock_minute(&time,1000)==1439 && probe_clock_minute(&time,61000)==0);
    time.timezone_minutes=480;assert(probe_clock_minute(&time,1000)==479);
    probe_telemetry_t offline=probe_telemetry_visible(time,1000,false);
    assert(probe_clock_minute(&offline,1000)==479);
    time.timezone_minutes=-60;assert(probe_clock_minute(&time,1000)==1379);
    time.timezone_minutes=0;time.host_at+=59;time.at_ms=UINT32_MAX-500;
    assert(probe_clock_minute(&time,499)==0);
    time.received=false;assert(probe_clock_minute(&time,499)==-1);
    assert(probe_backlight_target(29999,0,false)==2600);
    assert(probe_backlight_target(30000,0,false)==2600);
    assert(probe_backlight_target(90000,89999,false)==2600);
    assert(probe_backlight_target(90000,90001,false)==2600); /* concurrent newer event */
    assert(probe_backlight_target(UINT32_MAX-1,1,false)==2600);
    assert(probe_backlight_target(90000,0,true)==2600); /* recording/error stays dim */
    assert(probe_backlight_target(29900,UINT32_MAX-100,false)==2600);
    assert(probe_backlight_target(100,UINT32_MAX-100,false)==2600);
    assert(!probe_motion_active(-1,0,0,0,false));
    assert(!probe_motion_active(10,-10,20,-20,false));
    assert(probe_motion_active(11,0,0,0,false));
    assert(probe_motion_active(0,-11,0,0,false));
    assert(probe_motion_active(0,0,21,0,false));
    assert(probe_motion_active(0,0,0,-21,false));
    assert(probe_motion_active(0,0,0,0,true));
    puts("PASS: invisible joystick/tilt jitter stays inactive; real movement and center press count as activity");
    puts("PASS: fixed dim backlight during activity, idle, recording/error and uptime wrap");
    puts("PASS: battery ADC bounds, presence/charge flags, smoothing, stale/error handling; clock minute/day/timezone/uptime wrap and offline holdover");
}

static void save_ppm(const char *directory, const char *name, const uint16_t *pixels)
{
    char path[1024];
    assert(snprintf(path, sizeof(path), "%s/%s.ppm", directory, name) < (int)sizeof(path));
    FILE *file = fopen(path, "wb");
    assert(file);
    fprintf(file, "P6\n%d %d\n255\n", PROBE_LCD_WIDTH, PROBE_LCD_HEIGHT);
    for (int i = 0; i < PIXELS; i++) {
        unsigned color = pixels[i];
        unsigned char rgb[] = {(color >> 11) * 255 / 31, ((color >> 5) & 63) * 255 / 63, (color & 31) * 255 / 31};
        assert(fwrite(rgb, 1, 3, file) == 3);
    }
    assert(fclose(file) == 0);
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    test_power_clock();
    probe_telemetry_t telemetry={0};
    uint8_t packet[20]={0x30,1,2,27,19};
    uint32_t reset=1900000000,host=1800000000;
    for (int i=0;i<4;i++) { packet[5+i]=(uint8_t)(reset>>(8*i));packet[9+i]=(uint8_t)(host>>(8*i)); }
    packet[13]=0xe0;packet[14]=1;
    assert(probe_telemetry_apply(&telemetry,packet,20,1000));
    assert(telemetry.remaining==19 && telemetry.timezone_minutes==480);
    uint8_t identity[20]={0x31,1,0,0x11,0x22,0x33};
    assert(probe_telemetry_apply(&telemetry,identity,20,1000));
    assert(strcmp(telemetry.short_id,"00112233")==0 && telemetry.status==0);
    /* Decode packets produced by the real Swift title encoder, including
       incomplete/out-of-order/corrupt transfers and chat switches. */
    char title_path[1024];
    assert(snprintf(title_path,sizeof(title_path),"%s/title-packets.bin",argv[1])<(int)sizeof(title_path));
    FILE *title_file=fopen(title_path,"rb");
    uint8_t titles[36][20]={{0}};
    if (title_file) { assert(fread(titles,20,36,title_file)==36);fclose(title_file); }
    else {
        /* Standalone C run: a deterministic non-text raster fixture. */
        memcpy(titles[0],identity,20);titles[0][0]=0x32;titles[0][18]=123;
        titles[0][2]^=1;
        uint32_t hash=2166136261U;
        for (unsigned i=0;i<34;i++) {
            uint8_t *b=titles[i+1];b[0]=0x33;b[1]=1;b[2]=123;b[4]=(uint8_t)(i*14);b[5]=(uint8_t)((i*14)>>8);
            for (int j=0;j<14;j++) { b[6+j]=(uint8_t)(i+j);hash=(hash^b[6+j])*16777619U; }
        }
        titles[35][0]=0x34;titles[35][1]=1;titles[35][2]=123;
        for (int j=0;j<4;j++) titles[35][4+j]=(uint8_t)(hash>>(8*j));
    }
    probe_title_transfer_t transfer={0};
    assert(!probe_title_apply(&telemetry,&transfer,titles[0],20));
    memcpy(identity+2,titles[0]+2,16);
    assert(probe_telemetry_apply(&telemetry,identity,20,1000));
    assert(probe_title_apply(&telemetry,&transfer,titles[0],20));
    assert(!probe_title_apply(&telemetry,&transfer,titles[35],20));
    assert(!probe_title_apply(&telemetry,&transfer,titles[2],20));
    uint8_t bad[20];memcpy(bad,titles[1],20);bad[2]^=1;
    assert(!probe_title_apply(&telemetry,&transfer,bad,20));
    for (int i=1;i<35;i++) assert(probe_title_apply(&telemetry,&transfer,titles[i],20));
    assert(!telemetry.title_valid);
    memcpy(bad,titles[35],20);bad[4]^=1;
    assert(!probe_title_apply(&telemetry,&transfer,bad,20));
    assert(probe_title_apply(&telemetry,&transfer,titles[35],20));assert(telemetry.title_valid);
    assert(!probe_title_apply(&telemetry,&transfer,titles[35],20));
    assert(probe_title_apply(&telemetry,&transfer,titles[0],20));
    identity[2]^=1;assert(probe_telemetry_apply(&telemetry,identity,20,1000));
    assert(!telemetry.title_valid && !probe_title_apply(&telemetry,&transfer,titles[1],20));
    identity[2]^=1;assert(probe_telemetry_apply(&telemetry,identity,20,1000));
    for (int i=0;i<36;i++) assert(probe_title_apply(&telemetry,&transfer,titles[i],20));
    uint8_t expected_title[PROBE_TITLE_BYTES];
    for (unsigned i=0;i<34;i++) memcpy(expected_title+i*14,titles[i+1]+6,14);
    const unsigned payloads[]={1,14,15,58,176};
    for (unsigned c=0;c<sizeof(payloads)/sizeof(payloads[0]);c++) {
        assert(probe_title_apply(&telemetry,&transfer,titles[0],20));
        for (unsigned offset=0;offset<PROBE_TITLE_BYTES;) {
            unsigned n=PROBE_TITLE_BYTES-offset;if (n>payloads[c]) n=payloads[c];
            uint8_t chunk[PROBE_TITLE_PACKET_MAX+1]={0x33,1,titles[0][18],titles[0][19]};
            chunk[4]=offset;chunk[5]=offset>>8;memcpy(chunk+6,expected_title+offset,n);
            assert(!probe_title_apply(&telemetry,&transfer,chunk,6));
            assert(!probe_title_apply(&telemetry,&transfer,chunk,PROBE_TITLE_PACKET_MAX+1));
            chunk[4]^=1;assert(!probe_title_apply(&telemetry,&transfer,chunk,n+6));chunk[4]^=1;
            assert(probe_title_apply(&telemetry,&transfer,chunk,n+6));offset+=n;
        }
        assert(probe_title_apply(&telemetry,&transfer,titles[35],20));
        assert(memcmp(telemetry.title,expected_title,sizeof(expected_title))==0);
    }
    assert(probe_title_apply(&telemetry,&transfer,titles[0],20));
    for (unsigned offset=0;offset<PROBE_TITLE_BYTES;) {
        unsigned n=PROBE_TITLE_BYTES-offset;if (n>176) n=176;
        uint8_t chunk[PROBE_TITLE_PACKET_MAX]={0x33,1,titles[0][18],titles[0][19]};
        chunk[4]=offset;chunk[5]=offset>>8;memcpy(chunk+6,expected_title+offset,n);
        if (n<176) {
            chunk[PROBE_TITLE_PACKET_MAX-1]=1;
            assert(!probe_title_apply(&telemetry,&transfer,chunk,sizeof(chunk)));
            assert(transfer.offset==offset);
            chunk[PROBE_TITLE_PACKET_MAX-1]=0;
        }
        assert(probe_title_apply(&telemetry,&transfer,chunk,sizeof(chunk)));offset+=n;
    }
    assert(probe_title_apply(&telemetry,&transfer,titles[35],20));
    assert(snprintf(title_path,sizeof(title_path),"%s/title-large-packets.bin",argv[1])<(int)sizeof(title_path));
    title_file=fopen(title_path,"rb");
    if (title_file) {
        unsigned count=0;
        for (;;) {
            int low=fgetc(title_file);if (low==EOF) break;
            int high=fgetc(title_file);assert(high!=EOF);
            unsigned len=(unsigned)low|((unsigned)high<<8);assert(len<=PROBE_TITLE_PACKET_MAX);
            uint8_t chunk[PROBE_TITLE_PACKET_MAX];assert(fread(chunk,1,len,title_file)==len);
            assert(probe_title_apply(&telemetry,&transfer,chunk,len));count++;
        }
        fclose(title_file);assert(count==5 && telemetry.title_valid);
        assert(memcmp(telemetry.title,expected_title,sizeof(expected_title))==0);
        puts("PASS: real Swift five-packet title decoded by firmware core");
    }
    puts("PASS: large/legacy/mixed-length title decoding, bounds/order/padding rejection");
    assert(probe_telemetry_apply(&telemetry,packet,20,1000));
    assert(probe_telemetry_visible(telemetry,16001,true).status==0);
    assert((probe_telemetry_visible(telemetry,121001,true).flags&3)==0);
    assert((probe_telemetry_visible(telemetry,1001,false).flags&19)==0);
    assert(!probe_telemetry_apply(&telemetry,packet,19,1000));
    packet[4]=101;assert(!probe_telemetry_apply(&telemetry,packet,20,1000));packet[4]=19;
    packet[19]=1;assert(!probe_telemetry_apply(&telemetry,packet,20,1000));packet[19]=0;
    telemetry.at_ms=UINT32_MAX-100;
    assert(probe_telemetry_visible(telemetry,100,true).status==2);
    probe_screen_state_t states[] = {
        {.pairing = true},
        {.source = 2, .hfp_service = 3, .audio = 3, .ble_flags = 7, .pairing = true},
        {.source = 0, .hfp_service = 3, .audio = 2, .ble_flags = 3},
        {.source = 1, .mic_active = true, .hfp_service = 3, .audio = 3, .ble_flags = 7},
        {.joy_fault = true},
        {.ptt_phase = 1, .hfp_service = 3, .ble_flags = 7},
        {.ptt_phase = 4, .hfp_service = 3, .ble_flags = 7},
        {.hfp_service=3,.ble_flags=7,.gyro_enabled=true,.gyro_ready=true},
        {.hfp_service=3,.ble_flags=7,.gyro_enabled=true,.calibrating=true},
        {.hfp_service=3,.ble_flags=7},
        {.hfp_service=3,.ble_flags=7},
        {.hfp_service=3,.ble_flags=7},
    };
    for (size_t i=1;i<sizeof(states)/sizeof(states[0]);i++) {
        states[i].codex=telemetry;states[i].now_ms=1000;
        states[i].power=(probe_power_t){.valid=true,.percent=78,.millivolts=3920};
    }
    states[9].power.percent=100;states[9].power.charging=true;states[9].power.external_power=true;
    states[10].power.percent=8;
    states[11].power.valid=false;
    states[2].codex.status=1;
    const char *names[] = {"lcd-disconnected-mute", "lcd-connected-tone", "lcd-connected-mute", "lcd-recording", "lcd-joy-fault", "lcd-ptt-preparing", "lcd-ptt-unavailable", "lcd-controller-gyro", "lcd-controller-calibrating", "lcd-charging", "lcd-low-battery", "lcd-battery-unknown"};
    for (size_t s = 0; s < sizeof(states) / sizeof(states[0]); s++) {
        guarded[0] = guarded[PIXELS + 1] = 0xdead;
        assert(probe_screen_render(guarded + 1, 0, PROBE_LCD_HEIGHT, &states[s]));
        for (int y = 0; y < PROBE_LCD_HEIGHT; y += 7) {
            int rows = PROBE_LCD_HEIGHT - y < 7 ? PROBE_LCD_HEIGHT - y : 7;
            assert(probe_screen_render(pieces + y * PROBE_LCD_WIDTH, y, rows, &states[s]));
        }
        assert(guarded[0] == 0xdead && guarded[PIXELS + 1] == 0xdead);
        assert(memcmp(guarded + 1, pieces, sizeof(pieces)) == 0);
        if (s == 0) memcpy(muted, pieces, sizeof(pieces));
        if (s == 1) {
            assert(memcmp(muted + 40 * PROBE_LCD_WIDTH, pieces + 40 * PROBE_LCD_WIDTH, 70 * PROBE_LCD_WIDTH * 2) != 0);
            assert(memcmp(muted + 155 * PROBE_LCD_WIDTH, pieces + 155 * PROBE_LCD_WIDTH, 80 * PROBE_LCD_WIDTH * 2) != 0);
        }
        save_ppm(argv[1], names[s], pieces);
    }
    probe_screen_state_t recording=states[2];recording.mic_active=true;
    assert(probe_screen_render(guarded+1,0,240,&states[2]));
    assert(probe_screen_render(pieces,0,240,&recording));
    assert(memcmp(guarded+1+155*PROBE_LCD_WIDTH,pieces+155*PROBE_LCD_WIDTH,85*PROBE_LCD_WIDTH*2)==0);
    assert(memcmp(guarded+1,pieces,49*PROBE_LCD_WIDTH*2)==0); /* record never replaces header */
    for (unsigned status=0;status<=6;status++) {
        probe_screen_state_t normal=states[2];normal.codex.status=(uint8_t)status;
        assert(probe_screen_render(guarded+1,0,240,&normal));
        normal.ptt_phase=4;
        assert(probe_screen_render(pieces,0,240,&normal));
        assert(memcmp(guarded+1,pieces,49*PROBE_LCD_WIDTH*2)==0);
        assert(memcmp(guarded+1+155*PROBE_LCD_WIDTH,pieces+155*PROBE_LCD_WIDTH,85*PROBE_LCD_WIDTH*2)==0);
    }
    uint16_t sentinel = 0xbeef;
    assert(!probe_screen_render(&sentinel, -1, 1, &states[0]));
    assert(!probe_screen_render(&sentinel, 239, 2, &states[0]));
    assert(!probe_screen_render(&sentinel, 0, 0, &states[0]));
    assert(sentinel == 0xbeef);
    puts("PASS: LCD stripe/full-frame equivalence, bounds, connection/audio state changes");
    return 0;
}
