import SwiftUI
import Contour

@main struct ContourExample: App {
    var body: some Scene {
        WindowGroup {
            NavigationView { ReportView() }
                .navigationViewStyle(.stack)
                .tint(.indigo)
        }
    }
}

private func size(_ value: UInt64) -> String {
    if value >= 1_048_576 { return String(format: "%.2f MiB", Double(value) / 1_048_576) }
    return String(format: "%.0f KiB", Double(value) / 1024)
}

private func hue(_ directory: String) -> Color {
    switch directory {
    case "图片": return .indigo
    case "离线": return .teal
    default: return .orange
    }
}

private struct UsageCard: View {
    let stats: DiskSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(stats.isComplete ? "样本目录 · 逻辑大小" : "部分扫描结果")
                Spacer()
                Text("\(stats.total.files) 个文件")
            }.font(.subheadline).foregroundColor(.secondary)
            Text(size(stats.total.logicalBytes)).font(.system(.largeTitle, design: .rounded).bold())
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(stats.byDirectory.keys.sorted(), id: \.self) { key in
                        let bytes = stats.byDirectory[key]?.logicalBytes ?? 0
                        hue(key).frame(width: proxy.size.width * CGFloat(bytes) / CGFloat(max(stats.total.logicalBytes, 1)))
                    }
                }.clipShape(Capsule())
            }.frame(height: 12).accessibilityHidden(true)
            HStack(spacing: 16) {
                ForEach(stats.byDirectory.keys.sorted(), id: \.self) { key in
                    HStack(spacing: 5) {
                        Circle().fill(hue(key)).frame(width: 9, height: 9)
                        Text(key)
                    }
                }
            }.font(.caption)
            Divider()
            HStack {
                Text("文件系统已分配")
                Spacer()
                Text(size(stats.total.allocatedBytes)).monospacedDigit()
            }.font(.subheadline).foregroundColor(.secondary)
        }.padding(.vertical, 9)
    }
}

@MainActor
private struct ReportView: View {
    @StateObject private var model = StudyModel()
    @State private var confirm = false
    @State private var restore = false
    @State private var grouping = 0

    var body: some View {
        List {
            if let message = model.message {
                Label(message, systemImage: "info.circle").foregroundColor(.secondary)
            }
            if model.busy {
                HStack {
                    ProgressView()
                    Text("已检查 \(model.visited) 项")
                    Spacer()
                    Button("取消", action: model.cancel)
                }
            }
            if let report = model.result {
                let hasMaps = report.snapshot.files.contains { $0.path.hasPrefix("离线/地图-") }
                Section { UsageCard(stats: report.stats) }
                Section {
                    if let delta = report.delta {
                        if delta.added.isEmpty && delta.changed.isEmpty && delta.removed.isEmpty {
                            Label("与基线一致", systemImage: "checkmark.circle").foregroundColor(.secondary)
                        } else {
                            ForEach(delta.directories.filter { $0.before != $0.after }, id: \.directory) { item in
                                HStack {
                                    Label(item.directory, systemImage: "folder")
                                    Spacer()
                                    Text(item.growth > 0 ? "+" + size(item.growth) : "−" + size(item.reduction))
                                        .foregroundColor(item.growth > 0 ? .orange : .teal).bold()
                                }
                            }
                            Text("新增 \(delta.added.count)　变化 \(delta.changed.count)　移除 \(delta.removed.count)")
                                .font(.subheadline).foregroundColor(.secondary)
                        }
                    } else if report.baselineBytes == nil {
                        Text("先保存当前基线，再添加离线包观察目录增长。").foregroundColor(.secondary)
                    }
                    HStack {
                        Button(report.baselineBytes == nil ? "保存基线" : "更新基线") {
                            if report.baselineBytes == nil { model.perform(.save) } else { confirm = true }
                        }.buttonStyle(.borderedProminent)
                        Spacer()
                        if hasMaps {
                            Button("还原样本") { restore = true }.buttonStyle(.bordered)
                        } else {
                            Button("添加离线包") { model.perform(.grow) }
                                .buttonStyle(.bordered)
                                .disabled(report.baselineBytes == nil)
                        }
                    }.disabled(model.busy || !report.snapshot.isComplete)
                } header: { Text("基线比较") }
                if !report.budgets.isEmpty {
                    Section {
                        ForEach(report.budgets, id: \.directory) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text(item.directory).font(.headline)
                                    Spacer()
                                    if item.overage > 0 {
                                        Text("超出 " + size(item.overage)).foregroundColor(.orange).font(.subheadline.bold())
                                    }
                                }
                                ProgressView(value: min(1, Double(item.used) / Double(max(1, item.limit))))
                                    .tint(hue(item.directory))
                                Text("\(size(item.used))  /  \(size(item.limit))").font(.caption).foregroundColor(.secondary)
                            }.padding(.vertical, 4)
                        }
                    } header: { Text("目录预算 · 按逻辑大小") }
                }
                Section {
                    Picker("分组", selection: $grouping) {
                        Text("扩展名").tag(0)
                        Text("修改时间").tag(1)
                    }.pickerStyle(.segmented)
                    let rows = grouping == 0 ? report.stats.byExtension : report.stats.byAge
                    ForEach(rows.keys.sorted(), id: \.self) { key in
                        if let usage = rows[key] {
                            HStack {
                                Text(grouping == 0 ? key : ageTitle(key))
                                Spacer()
                                Text("\(usage.files) 个 · \(size(usage.logicalBytes))").foregroundColor(.secondary)
                            }.font(.subheadline)
                        }
                    }
                } header: { Text("文件分组") }
                Section {
                    ForEach(report.stats.largest, id: \.path) { file in
                        HStack {
                            Text(file.path)
                            Spacer()
                            Text(size(file.logicalBytes)).foregroundColor(.secondary)
                        }.font(.subheadline)
                    }
                } header: { Text("大文件 · 前五项") }
                footer: { Text("示例只写入自己的缓存目录。文件扩展名用于分组，内容为占位字节。") }
            }
        }
        .navigationTitle("空间报告")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { model.perform(.scan) } label: { Label("重新扫描", systemImage: "arrow.clockwise") }
                    .disabled(model.busy)
            }
        }
        .confirmationDialog("用本次扫描替换已保存的基线？", isPresented: $confirm, titleVisibility: .visible) {
            Button("更新基线") { model.perform(.save) }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("移除示例生成的离线地图？已保存的基线会保留。", isPresented: $restore,
                            titleVisibility: .visible) {
            Button("还原样本", role: .destructive) { model.perform(.restoreSample) }
            Button("取消", role: .cancel) {}
        }
        .onAppear { model.start() }
    }

    private func ageTitle(_ key: String) -> String {
        ["future": "晚于扫描时间", "lastDay": "24 小时内", "lastWeek": "1 至 7 天",
         "lastMonth": "7 至 30 天", "older": "30 天以上"][key] ?? key
    }
}
