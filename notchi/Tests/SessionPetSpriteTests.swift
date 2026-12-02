import AppKit
import SwiftUI
import XCTest
@testable import notchi

@MainActor
final class SessionPetSpriteTests: XCTestCase {
    private let creatures: [NotchiSpriteFamily] = [.cat, .catWhite, .catBlack, .frog, .ghost, .octopus]
    /// The families a session color tints. The cat's white and black coats are drawn in fixed colors.
    private let tinted: [NotchiSpriteFamily] = [.cat, .frog, .ghost, .octopus]
    private let drawnTasks: [NotchiTask] = [.idle, .working, .waiting, .sleeping]

    override func setUp() {
        super.setUp()
        NotchiState.resetSpriteSheetMetadataCacheForTesting()
    }

    override func tearDown() {
        NotchiState.resetSpriteSheetMetadataCacheForTesting()
        super.tearDown()
    }

    func testEveryCreatureHasItsFourSheetsAtTheMascotFrameSize() throws {
        for family in creatures {
            for task in drawnTasks {
                let name = "\(family.rawValue)_\(task.rawValue)_neutral"
                let image = try XCTUnwrap(NSImage(named: name), name)

                XCTAssertEqual(image.size.height, SpriteLayout.size, name)
                XCTAssertEqual(image.size.width, SpriteLayout.size * 6, name)
                XCTAssertEqual(NotchiState(task: task, spriteFamily: family).spriteSheetName, name)
                XCTAssertEqual(NotchiState(task: task, spriteFamily: family).frameCount, 6, name)
            }
        }
    }

    func testCreatureEmotionsFallBackToTheNeutralSheet() {
        let expectedSheets: [(NotchiState, String)] = [
            (NotchiState(task: .idle, emotion: .sob, spriteFamily: .ghost), "ghost_idle_neutral"),
            (NotchiState(task: .working, emotion: .happy, spriteFamily: .cat), "cat_working_neutral"),
            (NotchiState(task: .waiting, emotion: .elated, spriteFamily: .frog), "frog_waiting_neutral"),
            (NotchiState(task: .sleeping, emotion: .sad, spriteFamily: .octopus), "octopus_sleeping_neutral"),
        ]

        for (state, expectedSheet) in expectedSheets {
            XCTAssertEqual(state.spriteSheetName, expectedSheet)
        }
    }

    func testTasksACreatureHasNoSheetForFallBackToItsIdle() {
        for family in creatures {
            let idle = "\(family.rawValue)_idle_neutral"

            XCTAssertEqual(NotchiState(task: .compacting, spriteFamily: family).spriteSheetName, idle)
            XCTAssertEqual(NotchiState(task: .waving, emotion: .happy, spriteFamily: family).spriteSheetName, idle)
            XCTAssertEqual(NotchiState(task: .compacting, spriteFamily: family).frameCount, 6)
        }
    }

    // The island lines sprites up by the bottom of their frame, so a pet has to reach it like Claude does.
    func testCreaturesStandOnTheBottomOfTheirFrame() throws {
        for family in creatures {
            for task in [NotchiTask.idle, .waiting, .sleeping] {
                let name = "\(family.rawValue)_\(task.rawValue)_neutral"
                let sheet = try SheetPixels(named: name)
                let frameWidth = sheet.width / 6

                for frame in 0..<6 {
                    let touchesBottom = (0..<frameWidth).contains { column in
                        sheet.rgba(x: frame * frameWidth + column, y: sheet.height - 1).alpha > 0
                    }
                    XCTAssertTrue(touchesBottom, "\(name) frame \(frame)")
                }
            }
        }
    }

    // Tints rotate from `baseHueDegrees`, so it has to stay the hue the sheets are really drawn in.
    func testBaseHueMatchesTheDrawnSheets() throws {
        for family in tinted {
            let sheet = try SheetPixels(named: "\(family.rawValue)_idle_neutral")
            var hues: [Double] = []

            for x in 0..<sheet.width {
                for y in 0..<sheet.height {
                    let pixel = sheet.rgba(x: x, y: y)
                    guard pixel.alpha == 255 else { continue }
                    let color = NSColor(
                        srgbRed: CGFloat(pixel.red) / 255,
                        green: CGFloat(pixel.green) / 255,
                        blue: CGFloat(pixel.blue) / 255,
                        alpha: 1
                    )
                    if color.saturationComponent >= 0.5, color.brightnessComponent >= 0.5 {
                        hues.append(Double(color.hueComponent) * 360)
                    }
                }
            }

            let median = try XCTUnwrap(hues.sorted().dropFirst(hues.count / 2).first, "\(family)")
            XCTAssertEqual(median, try XCTUnwrap(family.baseHueDegrees, "\(family)"), accuracy: 2, "\(family)")
        }
    }

    func testAColorCloseToACreaturesOwnBarelyRotatesIt() throws {
        XCTAssertLessThan(abs(try XCTUnwrap(ClaudeAccountColor.orange.spriteHueRotation(from: .cat)).degrees), 25)
        XCTAssertLessThan(abs(try XCTUnwrap(ClaudeAccountColor.green.spriteHueRotation(from: .frog)).degrees), 25)
        XCTAssertLessThan(abs(try XCTUnwrap(ClaudeAccountColor.purple.spriteHueRotation(from: .ghost)).degrees), 25)
        XCTAssertLessThan(abs(try XCTUnwrap(ClaudeAccountColor.pink.spriteHueRotation(from: .octopus)).degrees), 25)
    }

    func testWhiteAndBlackCatsAreNeverTinted() {
        for color in ClaudeAccountColor.allCases {
            XCTAssertNil(color.spriteHueRotation(from: .catWhite), "\(color)")
            XCTAssertNil(color.spriteHueRotation(from: .catBlack), "\(color)")
        }
    }

    func testWhiteAndBlackCatsAreTheOrangeCatsShapeInOtherColors() throws {
        for task in drawnTasks {
            let orange = try SheetPixels(named: "cat_\(task.rawValue)_neutral")
            for coat in ["catWhite", "catBlack"] {
                let sheet = try SheetPixels(named: "\(coat)_\(task.rawValue)_neutral")
                XCTAssertEqual(sheet.width, orange.width)
                XCTAssertEqual(sheet.height, orange.height)
                let sameShape = (0..<orange.width).allSatisfy { x in
                    (0..<orange.height).allSatisfy { y in (sheet.rgba(x: x, y: y).alpha > 0) == (orange.rgba(x: x, y: y).alpha > 0) }
                }
                XCTAssertTrue(sameShape, "\(coat) \(task)")
            }
        }
    }
}

/// A sprite sheet's sRGB pixels, drawn into a bitmap context of our own. Reading them with `tiffRepresentation`
/// and `NSBitmapImageRep.colorAt` returned the ghost's violet seven degrees off.
private struct SheetPixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]
    private let bytesPerRow: Int

    init(named name: String) throws {
        let image = try XCTUnwrap(NSImage(named: name), name)
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil), name)
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: cgImage.width,
            height: cgImage.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), name)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        let data = try XCTUnwrap(context.data, name)

        width = cgImage.width
        height = cgImage.height
        bytesPerRow = context.bytesPerRow
        bytes = Array(UnsafeBufferPointer(
            start: data.assumingMemoryBound(to: UInt8.self),
            count: context.bytesPerRow * cgImage.height
        ))
    }

    /// `y` counts down from the top row.
    func rgba(x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
        let offset = y * bytesPerRow + x * 4
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
    }
}
