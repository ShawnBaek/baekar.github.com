// baekar-eval: headless evaluation of the Swift engine.

import BaekARCore
import BaekARDataset
import BaekAREvaluation
import BaekARImageIO
import BaekARVision
import Foundation

let usage = """
Usage:
  baekar-eval markers --marker IMAGE [--marker IMAGE ...] [--frames N] [--noise SIGMA]
              [--shake DEGREES [--exposure SECONDS] [--no-motion]] --out DIR
  baekar-eval odometry [DIR | --path orbit|walk|wall] [--frames N] [--noise SIGMA] [--no-motion] --out DIR
  baekar-eval memory [DIR | --path orbit|walk|wall] [--map FILE] [--save FILE] [--frames N] [--noise SIGMA]
              [--return DIR|PATH [--brightness FACTOR] [--start SECONDS]] [--no-motion] --out DIR
  baekar-eval features [--network FILE] [--recording DIR] [IMAGE ...]
  baekar-eval hand --network FILE --out DIR IMAGE [IMAGE ...]
  baekar-eval language --server http://127.0.0.1:PORT [--practice] --out DIR
  baekar-eval trajectory --estimate FILE --reference FILE [--sim3] [--max-diff SECONDS] [--delta N] --out DIR
  baekar-eval dataset DIR [--marker IMAGE ...]

"""

struct UsageError: Error, CustomStringConvertible { var description: String }

/// Splits arguments into options with values, flags and the rest.
struct Arguments {
    var values: [String: [String]] = [:]
    var flags: Set<String> = []
    var rest: [String] = []

    init(_ arguments: [String], options: Set<String>, flags known: Set<String> = []) throws {
        var i = arguments.startIndex
        while i < arguments.endIndex {
            let a = arguments[i]
            if known.contains(a) {
                flags.insert(a)
            } else if options.contains(a) {
                i += 1
                guard i < arguments.endIndex else { throw UsageError(description: "\(a) needs a value") }
                values[a, default: []].append(arguments[i])
            } else if a.hasPrefix("--") {
                throw UsageError(description: "unknown option \(a)")
            } else {
                rest.append(a)
            }
            i += 1
        }
    }

    func one(_ name: String) throws -> String {
        guard let v = values[name]?.last else { throw UsageError(description: "\(name) is required") }
        return v
    }

    func number<T: LosslessStringConvertible & Comparable>(_ name: String, _ fallback: T, atLeast low: T) throws -> T {
        guard let text = values[name]?.last else { return fallback }
        guard let v = T(text), v >= low else { throw UsageError(description: "\(name) \(text): expected a number of at least \(low)") }
        return v
    }
}

func loadMarkers(_ paths: [String]) throws -> [(name: String, image: RGBImage)] {
    try paths.map { path in
        do {
            return (URL(fileURLWithPath: path).lastPathComponent, try ImageFile.load(path))
        } catch let error as ImageDecodingError {
            throw UsageError(description: "\(path): \(error)")
        }
    }
}

func runMarkers(_ arguments: [String]) throws {
    let a = try Arguments(arguments, options: ["--marker", "--frames", "--noise", "--shake", "--exposure", "--out"], flags: ["--no-motion"])
    let markers = try loadMarkers(a.values["--marker"] ?? [])
    guard !markers.isEmpty else { throw UsageError(description: "--marker is required") }
    let out = URL(fileURLWithPath: try a.one("--out"), isDirectory: true)
    let source = SyntheticFrameSource(markers: markers.map(\.image), noise: try a.number("--noise", 0.0, atLeast: 0),
                                      shake: try a.number("--shake", 0.0, atLeast: 0),
                                      exposure: try a.number("--exposure", 0.0, atLeast: 0))
    let tracker = try MarkerTracker(markers: markers.map { .init(name: $0.name, image: $0.image.gray) })
    let result = try MarkerBenchmark.run(source: source, tracker: tracker,
                                         markers: markers.map { ($0.name, $0.image.width, $0.image.height) },
                                         options: .init(frames: try a.number("--frames", 300, atLeast: 1),
                                                           usesMotion: !a.flags.contains("--no-motion")))
    try Report.write(result, title: "\(markers.count)-marker benchmark", to: out)
    let path = TrajectoryComparison(estimate: result.estimate, reference: result.reference, withScale: true)
    try Report.write(path, reference: result.reference, withScale: true, title: "Camera path from \(markers[0].name)",
                     to: out.appendingPathComponent("trajectory", isDirectory: true))
    print("found \(String(format: "%.1f", 100 * result.foundRate)) %")
    if result.seenRate < result.foundRate {
        print("seen \(String(format: "%.1f", 100 * result.seenRate)) %, the rest placed by motion sensors: \(result.predictedError.description(unit: "px"))")
    }
    print("outline error: \(result.cornerError.description(unit: "px"))")
    print("time per frame: \(ErrorStats(result.latency).description(unit: "ms"))")
    print("camera path ATE: \(path.ate.description(unit: "m"))")
    print("report: \(out.path)/report.md")
}

