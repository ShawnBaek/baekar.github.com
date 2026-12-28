<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/readme-design/cover-dark.png">
  <img src="docs/readme-design/cover.png" width="936" alt="BaekAR. A camera follows a path around a tracked object.">
</picture>

**Offline augmented reality in pure Swift.** BaekAR finds pictures you choose in camera frames, returns their position in 3D and lets people pick and drag content on them by hand. Everything runs on the device. It needs no server, no account and no third-party library.

I built BaekAR for my master's thesis at Yonsei University in 2012 (Windows, OpenCV, DirectX). This is the same idea rewritten in Swift 6.4. It also follows the camera without a marker and remembers places. Next, it learns to work with a language model on the device ([roadmap](docs/roadmap.md)).

## Quick start

```bash
git clone https://github.com/ShawnBaek/baekar.github.com.git
cd baekar.github.com
```

See it work without a camera, on macOS or Linux:

```bash
swift run -c release BaekARApp --headless --simulate --frames 60 --screenshot demo.png
```

It prints `60 frames, marker found in 60` and draws the last frame into `demo.png`. On a Mac, use the camera and point it at [this marker](assets/marker/baekar.png), printed or on a phone:

```bash
scripts/make_app.sh && open dist/BaekAR.app
```

## Use it in Swift

Add the package and the product `BaekAR`:

```swift
.package(url: "https://github.com/ShawnBaek/baekar.github.com.git", branch: "master")
```

```swift
import BaekAR

let session = try BaekARSession(markers: [.init(name: "poster", image: posterGray)])
let result = session.update(GrayImage(width: 640, height: 480, pixels: cameraPixels))

if let poster = result["poster"] {
    print(poster.corners)  // outline in pixels
    print(poster.pose)     // camera_from_marker
}
```

- Images are 8-bit grey, row by row. `ImageFile.load(path).gray` (product `BaekARImageIO`) reads JPEG and PNG.
- Pass `camera:` for exact distances. Without it, a typical camera is assumed.
- Pass `hand:` (21 joints from any hand detector) or `press:` (mouse or touch) to let people drag `session.scene` content.
- Pass `motion:` to keep markers through fast turns, motion blur and short occlusion. `gaze:` lets people pick content by looking at it and pinching.
- For live video, `LatestFrameWorker` runs a session in the background and skips frames it cannot keep up with.

### Motion sensors

Feed the phone's gyroscope into an `OrientationHistory` and ask it about each frame:

```swift
var history = OrientationHistory()

// For every CMDeviceMotion m (100 readings a second or more). Portrait device axes to camera axes:
let rate = Vec3(m.rotationRate.x, m.rotationRate.y, m.rotationRate.z)
history.add(gyro: Mat3.backCameraFromDevice() * rate, at: m.timestamp)

// For every frame. Both times are in seconds, on the clock of the readings:
let motion = history.motion(at: middleOfExposure, exposure: exposureDuration)
let result = session.update(gray, camera: intrinsics, motion: motion)
```

A marker with `isPredicted` was not seen in this frame; the sensors placed it where it was a moment ago, for up to 15 frames. AirPods know where the head points: `HeadPointer` turns `CMHeadphoneMotionManager` attitudes into the `gaze:` position. Try it on a Mac with `open dist/BaekAR.app --args --head --window Safari`.

### Remember a place

`SpatialMemory` finds the camera where it has been before, now or on another day. No marker, no server:

```swift
let memory = SpatialMemory()  // on return: SpatialMemory(map: try SpatialMap(encoded: savedBytes))

// For every frame. `camera` must be right here; the rest is optional.
let place = memory.update(gray, camera: intrinsics, motion: motion, time: middleOfExposure, accelerations: accelerations)
if let pose = place.pose {                  // map_from_camera
    memory.setAnchor("recipe", at: pose)    // leave something here
}

for anchor in memory.map.anchors { print(anchor.name, anchor.pose) }
let bytes = memory.map.encoded()            // [UInt8], for a file; it holds no pictures
```

