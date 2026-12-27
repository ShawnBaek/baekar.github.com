# High-level design

## 1. Problem

Given a live camera and a few reference pictures ("markers"), find each picture in every frame, compute where it is in 3D, and let the user pick and drag content placed on it.

**Functional requirements**

- Track several markers at once: outline in pixels and 6-DoF pose.
- Follow the camera through an unknown place, without a marker, in metres when there is an accelerometer.
- Keep markers through fast turns, motion blur and short occlusion, when motion sensors are available.
- Recover on its own after a marker was covered or left the view.
- Pick and drag content by pinching, by looking and pinching, or with a mouse or finger.
- Show content on the marker: an image, or the live window of another app (macOS).

**Non-functional requirements**

| Requirement | Target | Today |
|---|---|---|
| Latency | Under 33 ms per frame, to keep up with 30 fps | 2.5 ms median with 1 marker; at most 14 ms with 10 (Linux, synthetic camera) |
| Accuracy | Under 1 px, without drift | 0.05 px median with 1 marker, 0.16 px with 10 (synthetic camera) |
| Privacy and availability | Works offline; no image leaves the device | No network code at all |
| Size | Android library at most 1 MB | 248 KB |
| Portability | One engine for iOS, macOS, Linux and Android | Yes |

Real cameras and phones have not been measured yet.

**Out of scope for now:** recognizing a place again, more than one hand, sharing between devices. The [roadmap](../roadmap.md) covers the first.

## 2. Components

```mermaid
flowchart TB
    subgraph apps["Applications"]
        demo["BaekARApp<br/>macOS and Linux demo"]
        android["Android demo<br/>Kotlin"]
    end
    subgraph api["Public API"]
        session["BaekARSession<br/>Swift facade"]
        bindings["BaekARBindings<br/>C and JNI facade"]
    end
    subgraph engine["Engine: no platform code"]
        tracker["MarkerTracker<br/>where are the markers in the image?"]
        odometry["VisualOdometry<br/>where is the camera, without a marker?"]
        scale["ScaleEstimator<br/>how many metres is one unit?"]
        odometry --> scale
        pose["PlanarPoseEstimator<br/>where are they in 3D?"]
        interaction["PinchGesture, DragController<br/>what does the user do with them?"]
    end
    core["BaekARCore: images, vectors, poses"]
    demo --> session
    android --> bindings
    session --> tracker & pose & interaction
    bindings --> tracker & pose & odometry & scale
    engine --> core
```

| Component | Its one job | Does not know about |
|---|---|---|
| `CameraCapture`, `DatasetReader`, `SyntheticFrameSource` | Produce frames | Tracking |
| `VisionHandDetector` | Image to 21 hand joints | What a pinch is |
| `OrientationHistory` | Sensor readings to the camera's orientation and turn at the time of a frame | Images, markers |
| `HeadphoneMotion`, `HeadPointer` | Read the headphones; head direction to a pointer in the frame | Content |
| `MotionTracker` (Kotlin) | Read the phone's sensors; the same answer as `OrientationHistory` | Images |
| `LatestFrameWorker` | Run tracking off the main thread, always on the newest frame | What the work is |
| `BaekARSession` | Coordinate one frame: track, estimate, interact | Cameras, windows, drawing |
| `MarkerTracker` | Image to marker outlines, over time | 3D |
| `VisualOdometry` | Images to the camera's path and a few hundred points, in a world of its own | Markers, content |
| `ScaleEstimator` | Camera path and accelerometer readings to metres per unit, its expected error, and the direction of gravity | Images; it does not change the path |
| `RelativePoseEstimator` | Two views of the same points to the possible movements between them | Images, time |
| `BundleAdjuster` | Move cameras and points until they agree with what was seen | Which points or keyframes to use |
| `PlanarPoseEstimator` | Outline and camera to 3D pose | Images |
| `PinchGesture` | Joints to "pinching" or not | Content |
| `DragController`, `PlaneScene` | Pointer to moved content | Where the pointer came from |
| `Overlay` | Result to a list of draw commands | How to draw |
| `MetalRenderer`, `SoftwareRenderer` | Draw commands to pixels | AR |
| `DatasetWriter`, `CaptureRecorder` | Save sessions for replay | Tracking |
| `MarkerBenchmark` | Accuracy and speed against a known truth | The app |

