# OpenFuse 0.9.11 · macOS 交付包

本版修复 WebDAV 季详情页每一集都显示同一张作品海报：卡片按 Jellyfin 的顺序取图（同目录同名图 / `<文件名>-thumb.jpg` → 资料站剧照 → 从视频 10% 处截取的画面 → 作品海报 → 集号），截图由 App 完成并缓存在磁盘；首页「继续观看」卡片统一为 16:9，竖版海报不再撑高卡片，WebDAV 记录优先显示截取的剧集画面。[修复与验证记录](../Docs/0.9.11-EPISODE-THUMBS.md)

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.9.11`，构建提交为 `2f54457`。 |
| `OpenFuse-macos.zip.sha256` | `736a4d3d1c2a8db69521f2f3af8d506df66dd4d995947dcb7f0fbe7047568fd2` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.9.11 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
