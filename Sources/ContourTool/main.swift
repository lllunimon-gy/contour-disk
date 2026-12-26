import Foundation
import Contour

private let usage = """
Usage:
  contour-tool summary DIRECTORY [TOP_N]
  contour-tool snapshot DIRECTORY NEW_FILE.json
  contour-tool diff BEFORE.json AFTER.json
"""
private enum CommandError: Error { case invalidArguments, destinationExists }

private func emit<T: Encodable>(_ result: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    FileHandle.standardOutput.write(try encoder.encode(result))
    FileHandle.standardOutput.write(Data([10]))
}

private struct Comparison: Encodable {
    let added: [String]
    let removed: [String]
    let changed: [String]
    let directories: [DirectoryChange]
}

private func run(_ args: [String]) throws {
    guard args.count >= 2 else { throw CommandError.invalidArguments }
    let input = URL(fileURLWithPath: args[1])
    switch (args[0], args.count) {
    case ("summary", 2), ("summary", 3):
        guard let count = Int(args.count == 3 ? args[2] : "10"), (0...10_000).contains(count) else {
            throw CommandError.invalidArguments
        }
        let result = try DiskScanner().summarize(root: input, topN: count)
        try emit(result)
        if !result.isComplete { throw ScanError.incompleteSnapshot }
    case ("snapshot", 3):
        let output = URL(fileURLWithPath: args[2])
        guard !FileManager.default.fileExists(atPath: output.path) else { throw CommandError.destinationExists }
        let value = try DiskScanner().scan(root: input)
        try Baseline(url: output).save(value)
        try emit(value.summary(topN: 0))
    case ("diff", 3):
        let before = try DiskSnapshot.decode(Data(contentsOf: input))
        let after = try DiskSnapshot.decode(Data(contentsOf: URL(fileURLWithPath: args[2])))
        let result = try SnapshotDifference(before: before, after: after)
        try emit(Comparison(added: result.added.map(\.path), removed: result.removed.map(\.path),
                            changed: result.changed.map(\.after.path), directories: result.directories))
    default: throw CommandError.invalidArguments
    }
}

do {
    try run(Array(CommandLine.arguments.dropFirst()))
} catch {
    FileHandle.standardError.write(Data("contour-tool: \(error)\n\(usage)\n".utf8))
    exit(1)
}
