import XCTest
@testable import notchi

final class T3PairingLinkTests: XCTestCase {
    private static let expectedLink = T3PairingLink(address: "http://100.80.1.2:3773", code: "ABCD2345EFGH")

    func testReadsTheAddressAndCodeOfALink() {
        XCTAssertEqual(T3PairingLink(" http://100.80.1.2:3773/pair#token=ABCD2345EFGH\n"), Self.expectedLink)
    }

    func testReadsACodeInTheLinksQuery() {
        XCTAssertEqual(T3PairingLink("http://100.80.1.2:3773/pair?token=ABCD2345EFGH"), Self.expectedLink)
    }

    func testReadsTheMachineALinkToTheHostedAppNames() {
        let link = "https://app.t3.codes/pair?host=http%3A%2F%2F100.80.1.2%3A3773&label=Mini#token=ABCD2345EFGH"

        XCTAssertEqual(T3PairingLink(link), Self.expectedLink)
    }

    func testReadsTheLinkInsideALinkToTheMacApp() {
        let link = "t3code://pair?pairingUrl=http%3A%2F%2F100.80.1.2%3A3773%2Fpair%23token%3DABCD2345EFGH"

        XCTAssertEqual(T3PairingLink(link), Self.expectedLink)
    }

    func testTextWithoutBothAnAddressAndACodeIsNotALink() {
        for text in ["ABCD2345EFGH", "mac-mini:3773", "http://100.80.1.2:3773/pair", "t3code://pair", ""] {
            XCTAssertNil(T3PairingLink(text), text)
        }
    }

    func testAddressOnTheUsersNetworkGetsT3CodesPortOverPlainHTTP() throws {
        let expectedURLs = [
            "mac-mini": "http://mac-mini:3773/",
            "Mac-Mini.local": "http://mac-mini.local:3773/",
            "mini.tail1234.ts.net": "http://mini.tail1234.ts.net:3773/",
            "localhost": "http://localhost:3773/",
            "100.80.1.2": "http://100.80.1.2:3773/",
            "10.0.0.4": "http://10.0.0.4:3773/",
            "172.16.0.4": "http://172.16.0.4:3773/",
            " 192.168.1.20:4000 ": "http://192.168.1.20:4000/",
        ]

        for (text, expectedURL) in expectedURLs {
            XCTAssertEqual(try T3RemoteAddress.baseURL(from: text).absoluteString, expectedURL)
        }
    }

    func testAddressWithASchemeKeepsItsOwnPort() throws {
        let expectedURLs = [
            "http://100.80.1.2:3773/pair": "http://100.80.1.2:3773/",
            "http://[fd7a:115c:a1e0::1]:3773": "http://[fd7a:115c:a1e0::1]:3773/",
            "http://mac-mini": "http://mac-mini/",
            // T3 Code spells an address without its scheme's own port, and compares it with the one notchi signed.
            "https://mini.tail1234.ts.net:443": "https://mini.tail1234.ts.net/",
            "HTTP://Mac-Mini:80/": "http://mac-mini/",
        ]

        for (text, expectedURL) in expectedURLs {
            XCTAssertEqual(try T3RemoteAddress.baseURL(from: text).absoluteString, expectedURL)
        }
    }

    func testPublicAddressWithoutASchemeIsReachedOverHTTPS() throws {
        XCTAssertEqual(try T3RemoteAddress.baseURL(from: "t3.example.com").absoluteString, "https://t3.example.com/")
    }

    func testPlainHTTPToAnIPOutsideTheUsersNetworkIsRefused() async {
        let addresses = [
            "http://8.8.8.8:3773", "http://100.63.0.1", "http://100.128.0.1", "http://172.32.0.1", "http://192.169.0.1",
            "http://[2001:db8::1]",
        ]

        for address in addresses {
            await assertResolving(address, to: [], throws: .unencryptedAddress)
        }
    }

    func testPlainHTTPToANameThatLeadsOffTheUsersNetworkIsRefused() async {
        // A network can add its own domain to a short name and answer for it.
        for address in ["http://mac-mini:3773", "http://mini.tail1234.ts.net", "http://t3.example.com"] {
            await assertResolving(address, to: ["203.0.113.7"], throws: .unencryptedAddress)
        }
    }

    func testNameNobodyKnowsCannotBeReached() async {
        await assertResolving("http://mac-mini:3773", to: [], throws: .connectionLost)
    }

    func testNameOnTheUsersNetworkGivesWayToItsIP() async throws {
        let expectedURL = "http://100.80.1.2:3773/"

        let url = try await T3RemoteAddress.resolve(XCTUnwrap(URL(string: "http://mac-mini:3773/"))) { _ in
            ["203.0.113.7", "fd7a:115c:a1e0::1", "100.80.1.2"]
        }

        XCTAssertEqual(url.absoluteString, expectedURL)
    }

    func testEncryptedAddressKeepsItsName() async throws {
        let address = try XCTUnwrap(URL(string: "https://t3.example.com/"))

        let url = try await T3RemoteAddress.resolve(address) { _ in ["203.0.113.7"] }

        XCTAssertEqual(url, address)
    }

    func testLookingUpThisMacFindsItsOwnAddress() async {
        let ips = await T3RemoteAddress.lookUp("localhost")

        XCTAssertTrue(ips.contains("127.0.0.1"), "\(ips)")
    }

    private func assertResolving(
        _ address: String,
        to ips: [String],
        throws expectedError: T3RemoteError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await T3RemoteAddress.resolve(T3RemoteAddress.baseURL(from: address)) { _ in ips }
            XCTFail("\(address) should have thrown", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? T3RemoteError, expectedError, address, file: file, line: line)
        }
    }

    func testTextThatIsNoWebAddressIsInvalid() {
        for text in ["", "ftp://mac-mini", "http://"] {
            XCTAssertThrowsError(try T3RemoteAddress.baseURL(from: text), text) { error in
                XCTAssertEqual(error as? T3RemoteError, .invalidAddress, text)
            }
        }
    }
}
