import SwiftUI
import XCTest
@testable import notchi

@MainActor
final class SessionAppearanceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var colors: SessionColorStore!
    private var pets: SessionPetStore!

    override func setUp() {
        super.setUp()
        suiteName = "SessionAppearanceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        colors = SessionColorStore(defaults: defaults)
        pets = SessionPetStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        colors = nil
        pets = nil
        super.tearDown()
    }

    private func syntheticLooks() -> [SessionAppearance] {
        (0..<2000).map { SessionAppearance.random(forKey: "dir:/Users/someone/projects/project-\($0)") }
    }

    private func appearance(of session: SessionData) -> SessionAppearance {
        SessionAppearance(session: session, colors: colors, pets: pets)
    }

    // MARK: - Random pick

    func testTheSameKeyAlwaysGetsTheSameLook() {
        XCTAssertEqual(
            SessionAppearance.random(forKey: "name:billing-fix"),
            SessionAppearance.random(forKey: "name:billing-fix")
        )
    }

    // Worked out by hand from FNV-1a and SplitMix64, so a hash that changes between launches can't pass.
    func testLooksAreTheSameOnEveryLaunch() {
        let expected: [(String, SessionAppearance)] = [
            ("name:billing-fix", SessionAppearance(pet: .own, color: .purple)),
            ("dir:/tmp/project", SessionAppearance(pet: .own, color: .orange)),
            ("name:café ☕️", SessionAppearance(pet: .octopus, color: .blue)),
            ("dir:/Users/someone/projects/project-1", SessionAppearance(pet: .cat, color: .pink)),
            ("dir:/Users/someone/projects/project-7", SessionAppearance(pet: .ghost, color: .orange)),
            ("dir:/Users/someone/projects/project-20", SessionAppearance(pet: .frog, color: .orange)),
        ]

        for (key, look) in expected {
            XCTAssertEqual(SessionAppearance.random(forKey: key), look, key)
        }
    }

    func testDifferentKeysGetDifferentLooks() {
        // 6 colored Claudes + 4 creatures × the 5 colors that aren't their own.
        XCTAssertEqual(Set(syntheticLooks().map { "\($0.pet)-\($0.color)" }).count, 26)
    }

    func testAboutOneSessionInFiveIsACreature() {
        let looks = syntheticLooks()
        let creatures = looks.filter { $0.pet != .own }

        XCTAssertEqual(Double(creatures.count) / Double(looks.count), 0.2, accuracy: 0.03)
    }

    func testCreaturesHaveEqualOdds() {
        let creatures = syntheticLooks().filter { $0.pet != .own }

        for creature in SessionPet.creatures {
            let share = Double(creatures.filter { $0.pet == creature }.count) / Double(creatures.count)
            XCTAssertEqual(share, 0.25, accuracy: 0.05, "\(creature)")
        }
    }

    func testOwnMascotIsMostlyOrangeAndTheOtherColorsComeUpAboutEvenly() {
        let own = syntheticLooks().filter { $0.pet == .own }

        for color in ClaudeAccountColor.allCases {
            let share = Double(own.filter { $0.color == color }.count) / Double(own.count)
            if color == .orange {
                XCTAssertEqual(share, 0.7, accuracy: 0.03, "\(color)")
            } else {
                XCTAssertEqual(share, 0.06, accuracy: 0.02, "\(color)")
            }
        }
    }

    func testEachCreatureIsDrawnInTheColorClosestToItsArt() {
        XCTAssertEqual(SessionPet.cat.nativeColor, .orange)
        XCTAssertEqual(SessionPet.frog.nativeColor, .green)
        XCTAssertEqual(SessionPet.ghost.nativeColor, .purple)
        XCTAssertEqual(SessionPet.octopus.nativeColor, .pink)
        XCTAssertNil(SessionPet.own.nativeColor)
    }

    // An orange cat looks like it has no color, so a random creature always takes another one.
    func testCreaturesNeverTakeTheirOwnColorAndShareTheOtherFiveEvenly() {
        let creatures = syntheticLooks().filter { $0.pet != .own }

        XCTAssertFalse(creatures.contains { $0.color == $0.pet.nativeColor })
        for creature in SessionPet.creatures {
            let looks = creatures.filter { $0.pet == creature }
            for color in ClaudeAccountColor.allCases where color != creature.nativeColor {
                let share = Double(looks.filter { $0.color == color }.count) / Double(looks.count)
                XCTAssertEqual(share, 1.0 / 5, accuracy: 0.12, "\(creature) \(color)")
            }
        }
    }

    // MARK: - Picks from the menus

    func testUntouchedSessionGetsItsRandomLook() {
        let session = SessionData(sessionId: "fresh", provider: .claude, cwd: "/tmp/project")

        XCTAssertEqual(appearance(of: session), SessionAppearance.random(forKey: "dir:/tmp/project"))
    }

    func testPickedColorAndPetReplaceTheRandomOnes() {
        let session = SessionData(sessionId: "picked", provider: .claude, cwd: "/tmp/project")
        colors.setColor(.green, for: session)
        pets.setPet(.octopus, for: session)

        XCTAssertEqual(appearance(of: session), SessionAppearance(pet: .octopus, color: .green))
    }

    func testPickingOnlyAPetKeepsTheRandomColor() {
        let session = SessionData(sessionId: "pet-only", provider: .claude, cwd: "/tmp/project")
        pets.setPet(.cat, for: session)

        let randomColor = SessionAppearance.random(forKey: SessionColorStore.key(for: session)).color
        XCTAssertEqual(appearance(of: session), SessionAppearance(pet: .cat, color: randomColor))
    }

    func testPickingDefaultReturnsToTheRandomLook() {
        let session = SessionData(sessionId: "cleared", provider: .claude, cwd: "/tmp/project")
        colors.setColor(.green, for: session)
        pets.setPet(.octopus, for: session)

        colors.setColor(nil, for: session)
        pets.setPet(nil, for: session)

        XCTAssertEqual(appearance(of: session), SessionAppearance.random(forKey: "dir:/tmp/project"))
    }

    // MARK: - Drawing

    func testOwnPetIsTheProvidersMascot() {
        let claude = SessionData(sessionId: "claude", provider: .claude, cwd: "/tmp/project")
        let codex = SessionData(sessionId: "codex", provider: .codex, cwd: "/tmp/project")
        let look = SessionAppearance(pet: .own, color: .blue)

        XCTAssertEqual(look.spriteState(for: claude).spriteFamily, .claude)
        XCTAssertEqual(look.spriteState(for: codex).spriteFamily, .codex)
    }

    func testCreatureOnlyChangesHowTheSessionIsDrawn() {
        let session = SessionData(sessionId: "ghost", provider: .codex, cwd: "/tmp/project")
        session.updateTask(.working)
        let look = SessionAppearance(pet: .ghost, color: .blue)

        XCTAssertEqual(look.spriteState(for: session), NotchiState(task: .working, spriteFamily: .ghost))
        XCTAssertEqual(session.state.spriteFamily, .codex)
    }

    func testTintRotatesFromThePetsOwnHue() {
        let session = SessionData(sessionId: "tinted", provider: .claude, cwd: "/tmp/project")

        let asFrog = SessionAppearance(pet: .frog, color: .green).spriteHueRotation(for: session)
        let asItself = SessionAppearance(pet: .own, color: .green).spriteHueRotation(for: session)

        XCTAssertEqual(asFrog, ClaudeAccountColor.green.spriteHueRotation(from: .frog))
        XCTAssertEqual(asItself, ClaudeAccountColor.green.spriteHueRotation(from: .claude))
        XCTAssertNotEqual(asFrog, asItself)
    }
}
