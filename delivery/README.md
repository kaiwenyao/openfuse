# OpenFuse 0.9.15 · macOS 交付包

本版让每一部剧都能读完整简介：所有详情页的总简介可以展开阅读全文；WebDAV 季页的「当前选集」和媒体库的单集条目显示该集的完整简介。单集标题与简介按「设置 › 影视资料」选择的语言补齐（新增中文维基百科等分集列表与 Bangumi 中/日文简介），该语言没有时回退英文并注明。[记录](../Docs/0.9.15-SEASON-OVERVIEWS.md)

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.9.15`，构建提交为 `a0ee20b`。 |
| `OpenFuse-macos.zip.sha256` | `d32470eccb0a387a7ad537645740134b329d78f2eb4c1289e1ef16b5e323662d` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.9.15 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
