/* Checks a built libBaekARNative through its C interface: a textured marker is
 * pasted into frames at a moving position and must be found there. */
#include "baekar.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum { W = 240, H = 320, FW = 640, FH = 480 };
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "FAILED line %d: %s\n", __LINE__, #c); return 1; } } while (0)

int main(void) {
    static uint8_t marker[W * H], frame[FW * FH];
    unsigned seed = 7;
#define RANDOM(n) ((seed = seed * 1103515245u + 12345u, (seed >> 16) % (n)))
    for (int i = 0; i < W * H; i++) marker[i] = 60;
    for (int k = 0; k < 500; k++) {
        int size = 4 + RANDOM(12), x0 = RANDOM(W - 16), y0 = RANDOM(H - 16), grey = RANDOM(256);
        for (int y = y0; y < y0 + size; y++) for (int x = x0; x < x0 + size; x++) marker[y * W + x] = grey;
    }
    void *e = baekar_create();
    float out[BAEKAR_VALUES_PER_MARKER];
    CHECK(baekar_process(e, frame, FW, FH, FW, 576, 576, 320, 240, NULL, out) == -1);
    CHECK(baekar_start(e) == BAEKAR_NO_MARKERS);
    CHECK(baekar_add_marker(e, marker, W, H, W - 1) == -1);
    CHECK(baekar_add_marker(e, NULL, W, H, W) == -1);
    CHECK(baekar_add_marker(e, marker, W, H, W) == 0);
    CHECK(baekar_start(e) == BAEKAR_OK);

    enum { FRAMES = 100 };
    double worst = 0;
    struct timespec a, b;
    double ms = 0;
    for (int f = 0; f < FRAMES; f++) {
        int x0 = 200 + (int)(60 * sin(f * 0.1)), y0 = 80 + (int)(40 * cos(f * 0.07));
        for (int i = 0; i < FW * FH; i++) frame[i] = 30;
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) frame[(y + y0) * FW + x + x0] = marker[y * W + x];
        clock_gettime(CLOCK_MONOTONIC, &a);
        CHECK(baekar_process(e, frame, FW, FH, FW, 576, 576, 320, 240, NULL, out) == 1);
        clock_gettime(CLOCK_MONOTONIC, &b);
        ms += (b.tv_sec - a.tv_sec) * 1e3 + (b.tv_nsec - a.tv_nsec) / 1e6;
        double expected[8] = {x0, y0, x0 + W - 1, y0, x0 + W - 1, y0 + H - 1, x0, y0 + H - 1};
        for (int i = 0; i < 8; i++) worst = fmax(worst, fabs(out[1 + i] - expected[i]));
        CHECK(fabs(out[20] - 576.0 / (H - 1)) < 0.02); /* distance in marker heights */
    }
    CHECK(worst < 0.5);

    /* Cover the marker: it is lost, but motion sensors keep its place. */
    double still[12] = {1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0};
    CHECK(baekar_process(e, frame, FW, FH, FW, 576, 576, 320, 240, still, out) == 1 && out[0] == 1);
    float x = out[1];
    for (int i = 0; i < FW * FH; i++) frame[i] = 30;
    CHECK(baekar_process(e, frame, FW, FH, FW, 576, 576, 320, 240, still, out) == 1 && out[0] == 2 && fabsf(out[1] - x) < 0.01f);
    CHECK(baekar_process(e, frame, FW, FH, FW, 576, 576, 320, 240, NULL, out) == 0);
    baekar_destroy(e);
    printf("ok: %d frames, worst corner error %.3f px, %.2f ms per frame\n", FRAMES, worst, ms / FRAMES);
    return 0;
}
