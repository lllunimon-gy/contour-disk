import Foundation

public struct DiskSnapshot: Codable {
    public let formatVersion: Int
    public let root: String
    public let startedAt: Date
    public let finishedAt: Date
    public let files: [FileRecord]
    public let issues: [ScanIssue]
    public let cancelled: Bool
    public let skippedLinks: Int
    public let logicalBytes: UInt64
    public let allocatedBytes: UInt64
    public var isComplete: Bool { !cancelled && issues.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case formatVersion, root, startedAt, finishedAt, files, issues, cancelled, skippedLinks
    }

    init(root: String, startedAt: Date, finishedAt: Date, files: [FileRecord],
         issues: [ScanIssue], cancelled: Bool, skippedLinks: Int, fromDisk: Bool = false) throws {
        guard root.hasPrefix("/"), !root.contains("\0"), skippedLinks >= 0,
              startedAt.timeIntervalSince1970.isFinite, finishedAt.timeIntervalSince1970.isFinite else {
            throw ScanError.invalidSnapshot
        }
        if root != "/" {
            guard root.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw ScanError.invalidSnapshot
            }
        }
        var normalized = files.sorted { $0.path < $1.path }
        var counted: Set<String> = []
        var owners: [String: Int] = [:]
        var logical: UInt64 = 0
        var allocated: UInt64 = 0
        for index in normalized.indices {
            let file = normalized[index]
            guard !file.identity.isEmpty, file.modifiedAt.isFinite, !file.path.isEmpty,
                  !file.path.contains("\0"),
                  file.path.split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  index == 0 || normalized[index - 1].path != file.path else {
                throw ScanError.invalidSnapshot
            }
            if fromDisk && file.countsTowardTotal && !counted.insert(file.identity).inserted {
                throw ScanError.invalidSnapshot
            }
            if let first = owners[file.identity] {
                guard normalized[first].logicalBytes == file.logicalBytes,
                      normalized[first].allocatedBytes == file.allocatedBytes else {
                    throw ScanError.invalidSnapshot
                }
                normalized[index] = file.counted(false)
            } else {
                owners[file.identity] = index
                normalized[index] = file.counted(true)
                logical = try logical.addingBytes(file.logicalBytes)
                allocated = try allocated.addingBytes(file.allocatedBytes)
            }
        }
        // Older writers attributed each inode to whichever path the enumerator returned first.
        guard !fromDisk || counted.count == owners.count else { throw ScanError.invalidSnapshot }
        formatVersion = 1
        self.root = root
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.files = normalized
        self.issues = issues
        self.cancelled = cancelled
        self.skippedLinks = skippedLinks
        logicalBytes = logical
        allocatedBytes = allocated
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        guard try data.decode(Int.self, forKey: .formatVersion) == 1 else { throw ScanError.unsupportedSnapshot }
        try self.init(root: data.decode(String.self, forKey: .root),
                      startedAt: data.decode(Date.self, forKey: .startedAt),
                      finishedAt: data.decode(Date.self, forKey: .finishedAt),
                      files: data.decode([FileRecord].self, forKey: .files),
                      issues: data.decode([ScanIssue].self, forKey: .issues),
                      cancelled: data.decode(Bool.self, forKey: .cancelled),
                      skippedLinks: data.decode(Int.self, forKey: .skippedLinks), fromDisk: true)
    }

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> DiskSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: data)
    }

    /// Keeps the original path-based API, including aliases. Summary rankings count one path per inode.
    public func largestFiles(limit: Int) -> [FileRecord] {
        var top = Ranking(limit: limit)
        for item in files { top.insert(item) }
        return top.sorted
    }

    public var bytesByExtension: [String: UInt64] { grouped(by: \.suffix) }
    public var bytesByTopDirectory: [String: UInt64] { grouped(by: \.directory) }

    private func grouped(by key: KeyPath<FileRecord, String>) -> [String: UInt64] {
        var result: [String: UInt64] = [:]
        for file in files where file.countsTowardTotal {
            result[file[keyPath: key], default: 0] += file.logicalBytes
        }
        return result
    }

    public func summary(topN: Int = 10, asOf date: Date = Date()) throws -> DiskSummary {
        var totals = Totals(topN: topN, asOf: date)
        for file in files where file.countsTowardTotal { try totals.add(file) }
        return totals.result(root: root, pathCount: files.count, issues: Array(issues.prefix(32)),
                             issueCount: issues.count, skippedLinks: skippedLinks, cancelled: cancelled)
    }
}

extension UInt64 {
    func addingBytes(_ other: UInt64) throws -> UInt64 {
        let (total, overflow) = addingReportingOverflow(other)
        guard !overflow else { throw ScanError.sizeOverflow }
        return total
    }
}

public struct ChangedFile {
    public let before: FileRecord
    public let after: FileRecord
}

public struct DirectoryChange: Encodable {
    public let directory: String
    public let before: UInt64
    public let after: UInt64
    public var growth: UInt64 { after > before ? after - before : 0 }
    public var reduction: UInt64 { before > after ? before - after : 0 }
}

public struct SnapshotDifference {
    public let added: [FileRecord]
    public let removed: [FileRecord]
    public let changed: [ChangedFile]
    public let directories: [DirectoryChange]

    public init(before: DiskSnapshot, after: DiskSnapshot) throws {
        guard before.root == after.root else { throw ScanError.differentRoots }
        guard before.isComplete, after.isComplete else { throw ScanError.incompleteSnapshot }
        var old: [String: FileRecord] = [:]
        for file in before.files { old[file.path] = file }
        var additions: [FileRecord] = []
        var edits: [ChangedFile] = []
        for file in after.files {
            guard let previous = old.removeValue(forKey: file.path) else {
                additions.append(file)
                continue
            }
            if previous.logicalBytes != file.logicalBytes || previous.allocatedBytes != file.allocatedBytes
                || previous.modifiedAt != file.modifiedAt || previous.identity != file.identity {
                edits.append(ChangedFile(before: previous, after: file))
            }
        }
        added = additions
        removed = old.values.sorted { $0.path < $1.path }
        changed = edits
        let a = before.bytesByTopDirectory
        let b = after.bytesByTopDirectory
        directories = Set(a.keys).union(b.keys).map {
            DirectoryChange(directory: $0, before: a[$0] ?? 0, after: b[$0] ?? 0)
        }.sorted {
            $0.growth == $1.growth ? $0.directory < $1.directory : $0.growth > $1.growth
        }
    }
}
