import AppKit
import Foundation

// SwiftUI's tail truncation cuts mid-word ("outp…"); this pre-truncates at a word boundary instead.
enum PromptTailTruncation {
    static let ellipsis = "…"

    /// Returns the prefix that fits within `lineLimit` lines at `width` followed by an ellipsis,
    /// or nil when the whole text already fits. `measure` mirrors the rendered fonts for layout.
    static func collapsed(
        _ text: AttributedString,
        width: CGFloat,
        lineLimit: Int,
        measure: (AttributedString) -> NSAttributedString
    ) -> AttributedString? {
        guard width > 0,
              let visible = visibleText(measure(text), width: width, lineLimit: lineLimit)
        else { return nil }

        let characters = String(text.characters)
        let lastLineStart = String.Index(utf16Offset: visible.lastLineStart, in: characters)
        // A word wider than a line that began on an earlier line fills whole lines by itself, so
        // dropping it would leave the bubble a stub. One that only reaches the last line is dropped
        // like any other word, which keeps a file chip whole.
        let fillsEarlierLines = { (word: Range<String.Index>) in
            word.lowerBound < lastLineStart && measure(slice(of: text, word, in: characters)).size().width > width
        }
        var cutoff = String.Index(utf16Offset: visible.length, in: characters)
        while true {
            cutoff = wordBoundary(before: cutoff, in: characters, keepsCutInside: fillsEarlierLines)
            var candidate = prefix(of: text, upTo: cutoff, in: characters)
            candidate.append(AttributedString(ellipsis))
            if visibleText(measure(candidate), width: width, lineLimit: lineLimit) == nil
                || cutoff == characters.startIndex {
                return candidate
            }
            cutoff = characters.index(before: cutoff)
        }
    }

    struct VisibleText: Equatable {
        /// UTF-16 offset just past the last character on the visible lines.
        let length: Int
        /// UTF-16 offset of the first character on the last visible line.
        let lastLineStart: Int
    }

    /// What fits on the visible lines, or nil when everything does.
    static func visibleText(_ text: NSAttributedString, width: CGFloat, lineLimit: Int) -> VisibleText? {
        let storage = NSTextStorage(attributedString: text)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        let glyphCount = layoutManager.numberOfGlyphs
        var glyphIndex = 0
        var lines = 0
        while glyphIndex < glyphCount {
            var lineRange = NSRange()
            layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineRange)
            glyphIndex = NSMaxRange(lineRange)
            lines += 1
            if lines == lineLimit {
                guard glyphIndex < glyphCount else { return nil }
                return VisibleText(
                    length: layoutManager.characterIndexForGlyph(at: glyphIndex),
                    lastLineStart: layoutManager.characterIndexForGlyph(at: lineRange.location)
                )
            }
        }
        return nil
    }

    // A cut inside a word moves back to the end of the previous word, unless the word is the text's
    // first or `keepsCutInside` says to cut within it.
    private static func wordBoundary(
        before index: String.Index,
        in text: String,
        keepsCutInside: (Range<String.Index>) -> Bool
    ) -> String.Index {
        let head = text[..<index]
        let cut: String.Index
        if index == text.endIndex || text[index].isWhitespace {
            cut = index
        } else {
            let wordStart = head.lastIndex(where: \.isWhitespace).map(text.index(after:)) ?? text.startIndex
            let wordEnd = text[index...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            guard wordStart > text.startIndex, !keepsCutInside(wordStart..<wordEnd) else { return index }
            cut = text.index(before: wordStart)
        }
        guard let lastVisible = text[..<cut].lastIndex(where: { !$0.isWhitespace }) else { return text.startIndex }
        return text.index(after: lastVisible)
    }

    private static func prefix(of text: AttributedString, upTo cutoff: String.Index, in characters: String) -> AttributedString {
        slice(of: text, characters.startIndex..<cutoff, in: characters)
    }

    private static func slice(of text: AttributedString, _ range: Range<String.Index>, in characters: String) -> AttributedString {
        let start = text.characters.index(
            text.startIndex,
            offsetBy: characters.distance(from: characters.startIndex, to: range.lowerBound)
        )
        let end = text.characters.index(start, offsetBy: characters.distance(from: range.lowerBound, to: range.upperBound))
        return AttributedString(text[start..<end])
    }
}
