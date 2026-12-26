/* eqaudio - small CoreAudio helper for eq.
   Build: clang -O2 -o eqaudio eqaudio.c -framework CoreAudio -framework CoreFoundation
   eqaudio get NAME        print output volume in dB
   eqaudio setdb NAME DB   set output volume in dB and unmute
   eqaudio watch EQPATH    run "EQPATH guard start" once, then "EQPATH guard" whenever devices or the default output change */
#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;
#define OUT kAudioDevicePropertyScopeOutput
#define GLOB kAudioObjectPropertyScopeGlobal
static AudioDeviceID find(const char *name) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, GLOB, 0}; UInt32 z = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, 0, &z) || !z) return 0;
    AudioDeviceID *d = malloc(z), r = 0;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, 0, &z, d)) { free(d); return 0; }
    for (UInt32 i = 0; i < z / sizeof *d && !r; i++) {
        AudioObjectPropertyAddress st = {kAudioDevicePropertyStreams, OUT, 0}; UInt32 q = 0;
        if (AudioObjectGetPropertyDataSize(d[i], &st, 0, 0, &q) || !q) continue;
        CFStringRef s = NULL; q = sizeof s; AudioObjectPropertyAddress n = {kAudioObjectPropertyName, GLOB, 0};
        if (AudioObjectGetPropertyData(d[i], &n, 0, 0, &q, &s) || !s) continue;
        char b[256] = ""; CFStringGetCString(s, b, sizeof b, kCFStringEncodingUTF8); CFRelease(s);
        if (!strcmp(b, name)) r = d[i];
    }
    free(d); return r;
}
static const char *eqpath; static int started; static CFRunLoopTimerRef timer;
static void fire(CFRunLoopTimerRef t, void *i) {
    char *av[] = {(char *)eqpath, "guard", started ? NULL : "start", NULL}; started = 1; pid_t p; int st;
    if (!posix_spawn(&p, eqpath, NULL, NULL, av, environ)) waitpid(p, &st, 0);
}
static OSStatus changed(AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress *a, void *c) {
    CFRunLoopTimerSetNextFireDate(timer, CFAbsoluteTimeGetCurrent() + 1.0); CFRunLoopWakeUp(CFRunLoopGetMain()); return 0;
}
int main(int c, char **v) {
    if (c == 3 && !strcmp(v[1], "watch")) {
        eqpath = v[2];
        timer = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 2.0, 1e10, 0, 0, fire, NULL);
        CFRunLoopAddTimer(CFRunLoopGetMain(), timer, kCFRunLoopCommonModes);
        AudioObjectPropertyAddress rl = {kAudioHardwarePropertyRunLoop, GLOB, 0}; CFRunLoopRef none = NULL;
        AudioObjectSetPropertyData(kAudioObjectSystemObject, &rl, 0, NULL, sizeof none, &none);
        AudioObjectPropertyAddress d = {kAudioHardwarePropertyDevices, GLOB, 0}, o = {kAudioHardwarePropertyDefaultOutputDevice, GLOB, 0};
        if (AudioObjectAddPropertyListener(kAudioObjectSystemObject, &d, changed, NULL) ||
            AudioObjectAddPropertyListener(kAudioObjectSystemObject, &o, changed, NULL)) return 1;
        CFRunLoopRun(); return 0;
    }
    if (c < 3) { fprintf(stderr, "usage: eqaudio get NAME | setdb NAME DB | watch EQPATH\n"); return 1; }
    AudioDeviceID d = find(v[2]); if (!d) { fprintf(stderr, "device not found\n"); return 2; }
    int set = !strcmp(v[1], "setdb") && c > 3, done = 0;
    for (UInt32 e = 0; e < 3; e++) {
        AudioObjectPropertyAddress a = {kAudioDevicePropertyVolumeDecibels, OUT, e};
        if (!AudioObjectHasProperty(d, &a)) continue;
        Float32 x; UInt32 z = sizeof x;
        if (set) {
            x = atof(v[3]); AudioObjectPropertyAddress ra = {kAudioDevicePropertyVolumeRangeDecibels, OUT, e};
            AudioValueRange r; UInt32 rz = sizeof r;
            if (!AudioObjectGetPropertyData(d, &ra, 0, 0, &rz, &r)) { if (x < r.mMinimum) x = r.mMinimum; if (x > r.mMaximum) x = r.mMaximum; }
            if (AudioObjectSetPropertyData(d, &a, 0, 0, z, &x)) return 3;
            done = 1;
        } else if (!AudioObjectGetPropertyData(d, &a, 0, 0, &z, &x)) { printf("%.2f\n", x); return 0; }
        if (e == 0) break;
    }
    if (set) for (UInt32 e = 0; e < 3; e++) {
        AudioObjectPropertyAddress m = {kAudioDevicePropertyMute, OUT, e}; UInt32 zero = 0;
        if (AudioObjectHasProperty(d, &m)) AudioObjectSetPropertyData(d, &m, 0, 0, sizeof zero, &zero);
    }
    return done ? 0 : 4;
}
