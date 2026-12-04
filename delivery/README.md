# OpenFuse 0.9.12 · macOS 交付包

本版修复文件页网格里折成两行的标题让卡片错位的问题：像「Fullmetal Alchemist Brotherhood (2009)」这样的长名称曾把自己的缩略图顶上去、把「文件夹」副标题压下来，现在每张卡片都按两行标题占位，同行的缩略图、标题首行和副标题各自在同一条线上；Jellyfin 直连浏览、媒体库海报和 Plex 浏览的卡片同样处理。[修复与验证记录](../Docs/0.9.12-GRID-ALIGNMENT.md)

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.9.12`，构建提交为 `0332bdb`。 |
| `OpenFuse-macos.zip.sha256` | `c7ea6bf1a330023a5da0ce7aea4bedf8586a2403169dffcc38933b735011de19` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.9.12 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
