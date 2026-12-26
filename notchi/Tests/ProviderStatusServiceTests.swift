import XCTest
@testable import notchi

@MainActor
final class ProviderStatusServiceTests: XCTestCase {
    nonisolated private static let readAt = Date(timeIntervalSince1970: 1_796_628_615)
    private static let down = ProviderOutage(severity: .down, since: nil)

    /// What the status pages answer and what time it is, changeable between refreshes.
    nonisolated private final class FakeStatusPages: @unchecked Sendable {
        var answers: [AgentProvider: Result<ProviderOutage?, Error>] = [:]
        var now = ProviderStatusServiceTests.readAt

        @MainActor
        func makeService() -> ProviderStatusService {
            ProviderStatusService(
                fetchOutage: { try (self.answers[$0] ?? .success(nil)).get() },
                now: { self.now }
            )
        }
    }

    private let offline = Result<ProviderOutage?, Error>.failure(URLError(.notConnectedToInternet))

    func testRefreshPublishesOnlyTheProviderInTrouble() async {
        let pages = FakeStatusPages()
        pages.answers = [.claude: .success(Self.down)]
        let service = pages.makeService()

        await service.refresh()

        XCTAssertEqual(service.outages, [.claude: Self.down])
    }

    func testRefreshClearsAnOutageThatIsOver() async {
        let pages = FakeStatusPages()
        pages.answers = [.claude: .success(Self.down)]
        let service = pages.makeService()
        await service.refresh()

        pages.answers = [.claude: .success(nil)]
        await service.refresh()

        XCTAssertEqual(service.outages, [:])
    }

    func testUnreachableStatusPageIsNotAnOutage() async {
        let pages = FakeStatusPages()
        pages.answers = [.claude: offline, .codex: offline]
        let service = pages.makeService()

        await service.refresh()

        XCTAssertEqual(service.outages, [:])
    }

    func testKnownOutageStaysThroughABriefFailureToCheck() async {
        let pages = FakeStatusPages()
        pages.answers = [.claude: .success(Self.down)]
        let service = pages.makeService()
        await service.refresh()

        pages.answers = [.claude: offline]
        pages.now = Self.readAt + 14 * 60
        await service.refresh()

        XCTAssertEqual(service.outages, [.claude: Self.down])
    }

    func testKnownOutageClearsAfterFifteenMinutesOfFailingToCheck() async {
        let pages = FakeStatusPages()
        pages.answers = [.claude: .success(Self.down)]
        let service = pages.makeService()
        await service.refresh()

        pages.answers = [.claude: offline]
        pages.now = Self.readAt + 15 * 60
        await service.refresh()

        XCTAssertEqual(service.outages, [:])
    }
}
