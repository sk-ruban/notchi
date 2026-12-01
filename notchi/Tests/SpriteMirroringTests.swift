import XCTest
@testable import notchi

@MainActor
final class SpriteMirroringTests: XCTestCase {
    private static let compactingSheetName = "claude_compacting_neutral"
    // FNV-1a hashes of "<seed>|claude_compacting_neutral": even for this seed, so it mirrors.
    private static let mirroredSeed = "session-b"
    // Odd hash, so it doesn't mirror.
    private static let unmirroredSeed = "session-a"
    private static let anyDate = Date(timeIntervalSinceReferenceDate: 0)

    private let compacting = NotchiState(task: .compacting)

    func testMirrorKeyJoinsSeedAndSpriteSheetName() {
        XCTAssertEqual(
            SpriteMirroring.mirrorKey(seed: Self.unmirroredSeed, state: compacting),
            "session-a|claude_compacting_neutral"
        )
    }

    func testCompactingSpriteRendersMirroredAfterSeedingWithAnEvenHashKey() {
        var mirroring = SpriteMirroring()
        mirroring.update(seed: Self.mirroredSeed, state: compacting)

        XCTAssertEqual(
            mirroring.spriteSheetPresentation(state: compacting, seed: Self.mirroredSeed, at: Self.anyDate),
            SpriteSheetPresentation(spriteSheetName: Self.compactingSheetName, renderMirrored: true)
        )
    }

    func testCompactingSpriteRendersUnmirroredAfterReseedingForAnOddHashKey() {
        var mirroring = SpriteMirroring()
        mirroring.update(seed: Self.mirroredSeed, state: compacting)
        mirroring.update(seed: Self.unmirroredSeed, state: compacting)

        XCTAssertEqual(
            mirroring.spriteSheetPresentation(state: compacting, seed: Self.unmirroredSeed, at: Self.anyDate),
            SpriteSheetPresentation(spriteSheetName: Self.compactingSheetName, renderMirrored: false)
        )
    }

    func testWalkingSpriteFacesItsHeadingWhateverTheMirrorPolicySays() {
        let idle = NotchiState(task: .idle)
        let mirroring = SpriteMirroring()

        for seed in [Self.mirroredSeed, Self.unmirroredSeed] {
            XCTAssertTrue(
                mirroring.spriteSheetPresentation(state: idle, seed: seed, at: Self.anyDate, facesLeft: true).renderMirrored
            )
            XCTAssertFalse(
                mirroring.spriteSheetPresentation(state: idle, seed: seed, at: Self.anyDate, facesLeft: false).renderMirrored
            )
        }
    }

    func testWorkingSpriteWalkingLeftUsesItsFlippedSheetWhateverTheMirrorPolicySays() {
        let working = NotchiState(task: .working)
        let mirroring = SpriteMirroring()

        for seed in [Self.mirroredSeed, Self.unmirroredSeed] {
            XCTAssertEqual(
                mirroring.spriteSheetPresentation(state: working, seed: seed, at: Self.anyDate, facesLeft: true),
                SpriteSheetPresentation(spriteSheetName: "claude_working_neutral_flipped", renderMirrored: false)
            )
            XCTAssertEqual(
                mirroring.spriteSheetPresentation(state: working, seed: seed, at: Self.anyDate, facesLeft: false),
                SpriteSheetPresentation(spriteSheetName: "claude_working_neutral", renderMirrored: false)
            )
        }
    }
}
