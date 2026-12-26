import Foundation

public struct DiskUsage: Encodable, Equatable {
    public private(set) var files = 0
    public private(set) var logicalBytes: UInt64 = 0
    public private(set) var allocatedBytes: UInt64 = 0

    mutating func add(_ file: FileRecord) throws {
        files += 1
        logicalBytes = try logicalBytes.addingBytes(file.logicalBytes)
        allocatedBytes = try allocatedBytes.addingBytes(file.allocatedBytes)
    }
}

public enum ModificationAge: String, CaseIterable {
    case future, lastDay, lastWeek, lastMonth, older

    init(seconds: TimeInterval) {
        switch seconds {
        case ..<0: self = .future
        case ..<86_400: self = .lastDay
        case ..<604_800: self = .lastWeek
        case ..<2_592_000: self = .lastMonth
        default: self = .older
        }
    }
}

public struct BudgetStatus: Encodable, Equatable {
    public let directory: String
    public let limit: UInt64
    public let used: UInt64
    public var overage: UInt64 { used > limit ? used - limit : 0 }
}

public struct DiskSummary: Encodable, Equatable {
    public let root: String
    public let asOf: Date
    public let pathCount: Int
    public let total: DiskUsage
    public let byDirectory: [String: DiskUsage]
    public let byExtension: [String: DiskUsage]
    public let byAge: [String: DiskUsage]
    public let largest: [FileRecord]
    public let skippedLinks: Int
    public let cancelled: Bool
    public let issueCount: Int
    public let issues: [ScanIssue]
    public var isComplete: Bool { !cancelled && issueCount == 0 }

    /// Budget by logical bytes. Empty or missing directories have zero observed bytes.
    public func budgets(_ limits: [String: UInt64]) throws -> [BudgetStatus] {
        guard isComplete else { throw ScanError.incompleteSnapshot }
        return limits.map {
            BudgetStatus(directory: $0.key, limit: $0.value, used: byDirectory[$0.key]?.logicalBytes ?? 0)
        }.sorted { $0.overage == $1.overage ? $0.directory < $1.directory : $0.overage > $1.overage }
    }
}

struct Totals {
    private let date: Date
    private var total = DiskUsage()
    private var directories: [String: DiskUsage] = [:]
    private var extensions: [String: DiskUsage] = [:]
    private var ages: [String: DiskUsage] = [:]
    private var top: Ranking

    init(topN: Int, asOf date: Date) {
        self.date = date
        top = Ranking(limit: topN)
    }

    mutating func add(_ file: FileRecord) throws {
        let age = ModificationAge(seconds: date.timeIntervalSince1970 - file.modifiedAt)
        try total.add(file)
        try directories[file.directory, default: DiskUsage()].add(file)
        try extensions[file.suffix, default: DiskUsage()].add(file)
        try ages[age.rawValue, default: DiskUsage()].add(file)
        top.insert(file)
    }

    func result(root: String, pathCount: Int, issues: [ScanIssue], issueCount: Int,
                skippedLinks: Int, cancelled: Bool) -> DiskSummary {
        DiskSummary(root: root, asOf: date, pathCount: pathCount, total: total, byDirectory: directories,
                    byExtension: extensions, byAge: ages, largest: top.sorted, skippedLinks: skippedLinks,
                    cancelled: cancelled, issueCount: issueCount, issues: issues)
    }
}

/// The least desirable entry stays at the root, so rejecting the next file costs O(1).
struct Ranking {
    private var heap: [FileRecord] = []
    private let limit: Int
    init(limit: Int) { self.limit = max(0, limit) }

    private static func precedes(_ a: FileRecord, _ b: FileRecord) -> Bool {
        a.logicalBytes == b.logicalBytes ? a.path < b.path : a.logicalBytes > b.logicalBytes
    }
    var sorted: [FileRecord] { heap.sorted(by: Self.precedes) }

    mutating func insert(_ file: FileRecord) {
        guard limit > 0 else { return }
        if heap.count < limit {
            heap.append(file)
            var index = heap.count - 1
            while index > 0 {
                let parent = (index - 1) / 2
                guard Self.precedes(heap[parent], heap[index]) else { break }
                heap.swapAt(parent, index)
                index = parent
            }
            return
        }
        guard Self.precedes(file, heap[0]) else { return }
        heap[0] = file
        var index = 0
        while index * 2 + 1 < heap.count {
            var child = index * 2 + 1
            if child + 1 < heap.count, Self.precedes(heap[child], heap[child + 1]) { child += 1 }
            guard Self.precedes(heap[index], heap[child]) else { break }
            heap.swapAt(index, child)
            index = child
        }
    }
}
