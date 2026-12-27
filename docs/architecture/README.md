# BaekAR architecture

```text
BaekARApp, android/, your app
        |
BaekAR (BaekARSession)        BaekARBindings (C, JNI)
        |        \                 |
BaekARInteraction  \               |
        |        BaekARVision <----+
        |            |
        +------> BaekARCore

BaekARImageIO, BaekARDataset, BaekAREvaluation, BaekARRendering: around the engine, never inside it
```

- **BaekARCore**: images, vectors, poses, hand joints. Value types only.
- **BaekARVision**: `MarkerTracker` finds markers (corners, descriptors, RANSAC), follows them (optical flow) and aligns every frame with the marker image. `PlanarPose` turns four corners into a pose.
- **BaekARInteraction**: pinch with hysteresis, picking and dragging planes.
- **BaekARSession**: one call per frame with image, camera, hand and press; it returns everything found in that same frame.

Rules:

1. An outline, a pose and the image drawn under them belong to the same frame.
2. The engine does not know where images come from. Cameras, hand detectors and windows live in the app.
3. Everything drawn goes through `Overlay.swift`, so Linux checks what the Mac shows.
4. Core, Vision and Bindings also compile as Embedded Swift.

Decisions: [ADR 0004](adr/0004-swift-engine.md) describes the current engine. ADRs 0001 to 0003 are history.
