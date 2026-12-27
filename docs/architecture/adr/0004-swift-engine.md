# ADR 0004: the engine is written in Swift

Status: accepted, 2026-12-27

## Context

The owner wants the project entirely in Swift, on macOS, iOS, Linux and Android, offline, small and easy to adopt. The C++ engine depends on OpenCV, GLFW, legacy OpenGL and 2012 code with unclear licenses.

## Decision

- One Swift package at the repository root, Swift 6.4, Swift 6 language mode, no third-party dependency.
- The methods are written from papers: FAST corners, steered binary descriptors, RANSAC, pyramidal Lucas-Kanade. Every frame is aligned with the marker image, so errors do not accumulate.
- The engine modules do not use Foundation and also compile as Embedded Swift. That needs no Swift runtime, and shrinks the Android library from 6.8 MB to 133 KB.
- Android uses the toolchain's bare-metal aarch64 standard library, linked with the NDK. It has the same calling convention. `-ffixed-x18` keeps the register that Android reserves free.
- JNI calls go through the function table that the JNI specification fixes, so no C header is needed and the code is tested on every platform.
- The demo has one drawing list and two renderers, Metal and software. Linux checks what the Mac shows.

## Consequences

- Embedded Swift and `@_extern(c)` are experimental features. A compiler update can break the native build; CI covers it, and the regular build does not depend on them.
- No OpenCV: every image operation we need is ours to write and to test.
- The C++ engine was removed on 2026-12-27 with the owner's approval, before a check with a real Mac camera. Commit `2fdd62a` has its last state.
- ADRs 0001 to 0003 describe that engine and are superseded.
