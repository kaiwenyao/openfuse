# OpenFuse 0.9.14 · macOS 交付包

本版打磨 macOS 的日常路径：播放器传输行是上一集、快退、播放、快进和下一集，`⇧←` / `⇧→` 只在有相邻集时换集；浏览记住网格或列表，默认藏起字幕和图片等非媒体文件；添加 WebDAV 或 Jellyfin 后直接进入该来源；`⌘,` 打开设置。移除来源前会确认，不会删除服务器上的文件。[记录](../Docs/0.9.14-UX-POLISH.md)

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.9.14`，构建提交为 `339512f`。 |
| `OpenFuse-macos.zip.sha256` | `899d912f37e5d8b846c6dbb2f1f656dd3792accc4b607a76f8ed57ce43df827f` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.9.14 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
