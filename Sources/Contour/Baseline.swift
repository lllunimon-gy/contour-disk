import Foundation

/// The caller owns the destination file and its parent. Keep them outside the measured tree.
public struct Baseline {
    public let url: URL

    public init(url: URL) { self.url = url }

    private func checkDestination(root: String) throws {
        let target = url.standardizedFileURL.resolvingSymlinksInPath().path
        let parent = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard url.isFileURL, target != root, !target.hasPrefix(prefix),
              parent != root, !parent.hasPrefix(prefix) else {
            throw ScanError.invalidDestination
        }
        // The same directory may have a different spelling on a case-insensitive volume.
        var relationship = FileManager.URLRelationship.other
        let measured = URL(fileURLWithPath: root, isDirectory: true)
        try FileManager.default.getRelationship(&relationship, ofDirectoryAt: measured,
                                                toItemAt: url.deletingLastPathComponent())
        guard relationship == .other else { throw ScanError.invalidDestination }
    }

    public func save(_ snapshot: DiskSnapshot) throws {
        guard snapshot.isComplete else { throw ScanError.incompleteSnapshot }
        try checkDestination(root: snapshot.root)
        try snapshot.json().write(to: url, options: .atomic)
    }

    public func load(for root: URL) throws -> DiskSnapshot {
        let expected = root.standardizedFileURL.resolvingSymlinksInPath().path
        try checkDestination(root: expected)
        let value = try DiskSnapshot.decode(Data(contentsOf: url))
        guard value.isComplete else { throw ScanError.incompleteSnapshot }
        guard expected == value.root else { throw ScanError.differentRoots }
        return value
    }
}
