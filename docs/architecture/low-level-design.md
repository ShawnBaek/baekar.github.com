# Low-level design

Read the [high-level design](high-level-design.md) first.

## 1. Types

```mermaid
classDiagram
    class BaekARSession {
        +scene: PlaneScene
        +init(markers) throws
        +update(image, camera, motion, hand, gaze, press) FrameResult
    }
    class FrameResult {
        +markers: [TrackedMarker]
        +pointer: Point2?
        +isPressed: Bool
        +scene: PlaneScene
    }
    class MarkerTracking {
        <<protocol>>
        +process(frame) [MarkerObservation]
    }
    class MarkerTracker {
        -references: [ReferenceMarker]
        -states: [TrackState?]
        -previous: ImagePyramid?
    }
    class MarkerDetector {
        +detect(reference, features, image) TrackState?
        +align(reference, homography, image) TrackState?
    }
    class OrientationHistory {
        +add(gyro, time)
        +add(orientation, time)
        +motion(time, exposure) CameraMotion?
    }
    class PlanarPoseEstimator {
        +marker(width, height, corners, intrinsics, previous) Pose?
    }
    class FrameSource {
        <<protocol>>
        +next() Frame?
    }
    BaekARSession --> MarkerTracker
    BaekARSession --> PlanarPoseEstimator
    BaekARSession --> PinchGesture
    BaekARSession --> DragController
    BaekARSession ..> FrameResult
    MarkerTracker ..> CameraMotion
    OrientationHistory ..> CameraMotion
    MarkerTracking <|.. MarkerTracker
    MarkerTracker --> MarkerDetector
    MarkerTracker --> OpticalFlow
    FrameSource <|.. DatasetReader
    FrameSource <|.. SyntheticFrameSource
```

Data that crosses a component border is a `struct` (`Frame`, `FrameResult`, `Pose`, `Quad`): a copy that no other thread can change. Things with a lifetime or history are classes: `BaekARSession`, `MarkerTracker`, `LatestFrameWorker`.

`ReferenceMarker` is what we know about a marker before the camera starts; it never changes. `TrackState` is where we believe it is now; it is replaced every frame.

## 2. States of one marker

```mermaid
stateDiagram-v2
    [*] --> lost
    lost --> detected: found by its features
    detected --> tracked: followed into the next frame
    tracked --> tracked: followed and aligned
    tracked --> lost: too few points agree
    detected --> lost: too few points agree
    tracked --> predicted: not seen, sensors available
    detected --> predicted: not seen, sensors available
    predicted --> tracked: seen again at the expected place
    predicted --> detected: found by its features
    predicted --> lost: 15 frames without being seen, or out of view
```

A marker lost in a frame is searched for in that same frame, so it can go straight back to `detected`.

## 3. `MarkerTracker.process`, step by step

1. **Motion** (if given). From the turn since the last frame, compute where every pixel moved (a homography, K R K⁻¹), and from the turn during the exposure, how the picture is blurred.
2. **Pyramid.** Build the frame at four sizes, for large movements.
3. **Follow.** For each known marker, move up to 60 points from the last frame with optical flow, starting at the place the motion gives. Fit a homography with RANSAC and ignore outliers.
4. **Align.** Draw the marker as it should look there, with the same motion blur, compare it with the frame, and correct the homography. This removes drift.
5. **Predict.** If following fails and there is motion, align at the expected place with a wider search. If that fails too, keep the marker there as `predicted`.
6. **Detect.** Only if a marker is missing: find features in the frame once, match them against every missing marker in parallel, then align. Every second attempt doubles the image to find small markers.
7. **Commit.** Store the new states and the pyramid for the next frame.

## 4. `VisualOdometry.update`, step by step

```mermaid
stateDiagram-v2
    [*] --> starting
    starting --> starting: too little sideways movement, or two explanations left
    starting --> tracking: one movement explains three pictures
    tracking --> tracking: at least 12 known points agree
    tracking --> lost: fewer
    lost --> starting: next frame, new world
```

1. **Predict.** The camera goes on as in the last frame, turned as the gyroscope says.
2. **Follow.** Optical flow for up to 220 corners, starting where the prediction puts them. Following a corner back must lead to where it came from.
3. **Start** (once). Find the movements that explain the corners' paths since the first picture (RANSAC, up to several candidates). Check each against a picture in between with a small bundle adjustment. Accept one only if it is clearly the best.
4. **Locate.** Camera pose from the points whose place is known (Levenberg-Marquardt, Huber weights). Points off by more than 3 pixels are dropped.
5. **Keyframe?** When a third of the known points are gone, or corners moved by 18 pixels in a way that turning does not explain. Then: place new points seen from two directions, adjust the last seven keyframes and their points together, drop outliers, and pick new corners in empty areas. Older keyframes that share points are held fixed; they keep the window attached to the path.

