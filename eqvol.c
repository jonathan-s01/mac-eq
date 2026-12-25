/* eqvol - fast volume control for CamillaDSP. Build: clang -O2 -o eqvol eqvol.c
   Usage: eqvol up | down | mute | get | set N | apply
   Volume kept as percent (0-100) in ~/camilladsp/volume.txt, sent to CamillaDSP as dB. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>

#define PORT 1234
#define STEP 3      /* percent per key press */
#define RANGE_DB 60.0 /* curve: dB = RANGE_DB/3 * 3*log10(p/100), 50% = -18 dB */

static int ws_send(const char *msg) {
    int s = socket(AF_INET, SOCK_STREAM, 0); if (s < 0) return -1;
    struct timeval tv = {0, 300000};
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    int one = 1; setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    struct sockaddr_in a = {0}; a.sin_family = AF_INET; a.sin_port = htons(PORT);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(s, (struct sockaddr*)&a, sizeof a) < 0) { close(s); return -1; }
    const char *hs = "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                     "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";
    write(s, hs, strlen(hs));
    char buf[1024]; int n = 0, r;
    while (n < (int)sizeof buf - 1 && (r = read(s, buf + n, sizeof buf - 1 - n)) > 0) {
        n += r; buf[n] = 0; if (strstr(buf, "\r\n\r\n")) break; }
    if (!strstr(buf, " 101")) { close(s); return -1; }
    size_t len = strlen(msg); unsigned char f[256]; int i = 0;
    unsigned char mask[4] = {0x12, 0x34, 0x56, 0x78};
    f[i++] = 0x81; f[i++] = 0x80 | (unsigned char)len;
    memcpy(f + i, mask, 4); i += 4;
    for (size_t k = 0; k < len; k++) f[i++] = msg[k] ^ mask[k % 4];
    write(s, f, i);
    read(s, buf, sizeof buf);            /* wait briefly for reply */
    unsigned char c[6] = {0x88, 0x80, 0x12, 0x34, 0x56, 0x78}; write(s, c, 6);
    close(s); return 0;
}

static double to_db(int p) { return p <= 0 ? -150.0 : RANGE_DB * log10(p / 100.0); }

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: eqvol up|down|mute|get|set N|apply\n"); return 1; }
    char path[512]; snprintf(path, sizeof path, "%s/camilladsp/volume.txt", getenv("HOME"));
    int fd = open(path, O_RDWR | O_CREAT, 0644); if (fd < 0) return 1;
    flock(fd, LOCK_EX);
    char b[32] = {0}; int p = 50, n = read(fd, b, sizeof b - 1); if (n > 0) p = atoi(b);
    if (p < 0) p = 0;
    if (p > 100) p = 100;
    const char *cmd = argv[1]; int retries = 1;
    if (!strcmp(cmd, "up")) p += STEP;
    else if (!strcmp(cmd, "down")) p -= STEP;
    else if (!strcmp(cmd, "set") && argc > 2) p = atoi(argv[2]);
    else if (!strcmp(cmd, "apply")) retries = 40;  /* wait up to ~4 s for CamillaDSP to start */
    else if (!strcmp(cmd, "get")) { printf("%d%%\n", p); return 0; }
    else if (!strcmp(cmd, "mute")) { int ok = ws_send("\"ToggleMute\""); return ok ? 1 : 0; }
    else { fprintf(stderr, "unknown command\n"); return 1; }
    if (p < 0) p = 0;
    if (p > 100) p = 100;
    char msg[64]; snprintf(msg, sizeof msg, "{\"SetVolume\":%.1f}", to_db(p));
    int ok = -1;
    for (int t = 0; t < retries && ok != 0; t++) { ok = ws_send(msg); if (ok) usleep(100000); }
    lseek(fd, 0, SEEK_SET); ftruncate(fd, 0); n = snprintf(b, sizeof b, "%d\n", p); write(fd, b, n);
    if (ok) { fprintf(stderr, "CamillaDSP not reachable on port %d\n", PORT); return 1; }
    return 0;
}
