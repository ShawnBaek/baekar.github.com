import BaekARCore
import Foundation

/// Markdown reports with CSV data and SVG plots.
public enum Report {
    public static func write(_ b: MarkerBenchmark, title: String, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var md = "# \(title)\n\n- Tracker: \(b.tracker)\n"
        md += "- Scored frames: \(b.scoredFrames) after \(b.options.warmupFrames) warm-up frames\n"
        md += "- Found rate (mean over markers): \(fixed(100 * b.foundRate, 1)) %\n"
        md += "- Outline error: \(b.cornerError.description(unit: "px"))\n"
        md += "- Time per frame: \(ErrorStats(b.latency).description(unit: "ms"))\n"
        md += "\n| # | Marker | Found | Mean outline error (px) |\n|---|---|---|---|\n"
        for (i, name) in b.markerNames.enumerated() {
            let samples = b.samples(marker: i), errors = samples.compactMap(\.error)
            let rate = samples.isEmpty ? 0 : 100 * Double(errors.count) / Double(samples.count)
            md += "| \(i + 1) | \(name) | \(fixed(rate, 1)) % | \(errors.isEmpty ? "n/a" : fixed(ErrorStats(errors).mean, 2)) |\n"
        }
        try save(md, directory, "report.md")
        var csv = "frame,marker,mode,error_px\n"
        for s in b.samples { csv += "\(s.frame),\(s.marker),\(s.mode),\(s.error.map { fixed($0, 4) } ?? "")\n" }
        try save(csv, directory, "samples.csv")
    }

    public static func write(_ c: TrajectoryComparison, reference: [TimedPose], withScale: Bool, title: String, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var md = "# \(title)\n\n- Matched poses: \(c.matchedPoses)\n"
        md += "- Alignment: \(withScale ? "Sim(3), scale \(fixed(c.alignment.scale, 4))" : "SE(3)")\n"
        md += "- ATE: \(c.ate.description(unit: "m"))\n"
        md += "- RPE translation: \(c.rpeTranslation.description(unit: "m"))\n"
        md += "- RPE rotation: \(c.rpeRotation.description(unit: "deg"))\n\n"
        md += "![Camera path](trajectory.svg)\n\n![ATE over time](ate.svg)\n"
        try save(md, directory, "report.md")
        var csv = "timestamp,ate_m\n"
        for (t, e) in zip(c.timestamps, c.atePerPose) { csv += "\(fixed(t, 9)),\(fixed(e, 6))\n" }
        try save(csv, directory, "ate.csv")
        try save(pathPlot(reference.map(\.pose.t), c.alignedEstimate.map(\.pose.t)), directory, "trajectory.svg")
        try save(seriesPlot(c.timestamps, c.atePerPose), directory, "ate.svg")
    }

    private static func save(_ text: String, _ directory: URL, _ name: String) throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent(name))
    }

    private static func svg(_ width: Int, _ height: Int, _ body: String) -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(width) \(height)\" width=\"\(width)\" height=\"\(height)\" "
            + "font-family=\"system-ui, sans-serif\" font-size=\"14\" fill=\"#222\">"
            + "<rect width=\"100%\" height=\"100%\" fill=\"#fff\"/>\(body)</svg>\n"
    }

    private static func polyline(_ points: [Point2], _ colour: String) -> String {
        "<polyline fill=\"none\" stroke=\"\(colour)\" stroke-width=\"2\" stroke-linejoin=\"round\" points=\""
            + points.map { "\(fixed($0.x, 1)),\(fixed($0.y, 1))" }.joined(separator: " ") + "\"/>"
    }

    /// Both paths on the two axes with the largest extent.
    static func pathPlot(_ reference: [Vec3], _ estimate: [Vec3]) -> String {
        let all = (reference + estimate).map { [$0.x, $0.y, $0.z] }
        guard !all.isEmpty else { return svg(640, 480, "") }
        let low = (0..<3).map { a in all.map { $0[a] }.min()! }, high = (0..<3).map { a in all.map { $0[a] }.max()! }
        let axes = (0..<3).sorted { high[$0] - low[$0] > high[$1] - low[$1] }.prefix(2).sorted()
        let u = axes[0], v = axes[1], span = max(high[u] - low[u], high[v] - low[v], 1e-6)
        func place(_ p: Vec3) -> Point2 {
            let c = [p.x, p.y, p.z]
            return Point2(130 + (c[u] - low[u]) / span * 380, 450 - (c[v] - low[v]) / span * 380)
        }
        let names = ["x", "y", "z"]
        return svg(640, 480, "<text x=\"20\" y=\"28\">Camera path: \(names[u]) right, \(names[v]) up, span \(fixed(span, 2)) m</text>"
            + "<text x=\"20\" y=\"48\" fill=\"#666\">reference</text><text x=\"100\" y=\"48\" fill=\"#c0392b\">estimate, aligned</text>"
            + polyline(reference.map(place), "#999") + polyline(estimate.map(place), "#c0392b"))
    }

    static func seriesPlot(_ x: [Double], _ y: [Double]) -> String {
        guard x.count > 1, let top = y.max() else { return svg(640, 240, "") }
        let x0 = x.first!, range = max(x.last! - x0, 1e-9), scale = max(top, 1e-9)
        let points = zip(x, y).map { Point2(40 + ($0 - x0) / range * 560, 200 - $1 / scale * 140) }
        return svg(640, 240, "<text x=\"20\" y=\"28\">ATE over \(fixed(range, 1)) s, highest \(fixed(top, 3)) m</text>"
            + "<line x1=\"40\" y1=\"200\" x2=\"600\" y2=\"200\" stroke=\"#bbb\"/>" + polyline(points, "#c0392b"))
    }
}
