import Foundation
import SwiftUI
import Contour

struct StorageStudy {
    enum Action { case scan, grow, save, restoreSample }
    struct Result {
        let snapshot: DiskSnapshot
        let stats: DiskSummary
        let budgets: [BudgetStatus]
        let baselineBytes: UInt64?
        let delta: SnapshotDifference?
        let notice: String?
    }

    // Baseline and fixtures are siblings. Re-running preparation never overwrites existing files.
    let directory: URL
    var root: URL { directory.appendingPathComponent("Samples", isDirectory: true) }
    var baseline: Baseline { Baseline(url: directory.appendingPathComponent("baseline.json")) }
    let limits: [String: UInt64] = ["图片": 3_145_728, "离线": 2_621_440, "日志": 524_288]

    private func prepare(grow: Bool, token: ScanCancellation) throws {
        let fm = FileManager.default
        for (name, count, kb, ext) in [("图片", 80, 32, "jpg"), ("离线", 16, 128, "pack"), ("日志", 160, 2, "log")] {
            let bucket = root.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: bucket, withIntermediateDirectories: true)
            let data = Data(repeating: 0x53, count: kb * 1024)
            for n in 1...count {
                if token.isCancelled { return }
                let item = bucket.appendingPathComponent("\(n).\(ext)")
                if !fm.fileExists(atPath: item.path) { try data.write(to: item, options: .atomic) }
            }
        }
        if grow {
            for n in 1...3 {
                if token.isCancelled { return }
                let item = root.appendingPathComponent("离线/地图-\(n).pack")
                if !fm.fileExists(atPath: item.path) {
                    try Data(repeating: 0x4d, count: 512 * 1024).write(to: item, options: .atomic)
                }
            }
        }
    }

    // Only the three exact demonstration files may be removed, after explicit confirmation.
    private func restoreSample(token: ScanCancellation) throws {
        let offline = root.appendingPathComponent("离线", isDirectory: true)
        let expected = Data(repeating: 0x4d, count: 512 * 1024)
        let fm = FileManager.default
        for folder in [directory, root, offline] {
            let type = try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType
            guard type == .typeDirectory else { throw ScanError.invalidDestination }
        }
        for i in 1...3 {
            if token.isCancelled { throw CancellationError() }
            let file = offline.appendingPathComponent("地图-\(i).pack")
            guard fm.fileExists(atPath: file.path) else { continue }
            let info = try fm.attributesOfItem(atPath: file.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                  (info[.size] as? NSNumber)?.intValue == expected.count,
                  try Data(contentsOf: file) == expected else { throw ScanError.invalidDestination }
            try fm.removeItem(at: file)
        }
    }

    func run(_ action: Action, token: ScanCancellation, progress: @escaping (Int) -> Void) throws -> Result {
        if action == .restoreSample { try restoreSample(token: token) }
        try prepare(grow: action == .grow, token: token)
        if token.isCancelled { throw CancellationError() }
        let snapshot = try DiskScanner().scan(root: root, cancellation: token, progress: progress)
        let stats = try snapshot.summary(topN: 5)
        if action == .save {
            if token.isCancelled { throw CancellationError() }
            try baseline.save(snapshot)
        }
        var previous: DiskSnapshot?
        var message: String?
        if FileManager.default.fileExists(atPath: baseline.url.path) {
            do { previous = try baseline.load(for: root) }
            catch { message = "基线不可用。确认目录无误后可重新保存。" }
        }
        guard snapshot.isComplete && !token.isCancelled else {
            if snapshot.cancelled || token.isCancelled { throw CancellationError() }
            return Result(snapshot: snapshot, stats: stats, budgets: [], baselineBytes: previous?.logicalBytes,
                          delta: nil, notice: "有 \(stats.issueCount) 项读取失败，已停用基线比较。")
        }
        let delta = try previous.map { try SnapshotDifference(before: $0, after: snapshot) }
        return Result(snapshot: snapshot, stats: stats, budgets: try stats.budgets(limits),
                      baselineBytes: previous?.logicalBytes, delta: delta, notice: message)
    }
}

@MainActor
final class StudyModel: ObservableObject {
    @Published private(set) var result: StorageStudy.Result?
    @Published private(set) var busy = false
    @Published private(set) var visited = 0
    @Published private(set) var message: String?
    private var token = ScanCancellation()
    private let stage = ProcessInfo.processInfo.environment["CONTOUR_SMOKE"]
    private var study: StorageStudy {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return StorageStudy(directory: caches.appendingPathComponent(stage == nil ? "ContourStudy" : "ContourSmoke"))
    }

    func start() {
        guard !busy, result == nil else { return }
        if stage == "seed" { perform(.save) }
        else if stage == "reopen" { perform(.grow) }
        else { perform(.scan) }
    }

    func cancel() { token.cancel() }

    func perform(_ action: StorageStudy.Action) {
        guard !busy else { return }
        busy = true
        message = nil
        visited = 0
        let taskToken = ScanCancellation()
        token = taskToken
        let worker = study
        Task {
            defer { busy = false }
            do {
                let progress: (Int) -> Void = { [weak self] count in
                    DispatchQueue.main.async {
                        guard self?.token === taskToken else { return }
                        self?.visited = count
                    }
                }
                let completed = try await Task.detached(priority: .userInitiated) {
                    try worker.run(action, token: taskToken, progress: progress)
                }.value
                result = completed
                message = completed.notice
                if let stage { record(stage, completed) }
            } catch is CancellationError {
                message = "扫描已取消。请重新扫描以查看最新样本。"
            } catch {
                message = "未能完成操作。\(error.localizedDescription)"
            }
        }
    }

    private func record(_ stage: String, _ result: StorageStudy.Result) {
        #if targetEnvironment(simulator)
        let report: [String: Any] = [
            "stage": stage, "files": result.stats.pathCount, "bytes": result.stats.total.logicalBytes,
            "baseline": result.baselineBytes ?? 0, "growth": result.delta?.directories.first?.growth ?? 0,
            "added": result.delta?.added.count ?? -1, "overage": result.budgets.first?.overage ?? 0,
            "complete": result.stats.isComplete, "largest": result.stats.largest.first?.path ?? ""
        ]
        let url = study.directory.deletingLastPathComponent().appendingPathComponent("contour-\(stage).json")
        try? JSONSerialization.data(withJSONObject: report).write(to: url, options: .atomic)
        #endif
    }
}