- `place.state` is `.starting` with an empty map until the camera has moved sideways a little, `.searching` while a known map has not been recognized yet, and `.tracking` when `pose` is known.
- When the camera comes back to where it was, the whole map is corrected and `place.isCorrected` is true. Anchors move along, so read their poses again.
- With `accelerations` the map learns real sizes: `memory.map.metresPerUnit`.
- `settings.isLearning = false` keeps the map as it is.
- A map holds points and their descriptors, no pictures. Treat it as private all the same: it describes a room.

`SpatialMemory` also contains the two parts under "Without a marker". Use them alone when nothing has to be remembered.

### Let a language model use the memory

"Where did I leave the recipe?" `SpatialTools` gives a model on the device four tools: `describe`, `find`, `place` and `move`. BaekAR contains no model; your app brings one.

```swift
let prompt = SpatialTools.instructions(for: memory)  // system prompt; make it anew for every question
let tools = SpatialTools.definitions                 // JSON array of functions, the form most runtimes take

// When the model calls a tool, on the thread that updates `memory`:
let answer = SpatialTools.call("find", arguments: #"{"query": "recipe"}"#, on: memory)
// {"found":[{"name":"recipe","note":"tomato soup","where":"1.5 m away, to the left"}]}
```

- Give `answer` back to the model, and its next message to the user.
- A call never fails. When it cannot be done, the answer is `{"error": "…"}` and says what to do instead.
- Positions are as the user sees them. Distances need `accelerations` (see above); without them only directions are told, and `place` works only where the user looks.
- `memory.setAnchor("recipe", at: pose, note: "tomato soup")` leaves something with a note, which `find` searches too.
- There is no tool that deletes. Do that in your app, with `memory.removeAnchor`.

With the model that is part of iOS and macOS 26, add the product `BaekARFoundationModels`:

```swift
let tools = try SpatialModelTool.all { name, arguments in
    await tracking.call(name, arguments)  // your actor that owns `memory` runs SpatialTools.call
}
let session = LanguageModelSession(tools: tools, instructions: prompt)
let answer = try await session.respond(to: "Where did I leave the recipe?").content
```

### Hands

`HandTracker` finds the 21 joints of one hand in pure Swift, on every platform. On Apple systems you can use Vision instead. The model is a separate file (7.7 MB) that you make once from Google's MediaPipe Hands (Apache-2.0):

```bash
scripts/fetch_hand_model.sh hand.baekarnet
```

```swift
let tracker = HandTracker(modelBytes)!       // [UInt8] of hand.baekarnet; nil when it is another file

// For every frame, in colour:
let hand = tracker.update(image)             // RGBImage in, HandLandmarks? out
let result = session.update(image.gray, camera: intrinsics, hand: hand)  // pinch to drag content
```

- It searches the whole picture only while there is no hand; after that it looks where the hand was. Call `reset()` when the camera changes.
- In Kotlin: `HandTracker(bytes).update(buffer, width, height, stride, channels = 4)`. `PinchGesture().update(joints)` tells whether thumb and index finger touch. In C: `baekar_hand_create` and `baekar_hand_update`.
- Try it on photos: `swift run -c release baekar-eval hand --network hand.baekarnet --out report photo.jpg`.

### Without a marker

`VisualOdometry` follows the camera through a place it has never seen:

```swift
let odometry = VisualOdometry()

// For every frame. `camera` must be right here; `motion` is optional.
let position = odometry.update(gray, camera: intrinsics, motion: motion)
if let pose = position.pose {
    print(pose)                   // world_from_camera
    print(position.points.count)  // known points in view, with their place in the world
}
```

- Move the camera sideways a little to start. Turning on the spot shows no depth, so it keeps `.starting`.
- The world begins at the first camera position. One camera cannot tell sizes: 1 unit is the typical distance of the scene at the start. `ScaleEstimator` below finds the metres.
- `.lost` means that the view changed too much. The next frame starts a new world, and `position.world` counts up. Recognizing a place again is the next milestone.

#### Real sizes

`ScaleEstimator` compares the camera's path with the phone's accelerometer and says how many metres 1 unit is:

