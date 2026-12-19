import CoreGraphics
import XCTest
@testable import HeliarcCore

final class AccentColorTests: XCTestCase {
    private func solidImage(r: UInt8, g: UInt8, b: UInt8) -> CGImage {
        let width = 32
        let height = 18
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
            pixels[i + 3] = 255
        }
        let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }

    func testExtractsVividPrimaryColors() {
        XCTAssertEqual(AccentColorExtractor.extract(from: solidImage(r: 230, g: 30, b: 30)), .red)
        XCTAssertEqual(AccentColorExtractor.extract(from: solidImage(r: 30, g: 200, b: 60)), .green)
        XCTAssertEqual(AccentColorExtractor.extract(from: solidImage(r: 20, g: 110, b: 240)), .blue)
    }

    func testReturnsNilForGrayscaleImage() {
        XCTAssertNil(AccentColorExtractor.extract(from: solidImage(r: 180, g: 180, b: 180)))
        XCTAssertNil(AccentColorExtractor.extract(from: solidImage(r: 20, g: 20, b: 20)))
    }
}
