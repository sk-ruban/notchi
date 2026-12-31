import AppKit
import XCTest
@testable import notchi

final class AppIconServiceTests: XCTestCase {
    private static let readOnlyPermissions = 0o555
    private static let normalPermissions = 0o755
    // Finder's flag for a custom icon, and where it keeps its flags in the attribute named com.apple.FinderInfo.
    private static let customIconFlag: UInt8 = 0x04
    private static let finderFlagsOffset = 8
    private static let finderInfoSize = 32

    private var app: URL!
    private var service: AppIconService!

    override func setUpWithError() throws {
        try super.setUpWithError()
        app = FileManager.default.temporaryDirectory.appendingPathComponent("AppIconServiceTests-\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        service = AppIconService(appPath: app.path)
    }

    override func tearDownWithError() throws {
        try setPermissions(Self.normalPermissions)
        try FileManager.default.removeItem(at: app)
        try super.tearDownWithError()
    }

    // MARK: - Picked in Settings

    func testPickingAnAlternateIconGivesTheAppACustomIcon() async {
        await service.apply(.green)

        XCTAssertTrue(hasCustomIcon)
    }

    func testPickingTheBuiltInIconRemovesTheCustomIcon() async {
        await service.apply(.classic)

        await service.apply(.purple)

        XCTAssertFalse(hasCustomIcon)
    }

    func testPickingAnIconForAReadOnlyAppReportsFailure() async throws {
        try setPermissions(Self.readOnlyPermissions)

        let isApplied = await service.apply(.green)

        XCTAssertFalse(isApplied)
    }

    // MARK: - Restored at launch

    func testRestoringAnAlternateIconGivesAnUpdatedAppACustomIcon() async {
        await service.restore(.classic)

        XCTAssertTrue(hasCustomIcon)
    }

    func testRestoringAnAlternateIconGivesARebuiltAppACustomIcon() async {
        await service.apply(.green)
        // Xcode's signing clears the flag, but leaves the icon's file.
        removexattr(app.path, XATTR_FINDERINFO_NAME, 0)

        await service.restore(.green)

        XCTAssertTrue(hasCustomIcon)
    }

    func testRestoringAnAlternateIconKeepsAnIconPastedInFinder() async throws {
        let pastedIcon = try pasteIconInFinder()

        await service.restore(.green)

        XCTAssertEqual(try customIconData(), pastedIcon)
    }

    func testRestoringTheBuiltInIconKeepsAnIconPastedInFinder() async throws {
        let pastedIcon = try pasteIconInFinder()

        await service.restore(.purple)

        XCTAssertEqual(try customIconData(), pastedIcon)
    }

    private var hasCustomIcon: Bool {
        var finderInfo = [UInt8](repeating: 0, count: Self.finderInfoSize)
        getxattr(app.path, XATTR_FINDERINFO_NAME, &finderInfo, finderInfo.count, 0, 0)
        return finderInfo[Self.finderFlagsOffset] & Self.customIconFlag != 0
    }

    private func pasteIconInFinder() throws -> Data {
        NSWorkspace.shared.setIcon(NSImage(named: NSImage.folderName), forFile: app.path)
        return try customIconData()
    }

    private func customIconData() throws -> Data {
        try Data(contentsOf: app.appendingPathComponent("Icon\r/..namedfork/rsrc"))
    }

    private func setPermissions(_ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: app.path)
    }
}