```swift
var scale = ScaleEstimator()

// For every CMDeviceMotion m, on the clock of the frames:
let g = -9.80665
scale.add(acceleration: .backCameraFromDevice() * Vec3((m.gravity.x + m.userAcceleration.x) * g,
                                                       (m.gravity.y + m.userAcceleration.y) * g,
                                                       (m.gravity.z + m.userAcceleration.z) * g), at: m.timestamp)

// For every frame:
scale.update(position.pose, at: middleOfExposure)
if let s = scale.estimate {
    print(s.metresPerUnit, s.uncertainty)  // for example 1.84 and 0.02, which means ± 2 %
    print(s.down)                          // which way things fall in this world
}
```

- It needs changes of speed: steps, or a hand that starts and stops. Without them `estimate` stays nil rather than guessing.
- Frames and readings must share a clock. 15 ms between them costs about 2 % of accuracy, 30 ms about 4 %.

## Use it in Kotlin

`scripts/build_android.sh` builds the AAR and a camera demo. The demo draws the marker and the joints of a hand, lets you move a square by pinching it, and shows how long both take and how hot the phone gets. Every CI run keeps the finished app as the artifact `android`.

```kotlin
val ar = BaekAR(listOf(Marker("poster", bitmap)))
val markers = ar.process(yPlane.buffer, width, height, yPlane.rowStride, camera)
ar.close()
```

`MotionTracker(context, sensorOrientation)` reads the phone's sensors; pass `motion = tracker.at(middleOfExposure, exposure)` to `process`. The [demo](android/demo/src/main/java/com/baekar/demo/MainActivity.kt) shows how to get these times from Camera2.

`VisualOdometry().update(...)` follows the camera without a marker, as in Swift. `SpatialMemory(savedBytes)` remembers places: `update`, `setAnchor`, `anchors`, `save`. For a language model, give it `memory.toolInstructions` and `SpatialMemory.toolDefinitions`, and answer its calls with `memory.callTool(name, arguments)`. For real sizes, create the tracker with `withAcceleration = true` and call `ScaleEstimator().update(pose, middleOfExposure, tracker.accelerations())` for every frame.

## Use it from C and other languages

`scripts/build_native.sh linux out/` builds `libBaekARNative.so`. The interface is one header: [`include/baekar.h`](include/baekar.h).

## Conventions

| | |
|---|---|
| Pixels | Origin top left, x right, y down. Whole numbers are pixel centres. |
| Corners | Clockwise from the marker image's top left. |
| Camera axes | x right, y down, z forward (OpenCV). |
| Marker axes | Origin at the centre, x right, y down, z into the marker. The marker is 1 high. |
| `pose` | camera_from_marker. Multiply its translation by the printed height for metres. |
| Threads | One session or engine per thread at a time. |

## Platforms

| | macOS 15+ | iOS 18+ | Linux | Android 7+ |
|---|---|---|---|---|
| Marker tracking, pose, dragging | yes | yes | yes | tracking and pose |
| Camera motion without a marker | yes | yes | yes | yes |
| Remembering places | yes | yes | yes | yes |
| Tools for a language model | yes | yes | yes | yes |
| Real sizes without a marker | no accelerometer | yes | bring readings | yes |
| Motion sensors | AirPods as pointer | gyroscope, AirPods | bring readings | built in (`MotionTracker`) |
| Hand joints (`HandTracker`, with a model file) | yes, or Apple Vision | yes, or Apple Vision | yes | yes |
| Demo | window, camera, other apps' windows as 3D planes | sensor recorder ([ios/App](ios/App)) | no window | camera |

CI builds all of these and runs them on Linux, a Mac and an Android emulator, with synthetic frames and one photo of a hand. Real cameras, moving hands and window capture still have to be checked on devices.

## Size and accuracy

| Library (engine with C and JNI interface) | On disk | Compressed |
|---|---|---|
| arm64, Embedded Swift, needs only libc | 445 KB | 230 KB |
| x86-64, Embedded Swift, needs only libc | 576 KB | 266 KB |
| x86-64, regular Swift with its runtime included | 6.8 MB | 2.4 MB |

300 frames of the synthetic camera at 640 x 480, on a cloud Linux machine:

