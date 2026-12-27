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

#ifdef __cplusplus
}
#endif
#endif
