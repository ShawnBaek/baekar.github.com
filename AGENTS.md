# Guide for coding agents

BaekAR is an offline AR engine in Swift 6.4: marker images in, 3D poses out. It also follows the camera without a marker and remembers places. `README.md` has the API, the coordinate conventions and the repository map.

## Commands

```sh
swift build -c release
swift test -c release -Xswiftc -enable-testing --parallel     # all tests, macOS and Linux
swift test -c release -Xswiftc -enable-testing --filter BaekARVisionTests
swift run -c release BaekARApp --headless --simulate --frames 60 --screenshot demo.png   # look at demo.png
swift run -c release baekar-eval markers --marker assets/marker/baekar.png --out report  # accuracy and speed
swift run -c release baekar-eval markers --marker assets/image/yejin.jpg --shake 12 --exposure 0.01 --out report   # fast turns; --no-motion ignores the sensors
swift run -c release baekar-eval odometry --path walk --noise 4 --out report   # camera motion without a marker; also orbit, wall, --no-motion or a recording
swift run -c release baekar-eval memory --path orbit --noise 4 --return walk --out report   # learn a place, save it, come back
swift run -c release baekar-eval language --server http://127.0.0.1:8080 --practice --out report   # a local model with the tools; needs a running llama-server --jinja
scripts/build_native.sh linux out && clang -Iinclude tests/native/smoke.c -o smoke -Lout -lBaekARNative -lm -Wl,-rpath,$PWD/out && ./smoke
scripts/make_app.sh          # macOS: dist/BaekAR.app
scripts/build_android.sh     # AAR and demo; needs the Android SDK, the NDK and Gradle
```

Test in release mode; debug builds of the tracker are many times slower.

## Rules

- No third-party dependency in anything the package builds.
- `BaekARCore`, `BaekARVision`, `BaekARLanguage` and `BaekARBindings` must also compile as Embedded Swift: no Foundation, no key paths, no `any` or `as?`. `scripts/build_native.sh linux out` checks it.
- Apple frameworks only inside `#if os(macOS)`, or `#if canImport(ARKit) && os(iOS)`. The package must build on Linux.
- Swift 6 language mode. Use value types and `Sendable`; explain every `@unchecked Sendable`.
- Everything runs offline. Do not add network access.
- Error messages say what went wrong and what to do instead.
- A change to tracking needs a `baekar-eval markers` run before and after, with one marker and with the ten in `MarkerTrackerTests.ten`. Do not loosen a test limit to make it pass.
- A change to odometry needs `baekar-eval odometry` before and after, on all three paths with and without `--no-motion`, and on a real recording if you have one (`tools/kitti`).
- A change to spatial memory needs `baekar-eval memory --return` before and after. A place must never be mistaken for another; test with a map of somewhere else (`--save`, `--map`).
- The texts in `SpatialTools` are read by small models: every word counts. Measure a change with `baekar-eval language --practice`; never fit them to the `exam` questions.
- The map format has a version. Change it when old files can no longer be read.
- `include/baekar.h`, `Sources/BaekARBindings` and `android/sdk` describe the same interface. Change them together.
- Motion is world_from_camera in OpenCV camera axes. Convert phone sensor readings with `Mat3.backCameraFromDevice`.
- Convert ARKit poses with `Pose.fromARKit`. ARKit's y and z point the other way.
- Keep Korean comments.
- Name a type after its one job, in standard terms (detector, tracker, estimator, renderer). When a component or its job changes, update `docs/architecture/`.

## Where to change what

| Task | Start in |
|---|---|
| Public API | `Sources/BaekAR/BaekARSession.swift` |
| Detection, tracking | `Sources/BaekARVision/MarkerTracker.swift`, `MarkerDetector.swift`, `Features.swift`, `OpticalFlow.swift` |
| Camera motion without a marker | `Sources/BaekARVision/VisualOdometry.swift`, `RelativePoseEstimator.swift`, `BundleAdjuster.swift` |
| Remembering places | `Sources/BaekARVision/SpatialMemory.swift`, `SpatialMap.swift`, `PlaceRecognizer.swift`, `PoseGraph.swift` |
| Tools for a language model | `Sources/BaekARLanguage/SpatialTools.swift`, `Sources/BaekARFoundationModels` |
| Real sizes from the accelerometer | `Sources/BaekARVision/ScaleEstimator.swift` |
| Motion sensors | `Sources/BaekARCore/Motion.swift`, `Sources/BaekARInteraction/HeadPointer.swift`, `android/sdk/.../MotionTracker.kt` |
| Pose | `Sources/BaekARVision/PlanarPoseEstimator.swift` |
| What is drawn | `Sources/BaekARRendering/Overlay.swift` (both renderers use it) |
| Mac window, camera, hand, window capture | `Sources/BaekARApp/macOS` |
| Android | `Sources/BaekARBindings/JNI.swift`, `android/` |
| Recordings (BaekAR, TUM RGB-D, EuRoC, images) | `Sources/BaekARDataset` |
| Plans | `docs/roadmap.md` |