| | Swift engine | Previous C++ engine (OpenCV) |
|---|---|---|
| 1 marker: found / median corner error / median time | 100 % / 0.05 px / 2.5 ms | 100 % / 0.84 px / 21 ms |
| 10 markers: found / median corner error / slowest frame | 100 % / 0.16 px / 14 ms | 99.8 % / 3.98 px / 202 ms |

The same camera shaken by hand-like swings, with 10 ms of motion blur and noise, one marker:

| Fastest turn | Found with motion sensors | Found without | Median corner error with / without |
|---|---|---|---|
| about 80 °/s | 100 % | 100 % | 0.10 px / 0.27 px |
| about 160 °/s | 100 % | 20 % | 0.16 px / 0.78 px |
| about 260 °/s | 100 % | 10 % | 0.38 px / 0.84 px |

The simulated sensor drifts, is noisy, 2 ms late and 7 % off in its blur length. With ten markers at 160 °/s, many of them partly outside the frame, 86.5 % were seen (5.9 % without sensors), with errors up to 10 px.

Apart from that shaking, the synthetic camera has no blur, glare or lens distortion, so expect larger errors with a real one. That is not measured yet. The gain comes from a different tracking method, not from Swift being faster than OpenCV. Reproduce with:

```bash
swift run -c release baekar-eval markers --marker assets/image/yejin.jpg --frames 300 --out report
swift run -c release baekar-eval markers --marker assets/image/yejin.jpg --shake 12 --exposure 0.01 --noise 4 --out report   # add --no-motion to compare
```

Camera motion without a marker. The error is the distance between the estimated and the true camera position (RMSE), after fitting position, rotation and scale once for the whole path:

| | Path | Error with gyroscope | Without | Median time |
|---|---|---|---|---|
| Synthetic room, looking outwards | 8 m | 0.5 cm | 0.3 cm | 3.2 ms |
| Synthetic room, walking ahead | 10 m | 0.4 cm | 0.7 cm | 3.1 ms |
| One flat wall | 12 m | 0.5 cm | 0.5 cm | 3.1 ms |
| KITTI 2011_09_26 drive 1, a real car at 10 frames per second | 100 m | 15 cm | 13 cm | 4.2 ms |
| KITTI 2011_09_26 drive 35 | 58 m | 7 cm | 8 cm | 4.3 ms |
| KITTI 2011_09_28 drive 37 | 16 m | 10 cm | 12 cm | 4.1 ms |

The camera was never lost in these runs. New keyframes take longer: up to 12 ms in the room and 31 ms on KITTI's wider images. The KITTI drives are short, and fitting the scale hides part of the error, so do not compare these numbers with the KITTI leaderboard. A hand-held phone has not been measured yet.

```bash
swift run -c release baekar-eval odometry --path walk --noise 4 --out report   # or a recording: baekar-eval odometry DIR --out report
```

[`tools/kitti`](tools/kitti/kitti_to_baekar.py) says how to get the KITTI drives.

Real sizes from the accelerometer, in the same runs:

| | Known after | Error of the scale at the end | It expected | Path error in metres, scale not fitted |
|---|---|---|---|---|
| Room, looking outwards | 1.3 s | 1.0 % | ± 1.6 % | 1.1 cm |
| Room, walking ahead | 2.4 s | 1.0 % | ± 2.6 % | 1.4 cm |
| One flat wall | 1.3 s | 0.5 % | ± 1.2 % | 0.7 cm |
| KITTI drive 35 | 7.1 s | 0.5 % | ± 2.8 % | 10 cm |
| KITTI drives 1 and 37 | never | | | |

A car changes its speed slowly, so two of the three drives do not tell the scale within 5 %, and the estimator says so. The room's accelerometer is simulated: 100 readings a second with noise, a constant error, and 4 cm beside the camera.

Remembering places. The map is made in one visit and saved; the next visit starts from the saved bytes. Errors are distances between estimated and true camera positions (RMSE):

