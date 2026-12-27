import XCTest
@testable import notchi

final class DeveloperToolsTests: XCTestCase {
    private static let toolsDirectory = Data("/Library/Developer/CommandLineTools\n".utf8)
    private static let toolsPython = "/Library/Developer/CommandLineTools/usr/bin/python3"

    func testPythonIsFoundInsideTheSelectedTools() {
        XCTAssertTrue(DeveloperTools.hasPython(developerDirectory: Self.toolsDirectory) { $0 == Self.toolsPython })
    }

    func testPythonIsMissingWithoutDeveloperTools() {
        XCTAssertFalse(DeveloperTools.hasPython(developerDirectory: Data()) { _ in true })
    }

    // xcode-select keeps printing the path of tools that were deleted.
    func testPythonIsMissingWhenTheSelectedToolsAreGone() {
        XCTAssertFalse(DeveloperTools.hasPython(developerDirectory: Self.toolsDirectory) { _ in false })
    }

    func testAnUnansweredCheckIsNotReportedAsMissing() {
        XCTAssertTrue(DeveloperTools.hasPython(developerDirectory: nil) { _ in false })
    }
}
