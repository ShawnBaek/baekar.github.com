/* BaekAR engine, C interface of the BaekARNative library.
 *
 *   void *e = baekar_create();
 *   baekar_add_marker(e, gray, width, height, width);
 *   if (baekar_start(e) == BAEKAR_OK) {
 *       float out[BAEKAR_VALUES_PER_MARKER];
 *       int found = baekar_process(e, frame, 640, 480, 640, fx, fy, cx, cy, NULL, out);
 *   }
 *   baekar_destroy(e);
 *
 * One engine must be used by one thread at a time. Images are 8-bit grey,
 * `stride` is bytes per row. Nothing leaves the device.
 */
#ifndef BAEKAR_H
#define BAEKAR_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* Per marker: found (0; 1; 2 = not seen, placed by motion sensors); corners x0 y0 ... x3 y3 in pixels, clockwise
 * from the marker's top left; camera_from_marker as 3x4 row-major.
 * Marker units: height 1, origin at the centre, x right, y down, z inwards. */
#define BAEKAR_VALUES_PER_MARKER 21

enum { BAEKAR_OK = 0, BAEKAR_NO_MARKERS = 1, BAEKAR_TOO_FEW_FEATURES = 2, BAEKAR_AMBIGUOUS = 3 };

void *baekar_create(void);
void baekar_destroy(void *engine);
/* Returns the marker's index, or -1. */
int32_t baekar_add_marker(void *engine, const uint8_t *gray, int32_t width, int32_t height, int32_t stride);
/* Call after the last marker was added. */
int32_t baekar_start(void *engine);
/* `motion` is NULL or 12 values from the motion sensors: world_from_camera as
 * 3x3 row-major in the middle of the exposure (any fixed world), then how the
 * camera turned while the shutter was open, as axis times angle in radians
 * (zeros when unknown). Camera axes: x right, y down, z forward. It keeps
 * markers through fast turns, motion blur and short occlusion.
 * `out` holds BAEKAR_VALUES_PER_MARKER floats per marker. Returns the number
 * of markers found, or -1. */
int32_t baekar_process(void *engine, const uint8_t *gray, int32_t width, int32_t height, int32_t stride,
                       double fx, double fy, double cx, double cy, const double *motion, float *out);

/* Camera motion without a marker. One object, one thread at a time.
 * The world begins at the first camera position. Move the camera sideways a
 * little to start. One camera cannot tell sizes: 1 unit is the typical
 * distance of the scene at the start. fx, fy, cx and cy must be right.
 * After BAEKAR_LOST the next frame starts a new, unrelated world. */
enum { BAEKAR_STARTING = 0, BAEKAR_TRACKING = 1, BAEKAR_LOST = 2 };

void *baekar_odometry_create(void);
void baekar_odometry_destroy(void *odometry);
/* Returns one of the states above, or -1 for bad input. `motion` is as for
 * baekar_process. When tracking, `out` receives world_from_camera as 3x4
 * row-major. */
int32_t baekar_odometry_update(void *odometry, const uint8_t *gray, int32_t width, int32_t height, int32_t stride,
                               double fx, double fy, double cx, double cy, const double *motion, float out[12]);

/* Real sizes for odometry, from an accelerometer. One object, one thread at a
 * time. It needs changes of speed, such as steps or a hand that starts and
 * stops. Times are in seconds, on one clock for frames and readings. */
void *baekar_scale_create(void);
void baekar_scale_destroy(void *scale);
/* A reading in m/s^2 about the camera's axes (x right, y down, z forward),
 * with gravity as the sensor feels it: at rest it measures 9.8 upwards. */
void baekar_scale_add(void *scale, double time, double x, double y, double z);
/* For every frame, with the pose from baekar_odometry_update, or NULL when it
 * was not tracking. Returns 1 when the scale is known; `out` then receives
 * metres per unit, the relative error to expect (one standard deviation), and
 * the direction in which things fall as x, y, z in the odometry's world.
 * Returns 0 while it is not known. */
int32_t baekar_scale_update(void *scale, double time, const float *world_from_camera, double out[5]);