| First visit | Map error | Next visit | Found after | Error then |
|---|---|---|---|---|
| Room, looking outwards | 0.3 cm | The same way, 40 % darker | 1st frame | 0.4 cm |
| | | Another way, 20 % brighter | 3rd frame | 0.7 cm |
| Room, walking ahead | 0.4 cm | Another way | 7th frame | 1.6 cm |
| The same, without a gyroscope | 0.7 cm | The same way, 30 % darker | 1st frame | 3.1 cm, at most 10 cm |
| One flat wall | 0.3 cm | The same wall | 1st frame | 1.5 cm |
| | | Another way, which first looks elsewhere | 119th frame | 1.8 cm |

| KITTI 2011_09_30 drive 27, a round of 694 m | Error |
|---|---|
| Odometry alone | 19.4 m |
| Finished map, after recognizing the start | 2.0 m |

- The first 400 frames of KITTI's right camera, 54 cm beside the one that made the map, were all found in it, with an error of 2.4 m. Most of that is the error of the map itself.
- About 1400 frames of other places (three other drives, the street against the room's map, the room against the street's) were never mistaken for a known one.
- Time per frame: 4.6 ms median, 40 ms for the 95th percentile and at most 49 ms, because new keyframes are compared with the map. KITTI's larger images: 7.5, 99 and 144 ms.
- Size: 367 KB for the room, 1.6 MB for the 694 m of street.
- Room and light are simulated. Moved furniture, daylight against lamps, and a hand-held phone have not been tested.

```bash
swift run -c release baekar-eval memory --path orbit --noise 4 --return walk --brightness 1.2 --start 3 --out report
```

Hands, with `HandTracker`: on the one photo with a known answer, in four orientations, all five fingertips and the wrist are within 10 pixels of a hand 300 pixels high. The first picture takes about 60 ms and the next ones 20 to 26 ms, on 4 cores of a server. A phone, moving hands and dark skin tones have not been measured here; Google's [model card](https://storage.googleapis.com/mediapipe-assets/Model%20Card%20Hand%20Tracking%20(Lite_Full)%20with%20Fairness%20Oct%202021.pdf) has numbers for groups of people.

Learned features: XFeat (CVPR 2024), run by the same network code and with its descriptions reduced to 256 bits like ours, against the features the engine uses. Correct matches per pair of pictures, 7 pictures each; the KITTI row counts solved pairs:

| Change | Engine | XFeat |
|---|---|---|
| Seen at 60 degrees | 96 | 228 |
| 1/8 of the light, noise | 106 | 149 |
| 15 pixels of motion blur | 140 | 248 |
| Twice as near | 124 | 53 |
| Turned by 90 degrees | 414 | 0 |
| KITTI, 10 frames later | 8 of 22 | 8 of 22 |

More matches did not mean more places recognized. In `SpatialMemory`, XFeat did about as well as the engine's features in the room, was worse on KITTI (2.3 m against 2.0 m on return), and never recognized the map of one wall from another path, which the engine's features did in the first frame. It also takes about 60 ms per picture instead of 14. So the engine does not use it. The simulated room has only rectangles for texture, which may be unfair to a network trained on photos; a recording of a real room will decide again.

```bash
swift run -c release baekar-eval features --network xfeat.baekarnet photo1.jpg photo2.jpg
```

Language models with `SpatialTools`: 24 questions about the simulated room, half of them Korean, such as "레시피 어디 뒀지?" and "Move the plant half a metre to the right of the spare key". An answer counts when the user is told the right thing and the memory is right afterwards.

| Model | File | Right | Asking | Placing, moving | Peak memory | Median time |
|---|---|---|---|---|---|---|
| Google Gemma 4 E2B, 4 bits | 2.6 GB | 21 of 24 | 16 of 17 | 5 of 7 | 4.1 GB | 3.8 s |
| Google Gemma 4 E4B, 4 bits | 4.2 GB | 21 of 24 | 15 of 17 | 6 of 7 | 7.2 GB | 8.8 s |
| IBM Granite 4.0 Micro (3B), 4 bits | 1.9 GB | 20 of 24 | 16 of 17 | 4 of 7 | 4.8 GB | 16.2 s |
| IBM Granite 4.0 Nano (1B), 16 bits | 3.3 GB | 19 of 24 | 15 of 17 | 4 of 7 | 4.0 GB | 14.1 s |
| Google FunctionGemma (270M), 8 bits | 0.3 GB | 4 of 24 | 4 of 17 | 0 of 7 | 0.8 GB | 8.2 s |

