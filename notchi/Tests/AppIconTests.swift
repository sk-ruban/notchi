import AppKit
import XCTest
@testable import notchi

final class AppIconTests: XCTestCase {
    private static let finderIconPixelSizes: Set<Int> = [16, 32, 64, 128, 256, 512, 1024]
    private static let fullIconPixelSize = 1024

    func testMissingAndUnknownPreferencesResolveToPurple() {
        XCTAssertEqual(AppIcon.resolve(nil), .purple)
        XCTAssertEqual(AppIcon.resolve("removed-icon"), .purple)
    }

    // Finder shrinks a missing size from a bigger one, which leaves a pale rim around the small icons.
    func testAlternateIconsHaveAPictureForEveryFinderSize() {
        for icon in [AppIcon.green, .classic] {
            XCTAssertEqual(pixelSizes(ofImageNamed: icon.assetName), Self.finderIconPixelSizes, icon.rawValue)
        }
    }

    // macOS 15 can't read AppIcon.icon, so it needs the pictures Xcode draws from it, which some build machines leave out.
    func testBuiltInIconHasAFullSizePictureForMacOS15() {
        XCTAssertEqual(pixelSizes(ofImageNamed: "AppIcon").max(), Self.fullIconPixelSize)
    }

    private func pixelSizes(ofImageNamed name: String) -> Set<Int> {
        Set((NSImage(named: name)?.representations ?? []).map(\.pixelsWide))
    }
}