`BundleAdjuster` eliminates the points first (Schur complement), so it solves for 42 unknowns instead of about a thousand. Tracks are kept in an array and random numbers have a fixed seed, so the same frames always give the same path.

### Metres: `ScaleEstimator`

An accelerometer feels changes of speed. Take two stretches of half a second in a row: the change of the mean speed between them follows from the readings alone, and the camera has seen the same change in its own units. Every frame gives three such equations. The unknowns are 1 / scale, gravity in the camera's world, the sensor's constant error, and its place beside the camera: ten numbers, linear, so there is no start value to get wrong.

- Solving for 1 / scale, not scale, keeps the noise of the camera positions out of the factors; otherwise noise would make every scale too small.
- Known beforehand: gravity is 9.81 m/s², the constant error is around 0.1 m/s², and the sensor is within about 10 cm.
- Old equations fade over 20 seconds, so memory and time per frame are constant.
- The expected error comes from what the solution leaves unexplained, plus 1 %. Above 5 % there is no estimate.
- Frames wait until the readings around them have arrived.

## 5. Threads

| Thread | Work | Shared state |
|---|---|---|
| Camera queue | Copies the image, calls `submit` | None |
| Worker queue | Hand detection, `BaekARSession.update`, recording | It alone uses the session |
| Main | Draws `latest`, handles the mouse | Reads results; writes `UserInput` behind a lock |
| Short-lived jobs | Matching, one job per lost marker | Each writes only its own result slot |

`LatestFrameWorker` holds one waiting input, not a queue. `submit` replaces it and returns immediately, so the camera never waits. A `Mutex` guards the waiting input and the latest result, and is not held while tracking runs. `stop()` waits for the frame in progress, after which files can be closed safely.

`BaekARSession` itself has no lock. It belongs to one thread at a time, and the caller chooses which.

## 6. Interfaces

**Swift**

```swift
init(markers: [Marker]) throws(MarkerTrackerError)
func update(_ gray: GrayImage, camera: Intrinsics? = nil, motion: CameraMotion? = nil,
            hand: HandLandmarks? = nil, gaze: Point2? = nil, press: Point2? = nil) -> FrameResult
```

**C** ([`include/baekar.h`](../../include/baekar.h)): `create`, `add_marker`, `start`, `process`, `destroy` on an opaque handle. `process` writes 21 floats per marker into the caller's buffer, so a frame needs no object conversion. Motion goes in as 12 numbers, so each platform can use its own sensor fusion. The JNI functions and the Kotlin class `BaekAR` wrap the same calls. This interface has tracking, pose and odometry (`baekar_odometry_*`), not dragging.

## 7. Errors

| Kind | Example | Handling |
|---|---|---|
| Setup is wrong | Marker without texture | `MarkerTrackerError`, thrown once at start, with advice |
| Normal while running | Marker not visible | Not an error: it is missing from `FrameResult.markers` |
| Bad input from outside | Damaged PNG, dataset path that leaves its folder | Thrown by the reader before the engine sees it |
| Misuse from C | Bad stride, `process` before `start` | Return value -1 |

## 8. Patterns

| Pattern | Where | Why here |
|---|---|---|
| Facade | `BaekARSession` | One call instead of four components |
| Strategy | `FrameSource` | Dataset and synthetic frames behind one interface; a live camera pushes its frames instead |
| Pipeline | `FramePipeline` | Read, track, record: the same for window and headless runs |
| Producer and consumer with one slot | `LatestFrameWorker` | Bounded delay |
| State machine | `MarkerObservation.Mode`, `PinchGesture` | Pinch starts at 0.25 palm lengths and ends at 0.40, so it does not flicker |
| Command list | `DrawCommand` | Two renderers draw the same thing; Linux checks what the Mac shows |

## 9. Tests

- Synthetic camera with known truth: accuracy, recovery, ten markers, fast turns with blur, occlusion.
- Synthetic room with known truth: three paths, turning on the spot, loss and restart. KITTI by hand, because its license does not allow a copy here.
- The same engine through Swift, C and JNI.
- CI on Linux, macOS and an Android emulator.
- Not covered: real cameras and motion sensors, energy use, heat.

## 10. Known weak points

- `BaekARSession` and `NativeEngine` (in the bindings) both turn outlines into poses. Dragging on Android would be the moment to share that code.
- Prediction knows only how the camera turns. A camera that moves sideways, or a marker that is carried away while covered, is predicted in the wrong place.
- `OrientationHistory` exists in Swift and in Kotlin. Both are small, but a fix must go into both.
- Odometry cannot place new points while the camera only turns. A quick turn on the spot loses it once the known points have left the view.
- The scale of odometry drifts a little along the path, and `ScaleEstimator` reports only the recent one. It trusts that frames and readings share a clock; it does not measure the delay.
- Odometry is not connected to `BaekARSession`.
- The hand detector runs in the same worker as tracking, so a slow detector lowers the frame rate of both.
- Content can only be placed on the first marker.