- Time and memory are from llama.cpp on 4 cores of a server without a GPU. A phone has not been measured.
- With 24 questions, a difference of one or two says little. The tools' texts were tuned with Gemma 4 E2B, on other questions.
- FunctionGemma is made to be trained for one app, which was not done here, and llama.cpp could not read many of its calls.
- Licenses as written in the files: Granite is Apache-2.0, Gemma says "gemma". Check them before you ship a model.

```bash
llama-server -m model.gguf --jinja --port 8080
```

```bash
swift run -c release baekar-eval language --server http://127.0.0.1:8080 --out report
```

## Repository map

| Path | What it is |
|---|---|
| `Sources/BaekAR` | The public entry point, `BaekARSession` |
| `Sources/BaekARCore`, `BaekARVision`, `BaekARInteraction` | The engine: math, tracking and pose, pinch, drag and head pointer |
| `Sources/BaekARLanguage`, `BaekARFoundationModels` | The memory as tools for a language model; the same for Apple's model |
| `Sources/BaekARBindings`, `include/` | C and JNI interface |
| `Sources/BaekARRendering`, `BaekARApp` | Drawing and the demo |
| `Sources/BaekARImageIO`, `BaekARDataset`, `BaekAREvaluation`, `baekar-eval` | JPEG and PNG; recordings (own format, TUM RGB-D, EuRoC); benchmarks |
| `Sources/BaekARRecorder`, `BaekARCaptureUI`, `ios/App` | iPhone recorder: colour, LiDAR depth, IMU, ARKit pose |
| `tools/models` | Converters for model files |
| `android/` | Kotlin SDK and demo |

How it works: [high-level design](docs/architecture/high-level-design.md) and [low-level design](docs/architecture/low-level-design.md).

Working on this repository with a coding agent? [`AGENTS.md`](AGENTS.md) has the commands and rules.

## Progress log