## 3. Data flow of one frame

```mermaid
sequenceDiagram
    participant Camera as CameraCapture
    participant Worker as LatestFrameWorker
    participant Session as BaekARSession
    participant Tracker as MarkerTracker
    participant Pose as PlanarPoseEstimator
    participant UI as MetalRenderer
    Camera->>Worker: submit(frame)
    Note over Worker: replaces a waiting frame
    Worker->>Session: update(image, camera, motion, hand, gaze, press)
    Session->>Tracker: process(image, camera, motion)
    Tracker-->>Session: outline of each marker
    Session->>Pose: marker(corners, camera)
    Pose-->>Session: 3D pose
    Session->>Session: pick or drag content
    Session-->>Worker: FrameResult
    UI->>Worker: latest
    Worker-->>UI: frame with its own result
```

The renderer draws the frame a result was computed from, never a newer one. The picture may be a frame late, but the outline always sits on the marker.

## 4. Main decisions and their cost

| Decision | Alternative | Why | Cost |
|---|---|---|---|
| Detect rarely, track every frame | Detect in every frame | Following known points is much cheaper than searching the whole image | Two code paths, and a state per marker |
| Align every frame with the marker image | Track only from frame to frame | Small errors would add up; the outline would drift | Extra work per frame |
| Motion sensors guide the search; the picture decides | Fuse both in a filter | Sensors only compare nearby frames, so drift and bias do not matter, and nothing needs calibration | Frame and sensor times must share a clock; position is not predicted |
| The scale is found beside odometry, not inside it | One joint optimization of images and accelerometer (VINS-Mono) | Odometry works without sensors, and each part can be tested alone | The accelerometer does not help the path through moments without images |
| Odometry improves only the last seven keyframes | Improve the whole path | Constant time per frame on a phone | Small errors add up along the path, until places are recognized again (M3) |
| Drop old frames, keep the newest | Queue every frame | A queue grows when tracking is slower than the camera, and the delay with it | Not every frame is analysed live. Replay and benchmarks process all of them. |
| The app supplies frames and hand joints | The engine opens the camera | Same engine on every platform, and tests need no camera | The app writes a few more lines |
| One result object per frame | Separate callbacks for tracking, hands and touch | Parts of different frames can never be mixed | Everything waits for the slowest part |
| Own vision code | OpenCV | 248 KB, one language, no license or packaging trouble | We write, test and maintain it |
| Library inside the app | Tracking on a server | No network delay, works offline, private | Limited by the phone's speed and battery |

## 5. What fails, and what happens then

| Failure | Behaviour |
|---|---|
| Marker covered, with motion sensors | Kept where the sensors place it for up to 15 frames, marked `isPredicted` |
| Only a strip of the marker in view, with motion sensors | Keeps its last shape and is only moved, because its far corners would be guesses |
| No sensor, or no readings for this frame | `motion` is nil; tracking works from the picture alone |
| Marker covered or out of view | Reported as not found; searched for at once, then every third frame |
| Odometry sees too few known points | `.lost`; the next frame starts a new, unrelated world |
| Movement does not tell the scale within 5 % | No estimate, instead of a wrong one |
| Camera only turns, before odometry has started | It keeps waiting: without sideways movement there is no depth |
| Tracking slower than the camera | Frames are skipped; delay stays at about one frame |
| Wrong match | Rejected: the marker image must agree with the frame at that place |
| Flat marker looks the same from two angles | Both poses are refined; the one closer to the previous frame wins a tie |
| Marker with too little texture, or two that look alike | An error at start that says what to use instead |
| Hand lost during a drag | The drag ends and the content stays where it is |

## 6. When the load grows

- **More markers.** The frame's features are computed once and shared. Matching runs in parallel, one job per lost marker, but its cost grows with the number of markers. For hundreds, add an index that proposes a few candidates first (for example a vocabulary tree).
- **Larger images.** The demo reduces frames to 640 pixels before tracking.
- **Whole rooms.** Needs a map instead of a marker list: keyframes with descriptors, a pose graph, and a retrieval step for relocalization (roadmap M3). `VisualOdometry` already provides the keyframes. Producers, `LatestFrameWorker` and renderers stay as they are.
