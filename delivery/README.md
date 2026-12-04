# OpenFuse 0.9.13 · macOS 交付包

本版把播放器的悬浮控制面板改成短暂出现：打开视频时只闪现约 1 秒就隐藏，移动光标立即出现，静止约 1.5 秒后再次隐藏，光标移出画面则立即隐藏；暂停时面板同样会隐藏，面板隐藏时光标一起隐藏。做法对齐 Infuse，悬停面板、字幕弹层、拖动时间轴和键盘操作期间仍然保持显示，VoiceOver 运行时不会自动隐藏。[修复与验证记录](../Docs/0.9.13-CHROME-AUTO-HIDE.md)

## 安装

在仓库根目录运行。

```bash
cd delivery
shasum -a 256 -c OpenFuse-macos.zip.sha256
bash install-openfuse-macos.sh --app OpenFuse-macos.zip
```

完整说明见 [INSTALL.md](INSTALL.md)。

## 交付文件

| 路径 | 说明 |
| --- | --- |
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.9.13`，构建提交为 `809e72c`。 |
| `OpenFuse-macos.zip.sha256` | `9f36df5abd907e2ffd4f29a2ac73130a1bc458bc3bc6dad0f4d01f052dc9347c` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.9.13 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
