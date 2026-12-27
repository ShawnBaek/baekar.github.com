// swift-tools-version:6.4
// BaekAR in Swift. No C or C++ and no third-party dependencies.
//
// Everything except BaekARMac, BaekARApp, BaekARRecorder and BaekARCaptureUI
// is plain Swift + Foundation and builds and tests on Linux.
import PackageDescription

let package = Package(
    name: "BaekAR",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "BaekAREngine", targets: ["BaekARCore", "BaekARImageIO", "BaekARVision", "BaekARInteraction"]),
        .library(name: "BaekARDataset", targets: ["BaekARDataset"]),
        .library(name: "BaekARRecorder", targets: ["BaekARRecorder"]),
        .library(name: "BaekARCaptureUI", targets: ["BaekARCaptureUI"]),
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
        .target(name: "BaekARDataset", dependencies: ["BaekARCore", "BaekARImageIO"]),
        .target(name: "BaekAREvaluation", dependencies: ["BaekARCore", "BaekARVision", "BaekARImageIO"]),
        .executableTarget(name: "baekar-eval", dependencies: ["BaekAREvaluation", "BaekARDataset"]),
        // iPhone capture app (ARKit).
        .target(name: "BaekARRecorder", dependencies: ["BaekARDataset"]),
        .target(name: "BaekARCaptureUI", dependencies: ["BaekARRecorder"]),

        .testTarget(name: "BaekARCoreTests", dependencies: ["BaekARCore", "BaekARImageIO", "BaekARInteraction"],
                    path: "tests/swift/BaekARCoreTests"),
        .testTarget(name: "BaekARVisionTests", dependencies: ["BaekARVision", "BaekAREvaluation", "BaekARImageIO"],
                    path: "tests/swift/BaekARVisionTests"),
        .testTarget(name: "BaekAREvaluationTests", dependencies: ["BaekAREvaluation"],
                    path: "tests/swift/BaekAREvaluationTests"),
        .testTarget(name: "BaekARDatasetTests", dependencies: ["BaekARDataset", "BaekARImageIO"],
                    path: "tests/swift/BaekARDatasetTests"),
    ]
)
