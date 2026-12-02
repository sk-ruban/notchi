import SwiftUI
import XCTest
@testable import notchi

@MainActor
final class SessionAppearanceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var colors: SessionColorStore!
    private var pets: SessionPetStore!
    private var looks: SessionLookStore!

    override func setUp() {
        super.setUp()
        suiteName = "SessionAppearanceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        colors = SessionColorStore(defaults: defaults)
        pets = SessionPetStore(defaults: defaults)
        looks = SessionLookStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        colors = nil
        pets = nil
        looks = nil
        super.tearDown()
    }

    /// Session ids shaped like Claude Code's, which are what looks are drawn from.
    private func syntheticLooks() -> [SessionAppearance] {
        (0..<2000).map { SessionAppearance.random(forKey: String(format: "5f3c9a1e-7b2d-4c8e-9a6f-%012lx", $0)) }
    }

    private func appearance(of session: SessionData) -> SessionAppearance {
        SessionAppearance(session: session, colors: colors, pets: pets, looks: looks)
    }

    /// A Claude session whose name has been read from disk and found empty, so its look is saved.
    private func unnamedSession(_ id: String) -> SessionData {
        let session = SessionData(sessionId: id, provider: .claude, cwd: "/tmp/project")
        session.updateClaudeSessionName(nil)
        return session
    }

    // MARK: - Random pick

    func testTheSameKeyAlwaysGetsTheSameLook() {
        XCTAssertEqual(
            SessionAppearance.random(forKey: "00000000-0168-07e7-f3f9-5538ac912ae6"),
            SessionAppearance.random(forKey: "00000000-0168-07e7-f3f9-5538ac912ae6")
        )
    }

    // Worked out with a separate Python copy of FNV-1a and SplitMix64, so a hash that changes between launches
    // can't pass.
    func testLooksAreTheSameOnEveryLaunch() {
        let expected: [(String, SessionAppearance)] = [
            ("46f5432d-6d1c-4107-a7ef-14bc558622a8", SessionAppearance(pet: .ghost, color: .pink, coat: .colored)),
            ("6cb621d9-f18c-4076-8e98-df43777f3b33", SessionAppearance(pet: .own, color: .blue, coat: .colored)),
            ("0fb702bb-a4e4-4002-b57e-70565a34ade2", SessionAppearance(pet: .cat, color: .orange, coat: .whiteOrange)),
            ("00000000-0168-07e7-f3f9-5538ac912ae6", SessionAppearance(pet: .cat, color: .orange, coat: .black)),
            ("ae48341d-86a8-4253-ab08-f5ef434c094b", SessionAppearance(pet: .cat, color: .teal, coat: .colored)),
            ("864f56af-b4f0-4e97-90e3-a39567c0cb3a", SessionAppearance(pet: .frog, color: .blue, coat: .black)),
            ("44793a96-2b5c-4f62-b8af-133f2f3366d1", SessionAppearance(pet: .ghost, color: .green, coat: .whiteOrange)),
            ("164b87dd-4ca3-4882-9523-c6ba5f92f5cb", SessionAppearance(pet: .octopus, color: .purple, coat: .whiteOrange)),
            ("café ☕️", SessionAppearance(pet: .own, color: .orange, coat: .whiteOrange)),
        ]

        for (key, look) in expected {
            XCTAssertEqual(SessionAppearance.random(forKey: key), look, key)
        }
    }

    func testDifferentKeysGetDifferentLooks() {
        // 6 colored Claudes, a white, a black and 5 colored cats, and 3 creatures × the 5 colors not their own.
        let shown = Set(syntheticLooks().map { "\($0.pet)-\($0.color)-\($0.pet == .cat ? $0.coat.rawValue : "")" })

        XCTAssertEqual(shown.count, 28)
    }

    func testAboutHalfTheSessionsAreACreature() {
        let looks = syntheticLooks()
        let creatures = looks.filter { $0.pet != .own }

        XCTAssertEqual(Double(creatures.count) / Double(looks.count), 0.5, accuracy: 0.03)
    }

    func testCreaturesHaveEqualOdds() {
        let creatures = syntheticLooks().filter { $0.pet != .own }

        for creature in SessionPet.creatures {
            let share = Double(creatures.filter { $0.pet == creature }.count) / Double(creatures.count)
            XCTAssertEqual(share, 0.25, accuracy: 0.05, "\(creature)")
        }
    }

    func testCatsAreMostlyWhiteOrBlackAndOneInTenColored() {
        let cats = syntheticLooks().filter { $0.pet == .cat }
        let expected: [CatCoat: Double] = [.whiteOrange: 0.45, .black: 0.45, .colored: 0.1]

        for (coat, odds) in expected {
            let share = Double(cats.filter { $0.coat == coat }.count) / Double(cats.count)
            XCTAssertEqual(share, odds, accuracy: 0.07, "\(coat)")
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

    // An orange cat looks like it has no color, so a random tinted creature always takes another one.
    func testTintedCreaturesNeverTakeTheirOwnColorAndShareTheOtherFiveEvenly() {
        let tinted = syntheticLooks().filter { $0.pet != .own && $0.spriteFamily(for: .claude).baseHueDegrees != nil }

        XCTAssertFalse(tinted.contains { $0.color == $0.pet.nativeColor })
        for creature in SessionPet.creatures {
            let looks = tinted.filter { $0.pet == creature }
            for color in ClaudeAccountColor.allCases where color != creature.nativeColor {
                let share = Double(looks.filter { $0.color == color }.count) / Double(looks.count)
                XCTAssertEqual(share, 1.0 / 5, accuracy: 0.12, "\(creature) \(color)")
            }
        }
    }

    func testWhiteAndBlackCatsShowOrangeInTheirRowAndAreNeverTinted() {
        let fixedCoats = syntheticLooks().filter { $0.pet == .cat && $0.coat != .colored }
        let session = unnamedSession("fixed-coat")

        XCTAssertFalse(fixedCoats.isEmpty)
        XCTAssertTrue(fixedCoats.allSatisfy { $0.color == .orange })
        XCTAssertTrue(fixedCoats.allSatisfy { $0.spriteHueRotation(for: session) == nil })
    }

    // MARK: - Picks from the menus

    func testUntouchedSessionGetsItsRandomLook() {
        let session = unnamedSession("46f5432d-6d1c-4107-a7ef-14bc558622a8")

        XCTAssertEqual(appearance(of: session), SessionAppearance.random(forKey: session.rawSessionId))
    }

    func testPickedColorAndPetReplaceTheRandomOnes() {
        let session = unnamedSession("picked")
        colors.setColor(.green, for: session)
        pets.setPet(.octopus, for: session)

        XCTAssertEqual(appearance(of: session), SessionAppearance(pet: .octopus, color: .green))
    }

    func testPickingOnlyAPetKeepsTheRandomColor() {
        let session = unnamedSession("b6246771-c845-4070-a377-1407e8e72789")
        pets.setPet(.frog, for: session)

        XCTAssertEqual(appearance(of: session), SessionAppearance(pet: .frog, color: .blue, coat: .black))
    }

    func testPickingDefaultReturnsToTheRandomLook() {
        let session = unnamedSession("cleared")
        colors.setColor(.green, for: session)
        pets.setPet(.octopus, for: session)

        colors.setColor(nil, for: session)
        pets.setPet(nil, for: session)

        XCTAssertEqual(appearance(of: session), SessionAppearance.random(forKey: "cleared"))
    }

    // The Pet menu has one "Cat"; the coat comes from the look the session already has.
    func testPickedCatWearsTheCoatOfTheSessionsLook() {
        let blackCoat = unnamedSession("b6246771-c845-4070-a377-1407e8e72789")
        let coloredCoat = unnamedSession("46f5432d-6d1c-4107-a7ef-14bc558622a8")
        pets.setPet(.cat, for: blackCoat)
        pets.setPet(.cat, for: coloredCoat)

        XCTAssertEqual(appearance(of: blackCoat).spriteFamily(for: .claude), .catBlack)
        XCTAssertNil(appearance(of: blackCoat).spriteHueRotation(for: blackCoat))
        XCTAssertEqual(appearance(of: coloredCoat).spriteFamily(for: .claude), .cat)
    }

    // A white or black cat can't show a color, so picking one turns it into the colored cat.
    func testPickedColorTurnsAWhiteOrBlackCatIntoTheColoredOne() {
        let session = unnamedSession("00000000-0168-07e7-f3f9-5538ac912ae6")
        XCTAssertEqual(appearance(of: session).spriteFamily(for: .claude), .catBlack)

        colors.setColor(.green, for: session)

        XCTAssertEqual(appearance(of: session), SessionAppearance(pet: .cat, color: .green, coat: .colored))
        XCTAssertEqual(appearance(of: session).spriteHueRotation(for: session), ClaudeAccountColor.green.spriteHueRotation(from: .cat))
    }

    // MARK: - Drawing

    func testOwnPetIsTheProvidersMascot() {
        let claude = SessionData(sessionId: "claude", provider: .claude, cwd: "/tmp/project")
        let codex = SessionData(sessionId: "codex", provider: .codex, cwd: "/tmp/project")
        let look = SessionAppearance(pet: .own, color: .blue, coat: .black)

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

    func testEachCatCoatHasItsOwnSheets() {
        let session = SessionData(sessionId: "cat", provider: .claude, cwd: "/tmp/project")

        XCTAssertEqual(SessionAppearance(pet: .cat, color: .orange, coat: .whiteOrange).spriteState(for: session).spriteFamily, .catWhite)
        XCTAssertEqual(SessionAppearance(pet: .cat, color: .orange, coat: .black).spriteState(for: session).spriteFamily, .catBlack)
        XCTAssertEqual(SessionAppearance(pet: .cat, color: .blue, coat: .colored).spriteState(for: session).spriteFamily, .cat)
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
