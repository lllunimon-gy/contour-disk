import XCTest
@testable import Contour

final class ReportTests: XCTestCase {
    private let fm = FileManager.default
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var root: URL { folder.appendingPathComponent("samples") }
    private var baseline: Baseline { Baseline(url: folder.appendingPathComponent("baseline.json")) }
    private let scanner = DiskScanner()

    override func setUpWithError() throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try fm.removeItem(at: folder) }

    @discardableResult
    private func put(_ path: String, bytes: Int = 10) throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    func testStreamingSummaryAgreesWithSnapshotAcrossHardLinksAndSymlinks() throws {
        let first = try put("Z/data.DAT", bytes: 45)
        try put("A/a.png", bytes: 12)
        try put("A/sub/image.PNG", bytes: 25)
        try fm.linkItem(at: first, to: root.appendingPathComponent("A/alternate.JPG"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        let now = Date()
        let full = try scanner.scan(root: root)
        let stream = try scanner.summarize(root: root, topN: 2, asOf: now)
        XCTAssertEqual(stream, try full.summary(topN: 2, asOf: now))
        XCTAssertEqual(stream.largest.map(\.path), ["A/alternate.JPG", "A/sub/image.PNG"])
        XCTAssertEqual(stream.pathCount, 4)
        XCTAssertEqual(stream.total.files, 3)
        XCTAssertEqual(stream.byDirectory["A"]?.logicalBytes, 82)
        XCTAssertEqual(stream.byExtension["png"]?.logicalBytes, 37)
        XCTAssertEqual(stream.skippedLinks, 1)
        XCTAssertEqual(try stream.budgets(["A": 70, "Z": 0]).map(\.overage), [12, 0])
        XCTAssertEqual(full.largestFiles(limit: 10).count, 4)
        XCTAssertTrue(try scanner.summarize(root: root, topN: -1).largest.isEmpty)
    }

    func testAgeBoundariesAndTopLevelNames() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for (i, seconds) in [-1, 0, 86400, 604800, 2592000].enumerated() {
            let url = try put(i == 0 ? "first" : "(root)/\(i)")
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-Double(seconds))], ofItemAtPath: url.path)
        }
        let stats = try scanner.summarize(root: root, asOf: now)
        XCTAssertEqual(stats.byDirectory["(root)"]?.files, 1)
        XCTAssertEqual(stats.byDirectory["./(root)"]?.files, 4)
        for age in ModificationAge.allCases { XCTAssertEqual(stats.byAge[age.rawValue]?.files, 1) }
    }

    func testRankingMatchesReferenceSortRegardlessOfOrder() {
        let records = (0..<503).map {
            FileRecord(path: "p\($0)", logicalBytes: UInt64($0 * 41 % 37), allocatedBytes: 0,
                       modifiedAt: 0, identity: String($0), countsTowardTotal: true)
        }
        let expected = records.sorted {
            $0.logicalBytes == $1.logicalBytes ? $0.path < $1.path : $0.logicalBytes > $1.logicalBytes
        }
        for limit in [0, 1, 2, 7, 100, 503, 520] {
            for input in [records, Array(records.reversed()), expected] {
                var rank = Ranking(limit: limit)
                for file in input { rank.insert(file) }
                XCTAssertEqual(rank.sorted, Array(expected.prefix(limit)))
            }
        }
    }

    func testBaselinePersistsAndPartialScanCannotReplaceIt() throws {
        try put("Images/a", bytes: 50)
        try put("Notes/a", bytes: 30)
        let original = try scanner.scan(root: root)
        try baseline.save(original)
        try put("Images/b", bytes: 10)
        try put("Notes/a", bytes: 15)
        let before = try baseline.load(for: root)
        let delta = try SnapshotDifference(before: before, after: scanner.scan(root: root))
        XCTAssertEqual(delta.directories.map(\.directory), ["Images", "Notes"])
        XCTAssertEqual(delta.directories.map(\.growth), [10, 0])
        XCTAssertEqual(delta.directories.map(\.reduction), [0, 15])
        let stop = ScanCancellation()
        stop.cancel()
        XCTAssertThrowsError(try baseline.save(scanner.scan(root: root, cancellation: stop)))
        XCTAssertThrowsError(try baseline.load(for: folder))
        XCTAssertEqual(try baseline.load(for: root).files, original.files)
        XCTAssertThrowsError(try Baseline(url: root.appendingPathComponent("Notes/new.json")).save(original))
    }

    func testCancelledSummaryAndFailedEnumerationCannotPublish() throws {
        for i in 0..<200 { try put("p\(i)") }
        let token = ScanCancellation()
        let result = try scanner.summarize(root: root, cancellation: token) { _ in token.cancel() }
        XCTAssertTrue(result.cancelled)
        XCTAssertLessThan(result.pathCount, 200)
        XCTAssertThrowsError(try result.budgets(["(root)": 1]))
        let partial = try DiskSnapshot(root: root.path, startedAt: Date(), finishedAt: Date(), files: [],
                                       issues: [ScanIssue(path: "x", reason: "gone")], cancelled: false, skippedLinks: 0)
        XCTAssertThrowsError(try baseline.save(partial))
        XCTAssertThrowsError(try SnapshotDifference(before: partial, after: partial))
    }
}

extension ReportTests {
    func testAliasOfNestedFolderAndMissingRootDoNotAcceptBaseline() throws {
        try put("folder/item.jpg")
        let alias = folder.appendingPathComponent("outside-alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root.appendingPathComponent("folder"))
        let snapshot = try scanner.scan(root: root)
        let indirect = Baseline(url: alias.appendingPathComponent("hidden.json"))
        XCTAssertThrowsError(try indirect.save(snapshot))
        XCTAssertFalse(fm.fileExists(atPath: indirect.url.path))
        try baseline.save(snapshot)
        XCTAssertThrowsError(try baseline.load(for: folder.appendingPathComponent("another")))
    }
}
