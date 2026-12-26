import XCTest
@testable import Contour

final class DecodingTests: XCTestCase {
    private func row(_ path: String, _ inode: String, _ count: Bool, _ bytes: UInt64 = 4) -> [String: Any] {
        ["path": path, "identity": inode, "logicalBytes": bytes, "allocatedBytes": 4096,
         "modifiedAt": 1, "countsTowardTotal": count]
    }

    private func archive(_ rows: [[String: Any]], version: Int = 1, skipped: Int = 0) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "root": "/samples", "startedAt": "2025-01-01T00:00:00Z", "finishedAt": "2025-01-01T00:00:01Z",
            "formatVersion": version, "files": rows, "issues": [], "cancelled": false, "skippedLinks": skipped
        ] as [String: Any])
    }

    func testLegacyOwnershipIsNormalizedAndRoundTrips() throws {
        let snapshot = try DiskSnapshot.decode(archive([row("z", "1", true), row("a", "1", false)]))
        XCTAssertEqual(snapshot.files.map(\.path), ["a", "z"])
        XCTAssertEqual(snapshot.files.map(\.countsTowardTotal), [true, false])
        XCTAssertEqual(snapshot.logicalBytes, 4)
        XCTAssertEqual(try DiskSnapshot.decode(snapshot.json()).files, snapshot.files)
        XCTAssertEqual(try JSONDecoder().decode(DiskSnapshot.self, from: JSONEncoder().encode(snapshot)).files,
                       snapshot.files)
    }

    func testUntrustedRowsAreCheckedEvenThroughJSONDecoder() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let a = row("a", "1", true)
        let invalid = [
            [a, row("a", "2", true)], [a, row("b", "1", true)], [row("x", "1", false)],
            [a, row("b", "1", false, 6)], [a, row("b", "2", true, UInt64.max)], [row("x", "", true)]
        ]
        for rows in invalid { XCTAssertThrowsError(try decoder.decode(DiskSnapshot.self, from: archive(rows))) }
        for path in ["", "../x", "x/..", "x//y", "/x", "x/./z", "x/", "a\0b"] {
            XCTAssertThrowsError(try DiskSnapshot.decode(archive([row(path, "1", true)])))
        }
        XCTAssertThrowsError(try DiskSnapshot.decode(archive([], version: 2)))
        XCTAssertThrowsError(try DiskSnapshot.decode(archive([], skipped: -1)))
    }
}
