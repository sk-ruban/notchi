import XCTest
@testable import notchi

final class CostLogFilesTests: XCTestCase {
    private func offset(of marker: String, in line: String, from start: Int = 0) -> Int? {
        Array(line.utf8).withUnsafeBytes { LogLineMarker(marker).offset(in: $0, from: start) }
    }

    func testMarkerIsFoundAtTheStartMiddleAndEndOfALine() {
        let expected = [0, 4, 8]
        XCTAssertEqual([offset(of: "usage", in: "usage..."),
                        offset(of: "usage", in: "....usage..."),
                        offset(of: "usage", in: "........usage")], expected)
    }

    func testMarkerRightAfterAPartialMatchIsFound() {
        let expectedOffset = 1
        XCTAssertEqual(offset(of: "aab", in: "aaab"), expectedOffset)
    }

    func testSearchFromAnOffsetSkipsEarlierMatches() {
        let expectedOffset = 6
        XCTAssertEqual(offset(of: "ab", in: "ab....ab", from: 1), expectedOffset)
    }

    func testMarkerMissingFromTheLineOrLongerThanItIsNotFound() {
        XCTAssertEqual([offset(of: "usage", in: "usag"), offset(of: "usage", in: "no match here")], [nil, nil])
    }

    func testForEachLineStopsBeforeAnUnterminatedLastLine() throws {
        let firstLine = "first"
        let secondLine = "second"
        let expectedOffset = Int64(firstLine.utf8.count + secondLine.utf8.count + 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("\(firstLine)\n\(secondLine)\npartial".utf8).write(to: url)

        var lines: [String] = []
        let offset = CostLogFiles.forEachLine(in: url, from: 0) { lines.append(String(decoding: $0, as: UTF8.self)) }

        XCTAssertEqual(lines, [firstLine, secondLine])
        XCTAssertEqual(offset, expectedOffset)
    }

    func testForEachLineResumesFromTheGivenOffset() throws {
        let firstLine = "first"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("\(firstLine)\nsecond\n".utf8).write(to: url)

        var lines: [String] = []
        _ = CostLogFiles.forEachLine(in: url, from: Int64(firstLine.utf8.count + 1)) {
            lines.append(String(decoding: $0, as: UTF8.self))
        }

        XCTAssertEqual(lines, ["second"])
    }

    func testForEachLineOfAnEmptyOrMissingFileReturnsTheStartOffset() throws {
        let startOffset: Int64 = 7
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: empty) }
        try Data().write(to: empty)

        let offsets = [empty, missing].map { CostLogFiles.forEachLine(in: $0, from: startOffset) { _ in } }

        XCTAssertEqual(offsets, [startOffset, startOffset])
    }

    // A scan is one synchronous loop on a background thread, so nothing drains an outer pool until it ends.
    func testForEachLineFreesALinesAutoreleasedObjectsBeforeTheNextLine() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("first\nsecond\n".utf8).write(to: url)

        weak var previousLineObject: NSObject?
        var previousLineObjectWasFreed: [Bool] = []
        _ = CostLogFiles.forEachLine(in: url, from: 0) { _ in
            previousLineObjectWasFreed.append(previousLineObject == nil)
            let object = NSObject()
            previousLineObject = object
            _ = Unmanaged.passRetained(object).autorelease()
        }

        XCTAssertEqual(previousLineObjectWasFreed, [true, true])
    }

    func testForEachLineFreesAFilesBytesBeforeReturning() throws {
        let megabyte = 1_048_576
        let fileSize = 16 * megabyte
        let readCount = 16
        // Holding every read would grow the footprint by 256 MB, freeing each by about nothing.
        let allowedGrowth = 4 * fileSize
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        // No newline, so the read is all that runs.
        try Data(count: fileSize).write(to: url)

        let footprintBefore = try physicalFootprint()
        for _ in 0..<readCount {
            _ = CostLogFiles.forEachLine(in: url, from: 0) { _ in }
        }
        let growth = try physicalFootprint() - footprintBefore

        XCTAssertLessThan(growth, allowedGrowth)
    }

    private func physicalFootprint() throws -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw XCTSkip("task_info failed: \(result)") }
        return Int(info.phys_footprint)
    }

    private static let cutoffDay = Array("2026-05-24".utf8)

    private func isDated(_ line: String) -> Bool {
        Array(line.utf8).withUnsafeBytes { CostLogLine.isDated($0, before: Self.cutoffDay) }
    }

    func testLineDatedTheDayBeforeTheCutoffIsDated() {
        XCTAssertTrue(isDated(#"{"timestamp":"2026-05-23T23:59:59.999Z"}"#))
    }

    func testLineDatedOnTheCutoffDayIsNotDated() {
        XCTAssertFalse(isDated(#"{"timestamp":"2026-05-24T00:00:00.000Z"}"#))
    }

    func testLineWithAnyTimestampOnOrAfterTheCutoffIsNotDated() {
        XCTAssertFalse(isDated(#"{"input":{"timestamp":"2020-01-01"},"timestamp":"2026-06-24T12:00:00Z"}"#))
    }

    func testLineWhoseTimestampIsSpacedNumericTruncatedOrMissingIsNotDated() {
        let lines = [#"{"timestamp": "2020-01-01T00:00:00Z"}"#, #"{"timestamp":1577836800}"#,
                     #"{"timestamp":"2020-0"#, #"{"type":"assistant"}"#]
        XCTAssertEqual(lines.map(isDated), [false, false, false, false])
    }
}
