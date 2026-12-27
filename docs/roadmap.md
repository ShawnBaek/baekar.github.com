# BaekAR roadmap

**Goal:** an AR engine of our own, in Swift, that remembers places and can be used by a language model, all on the device and offline.

Two lines of work lead there:

1. **Spatial memory.** Map a place once, recognize it on return and find the content that was left there. No server and no account.
2. **Real windows in space, moved by hand.** The 2012 thesis idea, with today's hand tracking.

A language model on the device then reads this memory. It can answer "where did I leave the recipe?" or place content on request.

## What every milestone must meet

- Works without a network, in real time on a phone. Larger research models qualify only if they can be compressed to that.
- The report has accuracy, time per frame, memory, energy and heat over ten minutes, and size on disk. Phone numbers come from a phone.
- Engine library for arm64 (Embedded Swift): **at most 1 MB** with mapping, 412 KB today. Models are separate downloads, never part of the SDK.
- Same Swift core on iOS, macOS, Linux and Android, with a short API and errors that say what to do.
- `baekar-eval` compares it with the previous version on the same data.

## Milestones

| | Scope | Status |
|---|---|---|
| **S1 Swift engine** | Marker tracking, planar pose, pinch and drag, datasets, evaluation. No OpenCV, no Foundation in the engine. | Done |
| **S2 Platforms** | One demo for macOS and Linux; C, JNI and Kotlin interface; Embedded Swift library for Android | Code done. Open: a check on a real Mac, iPhone and Android phone |
| **S3 Retire C++** | `src/`, `apps/`, `legacy/`, CMake and OpenCV are gone. Last state: commit `2fdd62a`; 2012 original: branch `snapshot/2012-original`. Core ML models return with M5. | Done |
| **M1 Motion** | The phone's gyroscope predicts where markers move and how they blur, and bridges short occlusion (`OrientationHistory`, `CameraMotion`). AirPods (`CMHeadphoneMotionManager`) give the head's direction for choosing content by looking (`HeadPointer`). | Code done. Open: a check on a real phone and with AirPods; spatial sound |
| **M2 Odometry** | Camera motion without a marker, from features and IMU (Y2013 to Y2017 below) | `VisualOdometry` with keyframes, bundle adjustment and gyroscope, and `ScaleEstimator` for metres from the accelerometer, are done and measured on KITTI. Open: turning on the spot, a hand-held phone, TUM RGB-D and EuRoC (their servers are blocked here) |
| **M3 Spatial memory** | Keyframe map stored as a point cloud with descriptors, relocalization, loop closure, anchors that persist | `SpatialMemory` is done and measured on a KITTI loop. Open: a hand-held phone, places that change, refining the whole map, keyframe work off the frame's thread |
| **M4 Language model** | The memory as text and as tools a model can call (`find`, `place`, `move`, `describe`) | `SpatialTools` is done and measured with five models on a server's CPU (README). Open: speed, energy and heat on a phone; Apple's model on a real device; speech |
| **M5 Learned vision** | Learned features and matching where they beat S1 on the phone; depth; hand tracking on Android and Linux | `NeuralNetwork` and `HandTracker` are done. XFeat was measured and not adopted: it recognized no more places than S1 (README). Open: hands on a real phone, XFeat again in a real room, depth |
| **M6 Splats** | 3D Gaussian Splatting: show a remembered place, trained or predicted on the phone | |

### M1: what AirPods can and cannot do

They report rotation and acceleration, not position, and their heading drifts over time. The camera pose has to correct them. Apple offers this only to apps on its own systems, so Android uses the phone's IMU.

### M4: choosing model and runtime

The engine does not link a runtime. It provides the tools; the app brings the model. To compare on the phone, on speed, memory, tool-calling accuracy, and license:

| Platform | Candidates |
|---|---|
| iOS, macOS | Apple Foundation Models framework (part of the system, adds nothing to the app), MLX Swift, llama.cpp |
| Android | Gemini Nano through the system, LiteRT-LM, llama.cpp |

First choice after the comparison of 2026-12-27: **Gemma 4 E2B**, as good as E4B with less memory and time. **Granite 4.0** (Apache-2.0) is close behind. The owner wants models from US companies.

Each model's license is checked before use. Tests use recorded maps with questions whose answers are known.

## License policy

**Accepted (2026-09-30): Apache-2.0 for the project, permissive dependencies only.** See `LICENSE`, `NOTICE` and `THIRD_PARTY.md`.

The owner wants BaekAR to stay open source, and may also use it in their own app later. A GPL-3.0 project would require that app's source to be released under the GPL too. Non-commercial research licenses would rule out app use entirely. Apache-2.0 keeps the project open source and allows use in closed or commercial apps. It also includes a patent grant.

What this means for the work:

- No GPL code: the bundled BRISK/AGAST left with the C++ engine.
- GPL-3.0 SLAM systems (LSD-SLAM, ORB-SLAM2/3, DSO, VINS-Mono, OpenVINS) are not wrapped. The yearly PR implements the method from its paper and may use permissive libraries (Ceres, Basalt, Open3D) as references.
- Non-commercial models (SuperPoint/SuperGlue weights, the original Inria 3DGS, DUSt3R/MASt3R, NVIDIA instant-ngp) are not shipped. Each yearly PR picks a permissive alternative, or writes its own implementation.
- 2012 code with unknown or non-commercial terms (HandyAR, `BaekARCamera`) left with the C++ engine.
- Every PR that adds a dependency or model records its license in `THIRD_PARTY.md`. Licenses are checked again when the PR is written; the names below are candidates, not approvals.

## Research to catch up with, 2013 to 2027

