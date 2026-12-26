# 从一次增长定位到文件

1. 空示例生成图片 80 × 32 KiB、离线 16 × 128 KiB、日志 160 × 2 KiB，合计 4,928 KiB。保存基线。
2. 结束应用，再打开并添加 3 × 512 KiB 离线包。预期总计 6,464 KiB，离线目录从 2 MiB 到 3.5 MiB。预算 2.5 MiB，超出 1 MiB。
3. 切换扩展名、修改时间。查看前五项，三个等大的新文件应按路径稳定排序。
4. 确认还原样本，再次扫描。上次保存的基线仍在。若在增长后更新过基线，此时会显示负增长。
5. 在较慢的设备或更多文件上试着取消。保留上一次完成的报告，核对磁盘上的基线未被替换。

## 命令行重复验证

```sh
swift build --product contour-tool
python3 Tools/check_cli.py
swift test --filter ReportTests
swift test --filter DecodingTests
```

CLI 测试脚本自行准备临时目录，包含一个符号链接。它会检查摘要、输出文件冲突、基线不能放进被扫目录、差分和坏 JSON。再看 `testStreamingSummaryAgreesWithSnapshotAcrossHardLinksAndSymlinks`，交换两个链接的创建顺序，观察首个代表路径是否改变。

## 大目录实验

同一批文件分别执行 summary 和 snapshot，用 `/usr/bin/time -l` 记录墙钟时间及最大驻留内存。固定文件数，依次增加后缀种类和硬链接比例。保持同一机器，先预热再交替重复，保留所有样本。比较扫描本身时应另行排除完整 JSON 编码和写盘时间。
