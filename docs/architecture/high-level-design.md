# High-level design

## 1. Problem

Given a live camera and a few reference pictures ("markers"), find each picture in every frame, compute where it is in 3D, and let the user pick and drag content placed on it.

**Functional requirements**

- Track several markers at once: outline in pixels and 6-DoF pose.
- Follow the camera through an unknown place, without a marker, in metres when there is an accelerometer.
- Remember a place, find the camera in it on another day, and keep what was left there.
- Let a language model on the device answer where things are, and place and move them.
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
| Size | Android library at most 1 MB | 412 KB |
| Portability | One engine for iOS, macOS, Linux and Android | Yes |

Real cameras and phones have not been measured yet.

**Out of scope for now:** more than one hand, sharing between devices.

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
        memory["SpatialMemory<br/>where in the known world is the camera?"]
        memory --> odometry & scale
        odometry["VisualOdometry<br/>where is the camera, without a marker?"]
        tools["SpatialTools<br/>what may a language model ask and change?"]
        tools --> memory
        scale["ScaleEstimator<br/>how many metres is one unit?"]
        odometry --> scale
        pose["PlanarPoseEstimator<br/>where are they in 3D?"]
        interaction["PinchGesture, DragController<br/>what does the user do with them?"]
        hand["HandTracker<br/>where are the joints of the hand?"]
        network["NeuralNetwork<br/>runs a model file"]
        hand --> network
    end
    core["BaekARCore: images, vectors, poses"]
    demo --> session
    android --> bindings
    session --> tracker & pose & interaction
    bindings --> tracker & pose & odometry & scale & memory & tools & hand
    demo --> hand
    engine --> core
```

| Component | Its one job | Does not know about |
|---|---|---|
| `CameraCapture`, `DatasetReader`, `SyntheticFrameSource` | Produce frames | Tracking |
| `VisionHandDetector` | Image to 21 hand joints, with Apple Vision | What a pinch is |
| `HandTracker` | Images to 21 hand joints over time, with its own networks, on every platform | What a pinch is |
| `HandWorker` (Android demo) | Run `HandTracker` off the camera thread, always on the newest picture | What is drawn |
| `NeuralNetwork` | Run a trained network from a file: numbers in, numbers out | What the numbers mean |
| `OrientationHistory` | Sensor readings to the camera's orientation and turn at the time of a frame | Images, markers |
| `HeadphoneMotion`, `HeadPointer` | Read the headphones; head direction to a pointer in the frame | Content |
| `MotionTracker` (Kotlin) | Read the phone's sensors; the same answer as `OrientationHistory` | Images |
| `LatestFrameWorker` | Run tracking off the main thread, always on the newest frame | What the work is |
| `BaekARSession` | Coordinate one frame: track, estimate, interact | Cameras, windows, drawing |
| `MarkerTracker` | Image to marker outlines, over time | 3D |
| `VisualOdometry` | Images to the camera's path and a few hundred points, in a world of its own | Markers, content |
| `SpatialMemory` | Coordinate remembering: follow with odometry, learn, recognize, correct | How a place is saved to disk, what anchors mean |
| `SpatialTools` | A language model's tool call to a change of the memory and an answer in words | The model, its runtime, how a place is recognized |
| `SpatialModelTool` | Offer the same tools to Apple's Foundation Models | What the tools do |
| `SpatialMap` | Hold points, keyframes and anchors; turn them into bytes and back | How they were found |
| `PlaceRecognizer` | One picture to a camera position in a map, or nothing | Time, odometry |
| `PoseGraph` | Spread the error of a closed loop over the path | Points, pictures |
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
| Odometry improves only the last seven keyframes | Improve the whole path | Constant time per frame on a phone | Small errors add up along the path, until `SpatialMemory` recognizes a place |
| Recognize through an index of the descriptors themselves | A trained vocabulary (bag of words) or a neural network | Nothing to train or ship; the hits are already pairs of points | More memory per point; changes of light and viewpoint are limited to what the descriptors bear |
| What was seen before the place is recognized waits in a separate sketch | Start a second map at once | One map with one set of coordinates | Until then there is no pose |
| The model calls tools; the engine contains no model | Link a runtime such as llama.cpp | Every app and platform picks its own model, and the engine stays small | The app writes the loop between model and tools |
| Tools speak of left, right and metres from the user | Coordinates | Small models cannot do geometry, and people do not ask for coordinates | An answer is out of date when the user has turned |
| The system prompt names the items | Let the model look them up | Small models otherwise ask "which recipe?" instead of looking | A prompt that changes, at most 50 names |
| Correct the path, move points along (pose graph) | Adjust all points and cameras together | Milliseconds instead of seconds | Points are not as exact as they could be |
| Drop old frames, keep the newest | Queue every frame | A queue grows when tracking is slower than the camera, and the delay with it | Not every frame is analysed live. Replay and benchmarks process all of them. |
| The app supplies frames and hand joints | The engine opens the camera | Same engine on every platform, and tests need no camera | The app writes a few more lines |
| One result object per frame | Separate callbacks for tracking, hands and touch | Parts of different frames can never be mixed | Everything waits for the slowest part |
| Own vision code | OpenCV | 412 KB, one language, no license or packaging trouble | We write, test and maintain it |
| Library inside the app | Tracking on a server | No network delay, works offline, private | Limited by the phone's speed and battery |

## 5. What fails, and what happens then

| Failure | Behaviour |
|---|---|
| Marker covered, with motion sensors | Kept where the sensors place it for up to 15 frames, marked `isPredicted` |
| Only a strip of the marker in view, with motion sensors | Keeps its last shape and is only moved, because its far corners would be guesses |
| No sensor, or no readings for this frame | `motion` is nil; tracking works from the picture alone |
| Marker covered or out of view | Reported as not found; searched for at once, then every third frame |
| Odometry sees too few known points | `.lost`; the next frame starts a new, unrelated world. `SpatialMemory` looks for the place in every frame and goes on in the old map |
| A place looks like another | At least 25 points spread over the picture must agree on one position, and with fewer than 60 the next keyframe must confirm it |
| A model sends a wrong call | An answer that says what to do instead; nothing changes |
| A model asks while the place is unknown | Names, notes and neighbours still; `place` and `move` ask to look around |
| Saved map damaged | An error that says so; every number in the file is checked |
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
- **Whole buildings.** The index finds candidates without going through the map, but tracking keeps all of it in memory: about 0.2 KB per point, more with the index. Split it into areas and load the ones nearby.
