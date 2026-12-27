@testable import BaekARApp
import XCTest

final class OptionsTests: XCTestCase {
    func testReadsOptions() throws {
        let o = try Options(["--simulate", "--headless", "--marker", "a.png", "--marker", "b.jpg", "--frames", "5"])
        XCTAssertEqual(o.input, .simulation)
        XCTAssertEqual(o.markers, ["a.png", "b.jpg"])
        XCTAssertEqual(o.frames, 5)
        XCTAssertTrue(o.headless)
    }

    func testRejectsMistakes() {
        for arguments in [["--frames", "x"], ["--frames"], ["--simulate", "--replay", "d"], ["--nonsense"]] {
            XCTAssertThrowsError(try Options(arguments), "\(arguments)") { XCTAssertTrue($0 is UsageError) }
        }
    }
}