The C++ engine has been removed; its last state is commit [`2fdd62a`](https://github.com/ShawnBaek/baekar.github.com/tree/2fdd62a), and the 2012 original is on the branch [`snapshot/2012-original`](https://github.com/ShawnBaek/baekar.github.com/tree/snapshot/2012-original). Its milestones (Foundation to F3) recorded a proof run on Linux (headless Xvfb, synthetic camera) with `scripts/record_proof.sh`. The preview is the first 10 seconds at full resolution; the full MP4 (every scenario, full quality) and the test/run summary are in the milestone folder under [`docs/progress/`](docs/progress/).

### M5 Learned vision, first part (2026-12-27)

- `NeuralNetwork` runs trained networks on the CPU in pure Swift, without a framework, on every platform. Models are separate files; `tools/models` converts them without running code from them.
- `HandTracker` in Swift, C and Kotlin: 21 joints of a hand with Google's MediaPipe Hands, now also on Linux and Android.
- The Android demo shows the hand and lets it move a square. It runs the hand model on its own thread, so the camera stays smooth.
- XFeat was measured against the engine's own features and not adopted: more matches, but not more places recognized.
- The arm64 library grew from 412 to 445 KB.
- Open: hands on a real phone, learned features in a real room, depth.

### M4 Language model (2026-12-27)

- `SpatialTools` in Swift, C and Kotlin: `describe`, `find`, `place` and `move` for a language model on the device, told as the user sees them. `BaekARFoundationModels` offers them to the model of iOS and macOS 26.
- `baekar-eval language` asks a local model questions with known answers. Best: Gemma 4 E2B and E4B, 21 of 24.
- What helped a small model most: names of the items in the system prompt, and "where the user looks" as a choice of its own. Longer instructions made it worse.
- Anchors have notes. Maps of version 1 can still be read.
- The arm64 library grew from 330 to 412 KB.
- Open: speed on a phone, Apple's model on a real device, speech.

### M3 Spatial memory (2026-12-27)

- `SpatialMemory` in Swift, C and Kotlin: saves a place, recognizes it from a single picture on return, and keeps anchors where people left them.
- Closing a loop spreads the drift over the whole path: 19.4 m of error became 2.0 m on a 694 m round through a real town.
- The index for recognition needs no trained vocabulary, so nothing has to be shipped with the library.
- Odometry no longer loses the camera in sharp turns: when few known points are left, it accepts rougher distances.
- The arm64 library grew from 248 to 330 KB.
- Open: a hand-held phone, places that change, and less work at keyframes.

### M2 Camera motion without a marker (2026-12-27)

- `VisualOdometry` in Swift, C and Kotlin: it follows corners, works out the start from two pictures, and keeps improving the last seven keyframes together with the points they see.
- First result on real recordings: 13 cm of error over 100 m of driving (KITTI), without losing the camera.
- A flat wall allows two explanations of the same two pictures. A third picture in between decides, so walls work without sensors too.
- The arm64 library grew from 150 to 248 KB.
- Second part: `ScaleEstimator` finds real sizes from the accelerometer. 0.5 % off on a real drive, and silent when the movement does not tell.
- Open: a hand-held phone.

### M1 Motion sensors (2026-12-27)

- The gyroscope tells the tracker where to look after a fast turn and how the picture is blurred, so the marker is compared with an equally blurred drawing of itself.
- Swings of up to about 160 °/s with 10 ms of blur: 100 % found instead of 20 %. Without shaking the results are unchanged.
- A covered marker keeps its place for up to 15 frames and is reported as predicted.
- `HeadPointer` and `--head`: look at content through AirPods, pinch, and it follows.
- Open: real phones and AirPods. All numbers come from the synthetic camera and a simulated gyroscope.

### S1 Swift engine (2026-12-27)

- The engine, the evaluation tools and the demo are Swift 6.4 without OpenCV or any other dependency.
- 10 markers: every marker found in every frame. The C++ outlines drifted by up to 49 px; the Swift ones stay within 0.9 px, because each frame is aligned with the marker image itself.
- The same accuracy on frames drawn by the C++ engine (0.05 px with one marker, 0.16 px with ten), so the numbers do not depend on the Swift renderer.
- The Android library is Embedded Swift: 133 KB instead of 6.8 MB.

### Foundation stages 2–7 (2026-09-29, PR #35)

<img src="docs/progress/foundation/preview.webp" width="640" alt="Foundation proof run">

- Ports-and-adapters layout; `EngineMain.cpp` split into tracker, pose, hand, renderer and scene adapters.
- 1, 3 and 10 simulated markers and a recorded-frame replay: markers found in 1209/1210, 769/773, 333/356 and 952/953 frames. All four runs quit cleanly.
- [Video](docs/progress/foundation/proof.mp4) · [results](docs/progress/foundation/results.txt)

### F1 cleanup: license and GPL removal (2026-09-30)

<img src="docs/progress/f1-cleanup/preview.webp" width="640" alt="F1 proof run">

- Apache-2.0 (`LICENSE`, `NOTICE`, `THIRD_PARTY.md`). The bundled GPL-3.0 BRISK/AGAST and `SungwookFeature.cpp` are out of the build and out of the binary. The three helpers the tracker used were rewritten; they give identical results on all 20 marker images.
- `viewlog.txt` is no longer appended every frame. OpenCV 5 policy: [ADR 0003](docs/architecture/adr/0003-opencv-5.md).
- The multi-marker test now waits for each frame instead of sleeping 12 ms, so it passes on slower machines. 8/8 tests pass.
- Observed: in the real-time 10-marker run on this slower machine, some outlines drift off their markers (for example `yejin.jpg`, `cola.jpg`, `hyojoo.jpg`) while frames are skipped. F1 did not change that tracker; F2 will measure it.
- [Video](docs/progress/f1-cleanup/proof.mp4) · [results](docs/progress/f1-cleanup/results.txt)

### F2 evaluation: datasets, ATE/RPE, benchmark reports (2026-09-30)

<img src="docs/progress/f2-evaluation/preview.webp" width="640" alt="F2 proof run">

- Frames now carry timestamp, depth, intrinsics, IMU and a reference pose. Readers for TUM RGB-D, EuRoC and the BaekAR format ([spec](docs/dataset-format.md)); `--record` writes the BaekAR format and `--replay` detects the layout. The proof's third scenario replays a recorded run: marker found in 690/691 frames.
- `baekar_eval` scores trackers against the synthetic camera, which knows where every marker and the camera are. Camera pose comes from PnP on the tracked corners, and Sim(3) alignment recovers the unknown marker size. With exact corners, the ATE is 5 µm.

  | Run (300 frames) | Found | Corner error, median | Delay | Camera path ATE (RMSE) |
  |---|---|---|---|---|
  | 1 marker, every frame | 100 % | 0.84 px | 29 ms | 0.13 m |
  | 1 marker, real time (30 fps) | 100 % | 2.1 px on screen, 0.84 px on its frame | 1 frame | 0.13 m |
  | 10 markers, every frame | 99.8 % | 4.0 px | 6 ms (p95 173 ms) | 1.32 m |
  | 10 markers, real time | 100 % | 6.2 px on screen, 4.0 px on its frame | 2.5 frames (max 12) | 0.33 m |

  <img src="docs/progress/f2-evaluation/reports/1-marker-every-frame/trajectory/trajectory.png" width="480" alt="Camera path from one marker">

- Findings:
  - One-marker poses jitter where planar PnP flips between two poses at near-frontal views.
  - Multi-marker outlines drift when frames are skipped. The ten-marker detector processes about one frame in three on this 4-core container, and its found rate in real time swung from 0.5 % to 100 % between runs with machine load. That is why the tests check real-time runs only for consistency.
  - The ten-marker camera path is poor because marker 0 is only about 100 px tall. The multi-marker tracker draws outlines only and does not drive the pose.
- TUM RGB-D / EuRoC runs are pending: this environment's network policy blocks their hosts. The readers are tested on generated fixtures in both layouts.
- 11/11 tests pass (GCC and Clang). [Video](docs/progress/f2-evaluation/proof.mp4) · [results](docs/progress/f2-evaluation/results.txt) · [reports](docs/progress/f2-evaluation/reports/)

### F3 capture and inference: iPhone app, Core ML / ONNX port (2026-10-01)

<img src="docs/progress/f3-capture-inference/preview.webp" width="640" alt="F3 proof run">

- **Inference port** (`IInferenceEngine`): Core ML on macOS/iOS and ONNX through OpenCV DNN everywhere else, with no new dependency. `baekar_eval model M` prints a model's inputs and outputs and times it.
  - On macOS CI, the Core ML and ONNX versions of the test model both give the expected outputs. On Linux, a Core ML model fails with a clear message.
  - Learned trackers (H, Y2018+) will plug in here.
- **iPhone capture app** (`ios/`): records ARKit colour (JPEG), LiDAR depth (16-bit PNG, mm), intrinsics, the ARKit camera pose (converted to OpenCV axes) and 200 Hz IMU into the BaekAR dataset format. Recordings show up in the Files app; copy a folder to a Mac and run `BaekAR --replay <folder>`.
- **What CI checks:**
  - The Swift dataset library builds and passes its tests on Linux and macOS.
  - The C++ engine reads the dataset those tests write ("5 frames, 5 with depth, 4 with pose, 50 IMU samples").
  - The app compiles for iOS devices without code signing.
- **Not yet done:** a recording on a real iPhone, which needs the owner's device. The proof video shows the engine scenarios, since the app cannot run here.
- 12/12 C++ tests, 10/10 Swift tests. [Video](docs/progress/f3-capture-inference/proof.mp4) · [results](docs/progress/f3-capture-inference/results.txt)

## Master's thesis

[Master Thesis — Sungwook Baek — BaekAR](Master_Thesis_Yonsei_University_Computer_Science_Sungwook_Baek_BaekAR.pdf)

## License

BaekAR is licensed under [Apache-2.0](LICENSE). Third-party code, data and models keep their own licenses; they are listed in [THIRD_PARTY.md](THIRD_PARTY.md). Only permissive dependencies go into what BaekAR builds (see the license policy in [docs/roadmap.md](docs/roadmap.md#license-policy)).