One focused report per year: research notes, one implementation, and a comparison with the previous year on the same data. Selection favours the most cited work of CVPR, ICCV and ECCV, with ICRA, RSS and T-RO for SLAM, ISMAR, IEEE VR and TVCG for AR, and SIGGRAPH for rendering. Work from 2026 on is too young for citation counts, so venue, awards, released code and license decide.

| Year | Focus | Reference | Goes into |
|---|---|---|---|
| 2013 | Semi-dense visual odometry | Engel et al. | M2 |
| 2014 | Direct SLAM, keyframe maps | LSD-SLAM, SVO | M2 |
| 2015 | Feature SLAM, relocalization | ORB-SLAM | M3 |
| 2016 | RGB-D and direct sparse methods | ORB-SLAM2, DSO | M3 |
| 2017 | Visual-inertial tracking, world anchors | VINS-Mono | M1, M2 |
| 2018 | Learned local features | SuperPoint; XFeat as the permissive, light option | M5 |
| 2019 | Occlusion and scene understanding | LiDAR depth, person segmentation | M5 |
| 2020 | Learned matching, hands | SuperGlue, MediaPipe Hands | M5 |
| 2021 | Detector-free matching, learned SLAM | LoFTR, DROID-SLAM | M5 |
| 2022 | Neural implicit maps | iMAP, NICE-SLAM | research notes only |
| 2023 | Gaussian Splatting, faster matching | 3DGS, LightGlue | M5, M6 |
| 2024 | Learned dense reconstruction | DUSt3R, MASt3R, Gaussian Splatting SLAM | M6 |
| 2025 | 3D foundation models | VGGT, MASt3R-SLAM | compared, not trained |
| 2026 | Streaming reconstruction, splats on the phone | see below | M3, M6 |
| 2027 | On-device spatial memory with a language model | decided after CVPR 2027 (June) | M4 |

**Candidates for 2026, not verified yet.** These come from search results; the papers, their code and licenses still have to be read.

- [PocketGS](https://arxiv.org/pdf/2601.17354): trains Gaussian splats on a phone
- [PocketSplat](https://arxiv.org/pdf/2610.03192): predicts splats on an iPhone
- [VGGT-SLAM 2.0](https://arxiv.org/pdf/2601.19887): SLAM on a 3D foundation model
- [CVPR 2026 awards](https://cvpr.thecvf.com/virtual/2026/awards_detail) and [ISMAR 2026 awards](https://www.ieeeismar.net/2026/awards/) for the rest of the field

## Earlier work on the C++ engine

History. The code is in commit `2fdd62a`.

| PR | Scope | Verified by |
|---|---|---|
| **F1 cleanup** (done) | `LICENSE` (Apache-2.0), `NOTICE`, `THIRD_PARTY.md`. The bundled BRISK/AGAST and `SungwookFeature.cpp` leave the build. `CCamera` stops appending to `viewlog.txt`. OpenCV 5: [ADR 0003](architecture/adr/0003-opencv-5.md). The multi-marker test waits per frame instead of sleeping, so it passes on slow machines. | Linux + macOS CI |
| **F2 evaluation** (done; public-dataset runs wait for network access) | A sensor bundle on the frame-source port: RGB, depth, IMU, intrinsics and a reference pose. TUM RGB-D, EuRoC and BaekAR dataset readers ([format](dataset-format.md)); `--record` writes the BaekAR format. `baekar_eval`: marker benchmark (corner error, latency, lag, camera path), ATE/RPE with Sim(3)/SE(3) alignment, dataset summary, Markdown + PNG reports. | Generated fixtures and the synthetic camera on Linux CI. TUM/EuRoC hosts are blocked by this environment's network policy. |
| **F3 capture + Core ML** (done; first device recording needs the owner's iPhone) | iPhone capture app (`ios/App`, Swift, ARKit). It records RGB (JPEG), LiDAR depth, 200 Hz IMU, intrinsics and the ARKit pose into a BaekAR dataset folder that `--replay` plays back. `IInferenceEngine`: Core ML on macOS/iOS, ONNX through OpenCV DNN everywhere else (no new dependency; ONNX Runtime can be added behind the same port if a model needs operators OpenCV lacks). | Swift dataset writer tested on Linux and macOS CI and read back by the C++ engine; unsigned iOS device build in CI; Core ML and ONNX give the same results on macOS CI |

## Hand tracking (pulled forward)

HandyAR's skin-color method finds no hand pose even on a clear, spread-hand photo (0 of 300 frames). Skin-color segmentation is an abandoned approach, while learned hand tracking keeps improving:

- MediaPipe Hands and the Apple Vision hand-pose API (2019–2020)
- hands as the primary input on Meta Quest and Apple Vision Pro
- single-image 3D hand mesh recovery (2024 onward)

| PR | Scope | Verified by |
|---|---|---|
| **H hand** (Apple Vision done; MediaPipe in a follow-up PR) | `LandmarkHandTracker` turns 21 hand joints from an `IHandLandmarkDetector` into the pinch gesture: pinch to pick, hold to drag, with the index fingertip as the pointer. Apple Vision hand pose is the macOS detector and the default (`--hand auto`); `--hand handyar` keeps the 2012 baseline. `InteractionController` is unchanged. Follow-up: MediaPipe Hands (Apache-2.0) through the F3 inference port on Linux. | Thesis hand photo: Vision finds the hand in 100 of 100 frames (21 of 21 joints, 17 ms mean), HandyAR in 0. Pinch hysteresis unit tests. Still to do: recorded hand sessions and pick-and-drag on the window plane with a live camera. |

## Working rules

- A PR is opened only when the owner asks.
- CI runs on Linux, macOS and an Android emulator. Phones, cameras and public dataset downloads need the owner.
- A test limit is not loosened to make a change pass.
