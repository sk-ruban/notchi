import AppKit
import XCTest
@testable import notchi

final class PromptTailTruncationTests: XCTestCase {
    private static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private static let charactersPerLine = 11
    private static let lineLimit = 3

    // Monospaced glyphs make line capacity a plain character count, so expectations stay hand-computed.
    private static let lineWidth: CGFloat = {
        let advance = ("a" as NSString).size(withAttributes: [.font: font]).width
        return advance * CGFloat(charactersPerLine) + 0.5
    }()

    private func collapsed(_ text: String) -> String? {
        let result = PromptTailTruncation.collapsed(
            AttributedString(text),
            width: Self.lineWidth,
            lineLimit: Self.lineLimit
        ) { NSAttributedString(string: String($0.characters), attributes: [.font: Self.font]) }
        return result.map { String($0.characters) }
    }

    func testTextFittingWithinLineLimitIsNotTruncated() {
        XCTAssertNil(collapsed("aaaa bbbb cccc dddd eeee ffff"))
    }

    func testTruncatesAfterLastWholeWordOnFinalLine() {
        // Lines: "aaaa bbbb" / "cccc dddd" / "eeee ffff" / "gggg hhhh"
        XCTAssertEqual(collapsed("aaaa bbbb cccc dddd eeee ffff gggg hhhh"), "aaaa bbbb cccc dddd eeee ffff…")
    }

    func testDropsWholeWordWhenEllipsisWouldNotFitBesideIt() {
        // "eeee ffffff" fills the third line exactly, so the ellipsis needs "ffffff" gone.
        XCTAssertEqual(collapsed("aaaa bbbb cccc dddd eeee ffffff gggg"), "aaaa bbbb cccc dddd eeee…")
    }

    func testExplicitNewlinesCountAsLines() {
        XCTAssertEqual(collapsed("aaaa\nbbbb\ncccc\ndddd"), "aaaa\nbbbb\ncccc…")
    }

    func testSingleOversizedWordFallsBackToCharacterCut() {
        let word = String(repeating: "a", count: 40)
        XCTAssertEqual(collapsed(word), String(repeating: "a", count: 32) + "…")
    }

    func testOversizedWordAfterOtherWordsIsCutInsideTheWord() {
        // Lines: "aaaa" / eleven b's / ten b's and the ellipsis. Cutting back to "aaaa" would empty two lines.
        let prompt = "aaaa " + String(repeating: "b", count: 40)

        XCTAssertEqual(collapsed(prompt), "aaaa " + String(repeating: "b", count: 21) + "…")
    }

    func testOversizedWordReachingOnlyTheLastVisibleLineIsDroppedWhole() {
        // Lines: "aaaa bbbb" / "cccc dddd" / eleven e's. The two lines before it keep the bubble wide.
        let prompt = "aaaa bbbb cccc dddd " + String(repeating: "e", count: 30)

        XCTAssertEqual(collapsed(prompt), "aaaa bbbb cccc dddd…")
    }

    // The truncation slices the attributed string by character offsets taken from the measured
    // layout, so the measurement string must map 1:1 onto the display string's characters.
    func testMeasurementStringMatchesDisplayCharactersForChipsAndLinks() {
        let display = FileChipText.displayAttributed(FileChipText.inlineAttributed(
            "see `Foo.swift` and [Bar.swift](/tmp/Bar.swift) plus main.py"
        ))
        let expected = "see Foo.swift and Bar.swift plus main.py"

        let measured = FileChipText.measurementAttributedString(from: display, fontSize: 13)

        XCTAssertEqual(String(display.characters), expected)
        XCTAssertEqual(measured.string, expected)
    }

    func testChipHeavyPromptTruncatesBetweenWholeTokens() throws {
        let prompt = "edit `AppDelegate.swift` then `SessionStore.swift` and `ExpandedPanelView.swift` plus "
            + "`FileChipText.swift` before `UserPromptBubbleView.swift` and finally `NotchContentView.swift` ok"
        let display = FileChipText.displayAttributed(FileChipText.inlineAttributed(prompt))
        let original = String(display.characters)

        let result = try XCTUnwrap(PromptTailTruncation.collapsed(display, width: 180, lineLimit: Self.lineLimit) {
            FileChipText.measurementAttributedString(from: $0, fontSize: 13)
        })
        let text = String(result.characters)

        XCTAssertTrue(text.hasSuffix(PromptTailTruncation.ellipsis))
        let kept = String(text.dropLast())
        XCTAssertTrue(original.hasPrefix(kept))
        let next = original[original.index(original.startIndex, offsetBy: kept.count)]
        XCTAssertTrue(next.isWhitespace, "cut landed inside a token before \(next)")
        XCTAssertFalse(kept.last?.isWhitespace ?? true)
    }

    func testDelegatedTaskPromptKeepsTheStartOfItsLongId() throws {
        let prompt = "Delegated task node:delegated-task:command%3Amcp%3A0bcf4a00-2e90-486b-a5e2-d0e63927bc6c"
            + "%3Adelegate-task%3Acc71352c-33c9-4efa-9d1e-5b7a0c2f4e61%3Aworker%3A7f3e2d1c-0b9a-4876-a5c4-d3e2f1a0b9c8"
            + "%3Aattempt%3A2f1e0d9c-8b7a-4f65-9e43-d2c1b0a99887"
        let display = FileChipText.displayAttributed(FileChipText.inlineAttributed(prompt))

        let result = try XCTUnwrap(PromptTailTruncation.collapsed(display, width: 560, lineLimit: Self.lineLimit) {
            FileChipText.measurementAttributedString(from: $0, fontSize: 13)
        })

        XCTAssertTrue(
            String(result.characters).hasPrefix("Delegated task node:delegated-task:command%3Amcp%3A0bcf4a00"),
            "collapsed to \(String(result.characters))"
        )
    }

    func testKeepsAttributesOnRetainedPrefix() throws {
        var text = AttributedString("aaaa bbbb cccc dddd eeee ffff gggg hhhh")
        let boldRange = try XCTUnwrap(text.range(of: "bbbb"))
        text[boldRange].inlinePresentationIntent = .stronglyEmphasized

        let result = try XCTUnwrap(PromptTailTruncation.collapsed(text, width: Self.lineWidth, lineLimit: Self.lineLimit) {
            NSAttributedString(string: String($0.characters), attributes: [.font: Self.font])
        })

        let retainedBold = try XCTUnwrap(result.range(of: "bbbb"))
        XCTAssertEqual(result[retainedBold].inlinePresentationIntent, .stronglyEmphasized)
    }
}