/// Follows the camera through a recording, or through the synthetic room.
func runOdometry(_ arguments: [String]) throws {
    let a = try Arguments(arguments, options: ["--path", "--frames", "--noise", "--out"], flags: ["--no-motion"])
    let source: any FrameSource
    if let directory = a.rest.first {
        source = try DatasetReader(directory: URL(fileURLWithPath: directory, isDirectory: true))
    } else {
        let name = a.values["--path"]?.last ?? "orbit"
        guard let path = SyntheticRoomSource.Path(rawValue: name) else {
            throw UsageError(description: "--path \(name): expected \(SyntheticRoomSource.Path.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        source = SyntheticRoomSource(path: path, noise: try a.number("--noise", 0.0, atLeast: 0))
    }
    let out = URL(fileURLWithPath: try a.one("--out"), isDirectory: true)
    let limit = try a.number("--frames", a.rest.isEmpty ? 720 : Int.max, atLeast: 1)
    let b = try OdometryBenchmark.run(source: source, frames: limit, usesMotion: !a.flags.contains("--no-motion"))
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try TUMTrajectory.format(b.estimate).write(to: out.appendingPathComponent("estimate.txt"), atomically: true, encoding: .utf8)
    print("\(b.frames) frames, started after \(b.startFrames), lost \(b.losses) times, then tracked in \(String(format: "%.1f", 100 * b.trackedRate)) %")
    print("time per frame: \(ErrorStats(b.latency).description(unit: "ms"))")
    let c = b.comparison
    if c.matchedPoses >= 3 {
        try Report.write(c, reference: b.reference, withScale: true, title: "Odometry: \(source.name)", to: out)
        print("path \(String(format: "%.2f", b.length)) m, ATE: \(c.ate.description(unit: "m")), \(String(format: "%.2f", 100 * c.ate.rmse / max(1e-9, b.length))) % of the path")
        if let m = b.metricComparison, let first = b.scales.first, let last = b.scales.last, let start = b.estimate.first {
            func error(_ s: ScaleEstimator.Estimate) -> String {
                String(format: "%+.1f %% (expected ± %.1f)", 100 * (s.metresPerUnit / c.alignment.scale - 1), 100 * s.uncertainty)
            }
            print("scale: known \(String(format: "%.1f", first.timestamp - start.timestamp)) s after the start, in \(b.scales.count) of \(b.estimate.count) frames, error at first \(error(first.estimate)), at the end \(error(last.estimate))")
            print("in metres, ATE: \(m.ate.description(unit: "m"))")
        } else {
            print("scale: not known")
        }
        print("RPE over 30 frames: \(c.rpeTranslation.description(unit: "m")); \(c.rpeRotation.description(unit: "deg"))")
    }
}

func runMemory(_ arguments: [String]) throws {
    let a = try Arguments(arguments, options: ["--path", "--map", "--save", "--frames", "--noise", "--return", "--brightness", "--start", "--out"], flags: ["--no-motion"])
    let noise = try a.number("--noise", 0.0, atLeast: 0)
    let source: any FrameSource
    if let directory = a.rest.first {
        source = try DatasetReader(directory: URL(fileURLWithPath: directory, isDirectory: true))
    } else {
        let name = a.values["--path"]?.last ?? "orbit"
        guard let path = SyntheticRoomSource.Path(rawValue: name) else {
            throw UsageError(description: "--path \(name): expected \(SyntheticRoomSource.Path.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        source = SyntheticRoomSource(path: path, noise: noise)
    }
    let out = URL(fileURLWithPath: try a.one("--out"), isDirectory: true)
    let limit = try a.number("--frames", a.rest.isEmpty ? 720 : Int.max, atLeast: 1)
    let map = try a.values["--map"]?.last.map { try SpatialMap(encoded: [UInt8](Data(contentsOf: URL(fileURLWithPath: $0)))) }
    let memory = SpatialMemory(map: map ?? SpatialMap())
    let b = try MemoryBenchmark.run(source: source, memory: memory, frames: limit, usesMotion: !a.flags.contains("--no-motion"))
    func f(_ x: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", x) }
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try TUMTrajectory.format(b.live).write(to: out.appendingPathComponent("live.txt"), atomically: true, encoding: .utf8)
    try TUMTrajectory.format(b.learned).write(to: out.appendingPathComponent("learned.txt"), atomically: true, encoding: .utf8)
    print("\(b.frames) frames, place known in \(b.trackedFrames), first after \(b.framesToFirstPose); recognized \(b.recognitions) times, map corrected \(b.corrections) times")
    print("time per frame: \(ErrorStats(b.latency).description(unit: "ms"))")
    let bytes = memory.map.encoded()
    print("map: \(memory.map.cameraPoses.count) keyframes, \(memory.map.points.count) points, \(bytes.count / 1024) KB")
    let c = b.mapComparison, live = TrajectoryComparison(estimate: b.live, reference: b.reference, withScale: true)
    if live.matchedPoses >= 3 { print("while running, ATE: \(live.ate.description(unit: "m"))") }
    if c.matchedPoses >= 3 {
        try Report.write(c, reference: b.reference, withScale: true, title: "Map: \(source.name)", to: out)
        print("finished map, ATE: \(c.ate.description(unit: "m"))")
        if let m = memory.map.metresPerUnit { print("metres per unit: \(f(m, 3)), true \(f(c.alignment.scale, 3))") }
    }
    // Another visit with nothing but the saved bytes.
    if let place = a.values["--return"]?.last {
        let visit: any FrameSource = if let path = SyntheticRoomSource.Path(rawValue: place) {
            SyntheticRoomSource(path: path, noise: noise, brightness: try a.number("--brightness", 1.0, atLeast: 0), start: try a.number("--start", 0.0, atLeast: 0))
        } else {
            try DatasetReader(directory: URL(fileURLWithPath: place, isDirectory: true))
        }
        let again = SpatialMemory(map: try SpatialMap(encoded: bytes)), known = again.map
        let r = try MemoryBenchmark.run(source: visit, memory: again, frames: visit is DatasetReader ? Int.max : 300, usesMotion: !a.flags.contains("--no-motion"))
        print("return: \(r.frames) frames, place known in \(r.trackedFrames), first after \(r.framesToFirstPose); recognized \(r.recognitions) times")
        print("return, error: \(r.errors(alignment: c.alignment).description(unit: "m"))")
        print("return, time per frame: \(ErrorStats(r.latency).description(unit: "ms")); map grew by \(again.map.cameraPoses.count - known.cameraPoses.count) keyframes")
    }
    if let file = a.values["--save"]?.last { try Data(bytes).write(to: URL(fileURLWithPath: file)) }
}

func loadDetector(_ path: String) throws -> LearnedFeatureDetector {
    guard let network = NeuralNetwork([UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))) else {
        throw UsageError(description: "\(path) is not a network file")
    }
    return LearnedFeatureDetector(network: network)
}

func runFeatures(_ arguments: [String]) throws {
    let a = try Arguments(arguments, options: ["--network", "--recording"])
    var matcher = FeatureBenchmark.binary()
    if let path = a.values["--network"]?.last {
        matcher = FeatureBenchmark.learned(try loadDetector(path))
    }
    // Time for one pair: two pictures described, then matched.
    var times: [Double] = []
    let inner = matcher
    matcher = { a, b in
        let start = ContinuousClock.now
        defer { times.append((ContinuousClock.now - start) / .milliseconds(1)) }
        return inner(a, b)
    }
    var rows = FeatureBenchmark.run(images: try a.rest.map { try ImageFile.load($0).gray }, matcher: matcher)
    if let path = a.values["--recording"]?.last {
        let reader = try DatasetReader(directory: URL(fileURLWithPath: path))
        var frames: [Frame] = [], pairs: [(name: String, a: Int, b: Int)] = []
        while let frame = try reader.next() { frames.append(frame) }
        for gap in [10, 20, 30] {
            for i in stride(from: 0, to: frames.count - gap, by: 50) { pairs.append(("\(gap) frames later", i, i + gap)) }
        }
        // The same place much later, from a similar and from another direction.
        for i in stride(from: 0, to: frames.count, by: 10) {
            for (name, angles) in [("back, same direction", 0.0..<30), ("back, turned", 30.0..<90), ("back, facing the other way", 90.0..<181)] {
                guard let p = frames[i].referencePose, let j = frames.indices.first(where: { j in
                    guard j > i + 200, let q = frames[j].referencePose else { return false }
                    let distance = (p.t - q.t).length
                    return distance > 0.3 && distance < 4 && angles.contains((p.r.transpose * q.r).rotationAngleDegrees)
                }) else { continue }
                pairs.append((name, i, j))
            }
        }
        rows += FeatureBenchmark.run(frames: frames, pairs: pairs, matcher: matcher)
    }
    for r in rows where r.pairs > 0 {
        let name = r.name.padding(toLength: 28, withPad: " ", startingAt: 0)
        print("\(name) solved \(r.solved)/\(r.pairs), correct \(r.correct / r.pairs) per pair, \(100 * r.correct / max(1, r.matches)) % of the matches")
    }
    if !times.isEmpty { print("\(Int(times.sorted()[times.count / 2])) ms per pair") }
}

func runHand(_ arguments: [String]) throws {
    let a = try Arguments(arguments, options: ["--network", "--out"])
    guard let tracker = HandTracker([UInt8](try Data(contentsOf: URL(fileURLWithPath: try a.one("--network"))))) else {
        throw UsageError(description: "--network is not a file of tools/models/convert_hand.py")
    }
    let out = URL(fileURLWithPath: try a.one("--out"), isDirectory: true)
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for path in a.rest {
        var image = try ImageFile.load(path)
        tracker.reset()
        var times: [Double] = [], hand: HandLandmarks?
        for _ in 0..<5 {
            let start = ContinuousClock.now
            hand = tracker.update(image)
            times.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        print("\(name): \(hand == nil ? "no hand" : "hand, sure \(String(format: "%.2f", hand!.joints[.wrist]!.confidence))"), first picture \(Int(times[0])) ms, then \(Int(times[4])) ms")
        guard let hand else { continue }
        let thickness = max(1, image.width / 300)
        for (from, to) in HandLandmarks.bones {
            guard let p = hand.joints[from]?.position, let q = hand.joints[to]?.position else { continue }
            let steps = max(1, Int(p.distance(to: q)))
            for i in 0...steps {
                let r = p + (q - p) * (Double(i) / Double(steps))
                for y in Int(r.y) - thickness...Int(r.y) + thickness {
                    for x in Int(r.x) - thickness...Int(r.x) + thickness where x >= 0 && y >= 0 && x < image.width && y < image.height {
                        let k = 3 * (y * image.width + x)
                        image.pixels[k..<k + 3] = [0, 255, 80]
                    }
                }
            }
        }
        try PNGEncoder.encodeRGB8(width: image.width, height: image.height, pixels: image.pixels).write(to: out.appendingPathComponent("\(name).png"))
    }
}

func runLanguage(_ arguments: [String]) throws {
    let a = try Arguments(arguments, options: ["--server", "--out"], flags: ["--practice"]), out = try a.one("--out")
    func f(_ x: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", x) }
    guard let server = URL(string: try a.one("--server")) else { throw UsageError(description: "--server is not a URL") }
    // Not `print`: a model can be slow, and every answer should show at once.
    func say(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    var lines = ["| | Kind | Question | Answer | s |", "|---|---|---|---|---|"], details: [String] = []
    let b = try LanguageBenchmark.run(server: server, questions: a.flags.contains("--practice") ? LanguageBenchmark.practice : LanguageBenchmark.exam) { o in
        let mark = o.isRight ? "ok" : o.isSilent ? "SILENT" : "WRONG"
        say("\(mark) [\(o.kind)] \(o.question)\n     \(o.answer.replacingOccurrences(of: "\n", with: " "))  (\(f(o.seconds, 1)) s)")
        if !o.isRight { for c in o.calls { say("     \(c)") } }
        lines.append("| \(mark) | \(o.kind) | \(o.question) | \(o.answer.replacingOccurrences(of: "\n", with: " ")) | \(f(o.seconds, 1)) |")
        details.append("- \(o.question)\n" + o.calls.map { "  - `\($0)`\n" }.joined())
    }
    var kinds: [String] = []
    for o in b.outcomes where !kinds.contains(o.kind) { kinds.append(o.kind) }
    let parts = kinds.map { k in "\(k) \(b.outcomes.count { $0.kind == k && $0.isRight })/\(b.outcomes.count { $0.kind == k })" }
    let summary = "right: \(b.right) of \(b.outcomes.count) (\(parts.joined(separator: ", "))); \(b.outcomes.count { $0.isSilent }) more did the right thing without a word"
    let times = "time per question: \(ErrorStats(b.outcomes.map { $0.seconds }).description(unit: "s"))"
    print(summary + "\n" + times)
    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    try (["# Language benchmark", "", summary, "", times, ""] + lines + ["", "## Tool calls", ""] + details).joined(separator: "\n")
        .write(toFile: out + "/report.md", atomically: true, encoding: .utf8)
}

func runTrajectory(_ arguments: [String]) throws {
    let a = try Arguments(arguments, options: ["--estimate", "--reference", "--max-diff", "--delta", "--out"], flags: ["--sim3"])
    let reference = try TUMTrajectory.read(try a.one("--reference"))
    let c = TrajectoryComparison(estimate: try TUMTrajectory.read(try a.one("--estimate")), reference: reference,
                                 withScale: a.flags.contains("--sim3"),
                                 maxTimeDifference: try a.number("--max-diff", 0.02, atLeast: 0),
                                 step: try a.number("--delta", 1, atLeast: 1))
    guard c.matchedPoses >= 3 else { throw UsageError(description: "only \(c.matchedPoses) poses match in time") }
    let out = URL(fileURLWithPath: try a.one("--out"), isDirectory: true)
    try Report.write(c, reference: reference, withScale: a.flags.contains("--sim3"), title: "Trajectory comparison", to: out)
    print("ATE: \(c.ate.description(unit: "m"))")
    print("RPE: \(c.rpeTranslation.description(unit: "m")); \(c.rpeRotation.description(unit: "deg"))")
}

func runDataset(_ arguments: [String]) throws {
    let a = try Arguments(arguments, options: ["--marker"])
    guard let directory = a.rest.first else { throw UsageError(description: "dataset folder is required") }
    let reader = try DatasetReader(directory: URL(fileURLWithPath: directory, isDirectory: true))
    let markers = try loadMarkers(a.values["--marker"] ?? [])
    let tracker = markers.isEmpty ? nil : try MarkerTracker(markers: markers.map { .init(name: $0.name, image: $0.image.gray) })
    var frames = 0, depth = 0, poses = 0, found = 0
    while let frame = try reader.next() {
        frames += 1
        if try reader.depth(at: frames - 1) != nil { depth += 1 }
        if frame.referencePose != nil { poses += 1 }
        if let tracker, tracker.process(frame).contains(where: \.found) { found += 1 }
    }
    print("\(frames) frames, \(depth) with depth, \(poses) with pose, \(reader.imu.count) IMU samples")
    if tracker != nil { print("marker found in \(found) of \(frames) frames") }
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments.first {
    case "markers": try runMarkers(Array(arguments.dropFirst()))
    case "odometry": try runOdometry(Array(arguments.dropFirst()))
    case "memory": try runMemory(Array(arguments.dropFirst()))
    case "features": try runFeatures(Array(arguments.dropFirst()))
    case "hand": try runHand(Array(arguments.dropFirst()))
    case "language": try runLanguage(Array(arguments.dropFirst()))
    case "trajectory": try runTrajectory(Array(arguments.dropFirst()))
    case "dataset": try runDataset(Array(arguments.dropFirst()))
    case "--help", "-h": print(usage, terminator: "")
    default: throw UsageError(description: arguments.first.map { "unknown command \($0)" } ?? "no command")
    }
} catch {
    FileHandle.standardError.write(Data("baekar-eval: \(error)\n\(error is UsageError ? usage : "")".utf8))
    exit(error is UsageError ? 2 : 1)
}
