import XCTest
@testable import notchi

final class SpriteLayerNSViewTests: XCTestCase {
    func testBobStepIsOneSheetPixelOnARetinaDisplay() {
        let step = SpriteLayerNSView.bobStep(pointsPerSheetPixel: 0.5, backingScale: 2)

        XCTAssertEqual(step, 0.5)
    }

    func testBobStepIsOneDevicePixelWhenSheetPixelsAreSmallerThanDevicePixels() {
        // A 64 px sheet in 32 pt on a 1x display: half a device pixel per sheet pixel.
        let step = SpriteLayerNSView.bobStep(pointsPerSheetPixel: 0.5, backingScale: 1)

        XCTAssertEqual(step, 1)
    }

    func testBobStepKeepsCoarseSheetPixels() {
        let step = SpriteLayerNSView.bobStep(pointsPerSheetPixel: 1, backingScale: 2)

        XCTAssertEqual(step, 1)
    }
}
