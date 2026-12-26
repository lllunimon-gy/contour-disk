# 验证与复现

[c635d83 的完整运行](https://github.com/lllunimon-gy/contour-disk/actions/runs/51911354406) 通过 14 项 Swift 测试、命令行实验、Release 示例构建和模拟器重开。第一次 256 条路径、5,046,272 字节。第二次 259 条、6,619,136 字节。离线增长 1,572,864 字节，超预算 1,048,576 字节。截图来自这次模拟器运行。

```sh
swift test --enable-code-coverage
xcodebuild -project Examples/ContourExample.xcodeproj -scheme ContourExample \
  -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath DerivedData CODE_SIGNING_ALLOWED=NO build
python3 Tools/simulator_smoke.py
```

在仓库根目录执行。需要 Mac、Xcode 和可用的 iPhone 模拟器运行时。脚本在本地创建并移除本次专用的模拟器，保留 `artifacts/` 中的结果与截图。两次启动共用一次安装。CI 另用最新 SDK 构建 Release 示例。

`C617.1` 对应应用自有容器内的文件元数据访问。清单随 Swift Package 资源打包。分发前根据实际集成方式复核 [Apple 的用途说明](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons)。示例没有上传逻辑。

实际可回收空间、文件保护、系统清理 Caches 和共享块仍要在目标设备上验证。
