# Contour

[![CI](https://github.com/lllunimon-gy/contour-disk/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/lllunimon-gy/contour-disk/actions/workflows/ci.yml)　**gy** · Swift 5.9+ / Objective-C · iOS 15+ / macOS 12+ · MIT

应用新增了 1.50 MiB 的离线地图，为什么只超预算 1.00 MiB？Contour 把“增长了多少”“已经占了多少”和“超出目标多少”放在同一份报告里。扫描本身只读。

<img src="Documentation/growth.png" width="310" alt="Contour 示例的 iOS 模拟器运行截图">

## 运行空间报告

在 Mac 上克隆仓库，用 Xcode 打开 [示例工程](Examples/ContourExample.xcodeproj)，选择 iPhone 模拟器运行。示例直接依赖仓库根目录的 Swift Package。已有工程可以在 Xcode 的 Add Package Dependencies 中选择本地目录，勾选 `Contour` 产品。要固定版本，可使用仓库 URL 和经过验证的提交号。

```sh
git clone https://github.com/lllunimon-gy/contour-disk.git
cd contour-disk
swift test
open Examples/ContourExample.xcodeproj
```

首次运行生成 256 个本地样本。保存基线，添加离线包，查看增长、目录预算、文件分组和大文件排行。还原样本只处理经过内容检查的 3 个实验地图文件。基线存放在扫描目录之外。

## 选择扫描方式

```swift
import Foundation
import Contour

// 在后台调用，进度回调也在该队列执行。
func inspect(_ directory: URL, baselineFile: URL, token: ScanCancellation) throws {
    let scanner = DiskScanner()
    let report = try scanner.summarize(root: directory, topN: 5, cancellation: token)
    guard report.isComplete else { return }
    print(report.total.logicalBytes, report.total.allocatedBytes)
    print(try report.budgets(["Offline": 32 * 1024 * 1024]))
    let current = try scanner.scan(root: directory, cancellation: token)
    guard current.isComplete else { return }
    let baseline = Baseline(url: baselineFile)
    if FileManager.default.fileExists(atPath: baselineFile.path) {
        let before = try baseline.load(for: directory)
        let delta = try SnapshotDifference(before: before, after: current)
        print(delta.directories)
    } else {
        try baseline.save(current)
    }
}
```

只想要排行、预算或分布，调用 `summarize` 即可。需要比较每条路径时用 `scan`，再从 `snapshot.summary` 计算分组即可避免再次遍历文件系统。上例把两种入口放在一起演示。

## 在 macOS 命令行使用

```sh
swift run contour-tool summary ./Samples 5
swift run contour-tool snapshot ./Samples ./before.json
# 改变 Samples 下的测试数据后
swift run contour-tool snapshot ./Samples ./after.json
swift run contour-tool diff ./before.json ./after.json
```

使用自己创建的测试目录。命令行拒绝已有的输出文件。库的 `Baseline.save` 允许原子更新指定基线。错误或取消会阻止预算结论与完整基线发布。摘要含绝对根路径，快照还含相对路径和文件身份，分享前应自行脱敏。

[设计](Documentation/design.md) · [动手实验](Documentation/experiments.md) · [验证记录](Documentation/validation.md) · [变更记录](CHANGELOG.md) · [参与开发](CONTRIBUTING.md)
