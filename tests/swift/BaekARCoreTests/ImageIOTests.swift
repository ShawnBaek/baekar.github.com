import BaekARCore
import BaekARImageIO
import XCTest

let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

final class ImageIOTests: XCTestCase {
    func testEveryMarkerJPEGDecodes() throws {
        let folder = repository.appendingPathComponent("assets/image")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.lowercased().hasSuffix(".jpg") }
        XCTAssertEqual(files.count, 19)
        for file in files {
            let image = try ImageFile.load(folder.appendingPathComponent(file).path)
            XCTAssertGreaterThan(image.width, 150, file)
            XCTAssertGreaterThan(Set(image.gray.pixels).count, 60, "\(file) decoded to a nearly flat image")
        }
    }

    /// Reference values were read with OpenCV (libjpeg) from the same file.
    func testJPEGMatchesReferenceDecoder() throws {
        let image = try ImageFile.load(repository.appendingPathComponent("assets/image/yejin.jpg").path)
        XCTAssertEqual([image.width, image.height], [241, 318])
        for (x, y, gray) in jpegReference {
            XCTAssertEqual(Double(image.gray[x, y]), Double(gray), accuracy: 3, "(\(x), \(y))")
        }
    }

    /// A PNG written by another encoder, with compression and row filters.
    func testCompressedPNG() throws {
        let image = try ImageFile.load(repository.appendingPathComponent("assets/image/axis_reference.png").path)
        XCTAssertEqual([image.width, image.height], [1181, 709])
        for (x, y, gray) in pngReference {
            XCTAssertEqual(Double(image.gray[x, y]), Double(gray), accuracy: 1, "(\(x), \(y))")
        }
    }

    func testPNGRoundTrip() throws {
        var random = SplitMix64(seed: 3)
        let rgb = (0..<(300 * 90 * 3)).map { _ in UInt8(random.below(256)) }
        XCTAssertEqual(try PNGDecoder.decodeRGB(PNGEncoder.encodeRGB8(width: 300, height: 90, pixels: rgb)).pixels, rgb)
        let depth = (0..<(64 * 48)).map { _ in UInt16(random.below(65536)) }
        XCTAssertEqual(try PNGDecoder.decodeGray16(PNGEncoder.encodeGray16(width: 64, height: 48, pixels: depth)).pixels, depth)
    }

    /// Damaged files must throw, never crash.
    func testDamagedImagesThrowOrDecode() throws {
        let png = PNGEncoder.encodeRGB8(width: 20, height: 20, pixels: [UInt8](repeating: 9, count: 1200))
        let jpeg = try Data(contentsOf: repository.appendingPathComponent("assets/image/iu1.jpg"))
        XCTAssertThrowsError(try ImageFile.decode(Data()))
        XCTAssertThrowsError(try ImageFile.decode(Data("hello".utf8)))
        XCTAssertThrowsError(try ImageFile.decode(png.prefix(60)))
        XCTAssertThrowsError(try ImageFile.decode(jpeg.prefix(200)))
        var random = SplitMix64(seed: 5)
        for source in [png, jpeg] {
            for _ in 0..<150 {
                var bytes = [UInt8](source)
                for _ in 0..<4 { bytes[random.below(min(bytes.count, 900))] = UInt8(random.below(256)) }
                _ = try? ImageFile.decode(Data(bytes))
                _ = try? ImageFile.decode(Data(bytes.prefix(random.below(bytes.count))))
            }
        }
    }

    func testResize() {
        let flat = RGBImage(width: 100, height: 60, gray: 77)
        for (w, h) in [(33, 21), (100, 60), (250, 130)] {
            let r = flat.resized(width: w, height: h)
            XCTAssertEqual([r.width, r.height], [w, h])
            XCTAssertTrue(r.pixels.allSatisfy { $0 == 77 })
        }
        XCTAssertEqual(GrayImage(width: 2, height: 1, pixels: [0, 160]).doubled().pixels, [0, 40, 120, 160, 0, 40, 120, 160])
        let halves = RGBImage(GrayImage(width: 4, height: 1, pixels: [0, 100, 200, 100]))
        XCTAssertEqual(halves.resized(width: 2, height: 1).gray.pixels, [50, 150])
    }
}

private let jpegReference: [(Int, Int, UInt8)] = [
    (35, 266, 157), (23, 96, 88), (237, 199, 205), (222, 308, 1), (32, 115, 116), (127, 255, 3), (228, 130, 46), (18, 4, 101),
    (207, 122, 69), (103, 160, 99), (3, 23, 93), (18, 98, 68), (227, 314, 25), (68, 161, 102), (197, 178, 1), (228, 190, 0),
    (67, 52, 25), (115, 231, 240), (21, 266, 51), (135, 30, 3), (44, 256, 107), (97, 159, 11), (18, 144, 207), (143, 108, 86),
]

private let pngReference: [(Int, Int, UInt8)] = [
    (368, 589, 125), (239, 695, 125), (644, 683, 125), (147, 594, 125), (899, 432, 125), (584, 702, 125), (105, 504, 125), (449, 322, 125),
    (13, 257, 125), (1135, 524, 125), (1133, 33, 125), (355, 34, 125), (346, 444, 125), (933, 702, 125), (192, 375, 125), (682, 148, 125),
    (836, 390, 125), (185, 115, 125), (378, 41, 125), (276, 284, 125), (859, 281, 125), (528, 559, 125), (1003, 128, 125), (115, 14, 125),
]
