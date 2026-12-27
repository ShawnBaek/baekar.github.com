/* Checks a built libBaekARNative through its C interface: a textured marker is
 * pasted into frames at a moving position and must be found there. */
#include "baekar.h"
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>

enum { W = 240, H = 320, FW = 640, FH = 480 };
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "FAILED line %d: %s\n", __LINE__, #c); return 1; } } while (0)

/* With a hand model as argument: no hand in a grey picture. */
static int check_hand(const char *path) {
    uint8_t junk[64] = "BKNN";
    CHECK(baekar_hand_create(junk, sizeof junk) == NULL && baekar_hand_create(NULL, 0) == NULL);
    if (!path) return 0;
    FILE *f = fopen(path, "rb");
    CHECK(f && fseek(f, 0, SEEK_END) == 0);
    long size = ftell(f);
    uint8_t *model = malloc(size), *grey = malloc(320 * 240 * 4);
    CHECK(model && grey && fseek(f, 0, SEEK_SET) == 0 && fread(model, 1, size, f) == (size_t)size);
    fclose(f);
    void *hand = baekar_hand_create(model, size);
    float joints[42];
    CHECK(hand);
    memset(grey, 128, 320 * 240 * 4);
    CHECK(baekar_hand_update(hand, grey, 320, 240, 320 * 4, 4, joints) == 0);
    CHECK(baekar_hand_update(hand, grey, 320, 240, 320, 4, joints) == -1);
    baekar_hand_destroy(hand);
    free(model);
    free(grey);
    printf("hand: model runs\n");
    return 0;
}

int main(int argc, char **argv) {
    if (check_hand(argc > 1 ? argv[1] : NULL)) return 1;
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

    /* Two layers at different distances pass a camera that moves to the right. */
    static uint8_t far[FW * 2 * FH], view[FW * FH];
    for (int i = 0; i < FW * 2 * FH; i++) far[i] = 120;
    for (int k = 0; k < 2500; k++) {
        int size = 4 + RANDOM(16), x0 = RANDOM(FW * 2 - 20), y0 = RANDOM(FH - 20), grey = RANDOM(256);
        for (int y = y0; y < y0 + size; y++) for (int x = x0; x < x0 + size; x++) far[y * FW * 2 + x] = grey;
    }
    void *o = baekar_odometry_create(), *m = baekar_memory_create(NULL, 0);
    float pose[12];
    CHECK(baekar_odometry_update(o, view, FW, FH, FW - 1, 576, 576, 320, 240, NULL, pose) == -1);
    int tracked = 0;
    float place[12];
    CHECK(baekar_memory_set_anchor(m, "too early", (float[12]){1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0}) == -1);
    for (int f = 0; f < 60; f++) {
        for (int y = 0; y < FH; y++) for (int x = 0; x < FW; x++) view[y * FW + x] = far[y * FW * 2 + x + 2 * f];
        /* The near layer is twice as close, so it moves twice as fast. */
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
            int c = x + 380 - 4 * f;
            if (c >= 0 && c < FW) view[(y + 80) * FW + c] = marker[y * W + x];
        }
        tracked += baekar_odometry_update(o, view, FW, FH, FW, 576, 576, 320, 240, still, pose) == BAEKAR_TRACKING;
        baekar_memory_update(m, view, FW, FH, FW, 576, 576, 320, 240, f / 30.0, still, place);
    }
    CHECK(tracked > 30);
    CHECK(pose[3] > 0.1 && fabsf(pose[7]) < 0.02f * pose[3] && fabsf(pose[11]) < 0.05f * pose[3]);
    baekar_odometry_destroy(o);

    /* Saved, read again, and recognized from a single picture. */
    CHECK(baekar_memory_set_anchor(m, "레시피", place) == 0);
    int64_t bytes = baekar_memory_save(m, NULL, 0);
    uint8_t *saved = malloc(bytes);
    CHECK(saved && baekar_memory_save(m, saved, bytes) == bytes);
    baekar_memory_destroy(m);
    m = baekar_memory_create(saved, bytes);
    CHECK(m);
    CHECK(baekar_memory_update(m, view, FW, FH, FW, 576, 576, 320, 240, 0, NULL, pose) == BAEKAR_TRACKING);
    CHECK(fabsf(pose[3] - place[3]) < 0.02f && fabsf(pose[11] - place[11]) < 0.02f);
    char name[32];
    CHECK(baekar_memory_set_note(m, "레시피", "soup") == 0 && baekar_memory_set_note(m, "x", "") == -1);
    CHECK(baekar_memory_get_note(m, 0, name, sizeof name) == 4 && strcmp(name, "soup") == 0);
    char answer[4096];
    CHECK(baekar_tool_definitions(NULL, 0) < (int64_t)sizeof answer && baekar_tool_definitions(answer, sizeof answer) > 500);
    CHECK(answer[0] == '[' && baekar_memory_tool_instructions(m, NULL, 0) > 100);
    CHECK(baekar_memory_call_tool(m, "find", "{\"query\":\"soup\"}") > 0 && baekar_memory_tool_answer(m, answer, sizeof answer) > 0);
    CHECK(strstr(answer, "레시피") && strstr(answer, "\"where\""));
    printf("tool: %s\n", answer);
    CHECK(baekar_memory_get_anchor(m, 0, name, sizeof name, pose) == 9 && strcmp(name, "레시피") == 0);
    CHECK(fabsf(pose[3] - place[3]) < 1e-5f && baekar_memory_get_anchor(m, 1, NULL, 0, NULL) == -1);
    baekar_memory_remove_anchor(m, "레시피");
    CHECK(baekar_memory_get_anchor(m, 0, NULL, 0, NULL) == -1);
    memset(view, 9, sizeof view);
    CHECK(baekar_memory_update(m, view, FW, FH, FW, 576, 576, 320, 240, 0, NULL, pose) == BAEKAR_SEARCHING);
    baekar_memory_destroy(m);
    saved[bytes / 2] ^= 1;
    CHECK(baekar_memory_create(saved, bytes) == NULL);
    free(saved);
    printf("memory: %lld bytes, recognized\n", (long long)bytes);

    /* A camera that swings to and fro by 0.1 units, felt as 0.2 m. */
    void *s = baekar_scale_create();
    double size[5] = {0};
    int known = 0;
    for (int i = 0; i < 500; i++) {
        double t = i / 100.0;
        baekar_scale_add(s, t, -0.2 * 36 * sin(6 * t), -9.80665, 0);
        float at[12] = {1, 0, 0, 0.1f * sinf(6 * t), 0, 1, 0, 0, 0, 0, 1, 0};
        if (i % 3 == 0) known = baekar_scale_update(s, t, at, size);
    }
    CHECK(known == 1 && fabs(size[0] - 2) < 0.02 && size[3] > 0.99);
    CHECK(baekar_scale_update(s, 5, NULL, size) == 0);
    baekar_scale_destroy(s);
    printf("scale: %.3f metres per unit, expected 2\n", size[0]);
    printf("odometry: %d of 60 frames tracked, moved (%.3f, %.3f, %.3f)\n", tracked, pose[3], pose[7], pose[11]);
    printf("ok: %d frames, worst corner error %.3f px, %.2f ms per frame\n", FRAMES, worst, ms / FRAMES);
    return 0;
}
