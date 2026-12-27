// swift-tools-version:6.4
// BaekAR in Swift. No C or C++ and no third-party dependencies.
//
// Everything builds and tests on macOS and Linux, except the ARKit code in
// BaekARRecorder and BaekARCaptureUI and the window in BaekARApp/macOS, which
// compile to nothing elsewhere. scripts/build_native.sh builds the engine for
// Android.
import PackageDescription

let package = Package(
    name: "BaekAR",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        // The SDK for Swift apps: `import BaekAR`. Does not use Foundation.
        .library(name: "BaekAR", targets: ["BaekAR"]),
        .library(name: "BaekARRendering", targets: ["BaekARRendering"]),
        // The engine behind a C and JNI interface, for Android and other languages.
        .library(name: "BaekARNative", type: .dynamic, targets: ["BaekARBindings"]),
        .library(name: "BaekARImageIO", targets: ["BaekARImageIO"]),
        .library(name: "BaekARDataset", targets: ["BaekARDataset"]),
        .library(name: "BaekARRecorder", targets: ["BaekARRecorder"]),
        .library(name: "BaekARCaptureUI", targets: ["BaekARCaptureUI"]),
        .executable(name: "BaekARApp", targets: ["BaekARApp"]),
        .executable(name: "baekar-eval", targets: ["baekar-eval"]),
    ],
    targets: [
        // Value types and math. Depends on nothing.
        .target(name: "BaekARCore"),
        // PNG and JPEG without a platform image library.
        .target(name: "BaekARImageIO", dependencies: ["BaekARCore"]),
        // Features, homography, optical flow, marker tracking, planar pose.
        .target(name: "BaekARVision", dependencies: ["BaekARCore"]),
        // Pinch gesture, picking and dragging.
        .target(name: "BaekARInteraction", dependencies: ["BaekARCore"]),
        // The public entry point: BaekARSession.
        .target(name: "BaekAR", dependencies: ["BaekARCore", "BaekARVision", "BaekARInteraction"]),
        // What to draw, and a renderer that needs no GPU.
        .target(name: "BaekARRendering", dependencies: ["BaekAR"]),
        // C functions and the JNI entry points of android/.
        .target(name: "BaekARBindings", dependencies: ["BaekARCore", "BaekARVision"]),
        .target(name: "BaekARDataset", dependencies: ["BaekARCore", "BaekARImageIO"]),
        .target(name: "BaekAREvaluation", dependencies: ["BaekARCore", "BaekARVision", "BaekARImageIO"]),
        .executableTarget(name: "baekar-eval", dependencies: ["BaekAREvaluation", "BaekARDataset"]),
        // The demo: a window on macOS, headless on Linux.
        .executableTarget(name: "BaekARApp", dependencies: ["BaekAR", "BaekARRendering", "BaekARDataset", "BaekAREvaluation"]),
        // iPhone capture app (ARKit).
        .target(name: "BaekARRecorder", dependencies: ["BaekARDataset"]),
        .target(name: "BaekARCaptureUI", dependencies: ["BaekARRecorder"]),

        .testTarget(name: "BaekARCoreTests", dependencies: ["BaekARCore", "BaekARImageIO", "BaekARInteraction"],
                    path: "tests/swift/BaekARCoreTests"),
        .testTarget(name: "BaekARVisionTests", dependencies: ["BaekARVision", "BaekAREvaluation", "BaekARImageIO"],
                    path: "tests/swift/BaekARVisionTests"),
        .testTarget(name: "BaekARSessionTests", dependencies: ["BaekAR", "BaekARRendering", "BaekAREvaluation", "BaekARImageIO"],
                    path: "tests/swift/BaekARSessionTests"),
        .testTarget(name: "BaekARBindingsTests", dependencies: ["BaekARBindings", "BaekAREvaluation", "BaekARImageIO"],
                    path: "tests/swift/BaekARBindingsTests"),
        .testTarget(name: "BaekAREvaluationTests", dependencies: ["BaekAREvaluation"],
                    path: "tests/swift/BaekAREvaluationTests"),
        .testTarget(name: "BaekARDatasetTests", dependencies: ["BaekARDataset", "BaekARImageIO"],
                    path: "tests/swift/BaekARDatasetTests"),
        .testTarget(name: "BaekARAppTests", dependencies: ["BaekARApp", "BaekARImageIO"],
                    path: "tests/swift/BaekARAppTests"),
    ]
)
