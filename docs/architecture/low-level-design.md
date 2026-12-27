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

## 4. Threads

| Thread | Work | Shared state |
|---|---|---|
| Camera queue | Copies the image, calls `submit` | None |
| Worker queue | Hand detection, `BaekARSession.update`, recording | It alone uses the session |
| Main | Draws `latest`, handles the mouse | Reads results; writes `UserInput` behind a lock |
| Short-lived jobs | Matching, one job per lost marker | Each writes only its own result slot |

`LatestFrameWorker` holds one waiting input, not a queue. `submit` replaces it and returns immediately, so the camera never waits. A `Mutex` guards the waiting input and the latest result, and is not held while tracking runs. `stop()` waits for the frame in progress, after which files can be closed safely.

`BaekARSession` itself has no lock. It belongs to one thread at a time, and the caller chooses which.

## 5. Interfaces

**Swift**

```swift
init(markers: [Marker]) throws(MarkerTrackerError)
func update(_ gray: GrayImage, camera: Intrinsics? = nil, motion: CameraMotion? = nil,
            hand: HandLandmarks? = nil, gaze: Point2? = nil, press: Point2? = nil) -> FrameResult
```

**C** ([`include/baekar.h`](../../include/baekar.h)): `create`, `add_marker`, `start`, `process`, `destroy` on an opaque handle. `process` writes 21 floats per marker into the caller's buffer, so a frame needs no object conversion. Motion goes in as 12 numbers, so each platform can use its own sensor fusion. The JNI functions and the Kotlin class `BaekAR` wrap the same calls. This interface has tracking and pose, not dragging.

## 6. Errors

| Kind | Example | Handling |
|---|---|---|
| Setup is wrong | Marker without texture | `MarkerTrackerError`, thrown once at start, with advice |
| Normal while running | Marker not visible | Not an error: it is missing from `FrameResult.markers` |
| Bad input from outside | Damaged PNG, dataset path that leaves its folder | Thrown by the reader before the engine sees it |
| Misuse from C | Bad stride, `process` before `start` | Return value -1 |

## 7. Patterns

| Pattern | Where | Why here |
|---|---|---|
| Facade | `BaekARSession` | One call instead of four components |
| Strategy | `FrameSource` | Dataset and synthetic frames behind one interface; a live camera pushes its frames instead |
| Pipeline | `FramePipeline` | Read, track, record: the same for window and headless runs |
| Producer and consumer with one slot | `LatestFrameWorker` | Bounded delay |
| State machine | `MarkerObservation.Mode`, `PinchGesture` | Pinch starts at 0.25 palm lengths and ends at 0.40, so it does not flicker |
| Command list | `DrawCommand` | Two renderers draw the same thing; Linux checks what the Mac shows |

## 8. Tests

- Synthetic camera with known truth: accuracy, recovery, ten markers, fast turns with blur, occlusion.
- The same engine through Swift, C and JNI.
- CI on Linux, macOS and an Android emulator.
- Not covered: real cameras and motion sensors, energy use, heat.

## 9. Known weak points

- `BaekARSession` and `NativeEngine` (in the bindings) both turn outlines into poses. Dragging on Android would be the moment to share that code.
- Prediction knows only how the camera turns. A camera that moves sideways, or a marker that is carried away while covered, is predicted in the wrong place.
- `OrientationHistory` exists in Swift and in Kotlin. Both are small, but a fix must go into both.
- The hand detector runs in the same worker as tracking, so a slow detector lowers the frame rate of both.
- Content can only be placed on the first marker.