/* The 21 joints of one hand. One object, one thread at a time. `model` holds the
 * bytes of a file made by tools/models/convert_hand.py; NULL when they are not. */
void *baekar_hand_create(const uint8_t *model, int64_t length);
void baekar_hand_destroy(void *hand);
/* `pixels` has 4 (RGBA), 3 (RGB) or 1 (grey) channels of 8 bits, `stride` bytes
 * per row. Returns 1 when there is a hand; `out` then receives x and y of each
 * joint in pixels: the wrist, then four per finger from thumb to little finger,
 * each ending at the tip. Returns 0 without a hand and -1 for bad input. */
int32_t baekar_hand_update(void *hand, const uint8_t *pixels, int32_t width, int32_t height, int32_t stride,
                           int32_t channels, float out[42]);

/* Places that are remembered: finds the camera where it has been before, now
 * or on another day. It includes odometry and the search for real sizes, so
 * use it instead of those. One object, one thread at a time.
 * Create it with what baekar_memory_save wrote earlier, or with NULL and 0 for
 * an empty map. Returns NULL when the bytes are damaged or not a map. */
enum { BAEKAR_SEARCHING = 3 };

void *baekar_memory_create(const uint8_t *map, int64_t length);
void baekar_memory_destroy(void *memory);
/* Optional, before the frame it belongs to; as for baekar_scale_add. */
void baekar_memory_add_acceleration(void *memory, double time, double x, double y, double z);
/* Returns BAEKAR_STARTING while the map is empty, BAEKAR_SEARCHING while this
 * place has not been recognized, BAEKAR_TRACKING with map_from_camera (3x4,
 * row-major) in `out`, or -1 for bad input. `time` matters only with
 * accelerations; `motion` is as for baekar_process and may be NULL. */
int32_t baekar_memory_update(void *memory, const uint8_t *gray, int32_t width, int32_t height, int32_t stride,
                             double fx, double fy, double cx, double cy, double time, const double *motion, float out[12]);
/* Returns how many bytes the map needs, and writes them if `capacity` is
 * enough. Call it with NULL and 0 to ask for the size. */
int64_t baekar_memory_save(void *memory, uint8_t *out, int64_t capacity);
/* Length of one map unit, or 0 while it is not known. */
double baekar_memory_metres_per_unit(void *memory);
/* Things left at a place, by name (UTF-8, ends with a zero). An anchor of the
 * same name moves. `pose` is map_from_anchor, 3x4 row-major. Returns 0, or -1
 * while the map is empty or when the pose is not a rotation. */
int32_t baekar_memory_set_anchor(void *memory, const char *name, const float pose[12]);
void baekar_memory_remove_anchor(void *memory, const char *name);
/* The anchors are numbered from 0. Returns the length of the name in bytes, or
 * -1 when there is no such anchor. `name` and `pose` may be NULL. */
int32_t baekar_memory_get_anchor(void *memory, int32_t index, char *name, int32_t capacity, float pose[12]);
/* A note about an anchor. Setting returns 0, or -1 when there is no such anchor.
 *
 * All functions below that write text return its length in bytes, write as much
 * as fits, and end it with a zero. Call them with NULL and 0 to ask for the
 * length; the text needs one byte more. */
int32_t baekar_memory_set_note(void *memory, const char *name, const char *note);
int64_t baekar_memory_get_note(void *memory, int32_t index, char *out, int64_t capacity);

/* For a language model on the device. Give it the instructions as its system
 * prompt and the definitions (a JSON array of functions) as its tools. When it
 * calls one, pass the name and the JSON arguments on, copy the answer, and give
 * it back to the model. A tool never fails: the answer then says what to do. */
int64_t baekar_tool_definitions(char *out, int64_t capacity);
/* They name the items that are here now: ask anew for every question. */
int64_t baekar_memory_tool_instructions(void *memory, char *out, int64_t capacity);
/* Runs the tool once and returns the length of its answer. */
int64_t baekar_memory_call_tool(void *memory, const char *tool, const char *arguments);
int64_t baekar_memory_tool_answer(void *memory, char *out, int64_t capacity);

#ifdef __cplusplus
}
#endif
#endif
