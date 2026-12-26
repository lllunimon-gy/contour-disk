import Foundation
import ContourObjC

public final class ScanCancellation {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public func cancel() {
        lock.lock()
        value = true
        lock.unlock()
    }
    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

public enum ScanError: Error {
    case notDirectory, cannotEnumerate, differentRoots, incompleteSnapshot, unsupportedSnapshot
    case invalidSnapshot, invalidDestination, sizeOverflow
}

public struct FileRecord: Codable, Equatable {
    public let path: String
    public let logicalBytes: UInt64
    public let allocatedBytes: UInt64
    public let modifiedAt: Double
    public let identity: String
    /// The lexicographically first path for a hard-linked inode contributes to totals.
    public let countsTowardTotal: Bool

    var directory: String {
        guard let slash = path.firstIndex(of: "/") else { return "(root)" }
        let name = String(path[..<slash])
        return name == "(root)" ? "./(root)" : name
    }
    var suffix: String {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "(none)" { return ".(none)" }
        return ext.isEmpty ? "(none)" : ext
    }

    func counted(_ counts: Bool) -> Self {
        Self(path: path, logicalBytes: logicalBytes, allocatedBytes: allocatedBytes,
             modifiedAt: modifiedAt, identity: identity, countsTowardTotal: counts)
    }
}

public struct ScanIssue: Codable, Equatable {
    public let path: String
    public let reason: String
}

private final class VisitLog {
    let root: URL
    let start = Date()
    let issueLimit: Int
    var issues: [ScanIssue] = []
    var issueCount = 0
    var links = 0
    var cancelled = false

    init(root: URL, issueLimit: Int) {
        self.root = root
        self.issueLimit = issueLimit
    }

    func note(_ url: URL, _ reason: String) {
        issueCount += 1
        if issues.count < issueLimit {
            issues.append(ScanIssue(path: url.path, reason: reason))
        }
    }
}

public struct DiskScanner {
    public init() {}

    /// Synchronous. Run off the main thread. Progress counts visited directory entries.
    public func scan(root: URL, cancellation: ScanCancellation = ScanCancellation(),
                     progress: ((Int) -> Void)? = nil) throws -> DiskSnapshot {
        var files: [FileRecord] = []
        let log = try walk(root, cancellation, progress, issueLimit: .max) { record, _ in
            files.append(record)
        }
        return try DiskSnapshot(root: log.root.path, startedAt: log.start, finishedAt: Date(),
                                files: files, issues: log.issues, cancelled: log.cancelled || cancellation.isCancelled,
                                skippedLinks: log.links)
    }

    /// Retains buckets, up to topN representatives and the identities with more than one link.
    public func summarize(root: URL, topN: Int = 10, asOf date: Date = Date(),
                          cancellation: ScanCancellation = ScanCancellation(),
                          progress: ((Int) -> Void)? = nil) throws -> DiskSummary {
        var builder = Totals(topN: topN, asOf: date)
        var linked: [String: FileRecord] = [:]
        var paths = 0
        let log = try walk(root, cancellation, progress, issueLimit: 32) { record, linkCount in
            paths += 1
            if linkCount > 1 {
                if let earlier = linked[record.identity] {
                    guard earlier.logicalBytes == record.logicalBytes, earlier.allocatedBytes == record.allocatedBytes else {
                        throw ScanError.invalidSnapshot
                    }
                    if earlier.path < record.path { return }
                }
                linked[record.identity] = record
            } else {
                try builder.add(record)
            }
        }
        for record in linked.values { try builder.add(record) }
        return builder.result(root: log.root.path, pathCount: paths, issues: log.issues,
                              issueCount: log.issueCount, skippedLinks: log.links,
                              cancelled: log.cancelled || cancellation.isCancelled)
    }

    private func walk(_ root: URL, _ cancellation: ScanCancellation, _ progress: ((Int) -> Void)?,
                      issueLimit: Int, consume: (FileRecord, UInt64) throws -> Void) throws -> VisitLog {
        guard root.isFileURL else { throw ScanError.notDirectory }
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        var rootInfo = CTFileInfo()
        guard root.path.withCString({ CTReadFileInfo($0, &rootInfo) }) == 0, rootInfo.isDirectory != 0 else {
            throw ScanError.notDirectory
        }
        let log = VisitLog(root: root, issueLimit: issueLimit)
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                                                              options: [], errorHandler: { url, error in
            log.note(url, error.localizedDescription)
            return !cancellation.isCancelled
        }) else { throw ScanError.cannotEnumerate }
        var visited = 0
        while !cancellation.isCancelled, let url = enumerator.nextObject() as? URL {
            visited += 1
            if visited % 128 == 0 {
                progress?(visited)
                if cancellation.isCancelled { break }
            }
            try autoreleasepool {
                var info = CTFileInfo()
                var count: UInt64 = 0
                let error = url.path.withCString { CTReadFileInfoWithLinks($0, &info, &count) }
                guard error == 0 else {
                    log.note(url, "lstat errno=\(error)")
                    enumerator.skipDescendants()
                    return
                }
                if info.isSymbolicLink != 0 {
                    log.links += 1
                    enumerator.skipDescendants()
                    return
                }
                guard info.isRegular != 0 else { return }
                let path = url.resolvingSymlinksInPath().path
                guard path.hasPrefix(prefix) else {
                    log.note(url, "resolved outside root")
                    return
                }
                try consume(FileRecord(path: String(path.dropFirst(prefix.count)),
                                       logicalBytes: info.logicalBytes, allocatedBytes: info.allocatedBytes,
                                       modifiedAt: info.modifiedAt, identity: "\(info.device):\(info.inode)",
                                       countsTowardTotal: true), count)
            }
        }
        if visited == 0 || visited % 128 != 0 { progress?(visited) }
        log.cancelled = cancellation.isCancelled
        return log
    }
}
