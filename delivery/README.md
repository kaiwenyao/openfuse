# OpenFuse 0.12.2 · macOS 交付包

WebDAV 电影信息页对齐电视剧详情页：大图、片长、类型、评分、简介、演职员、同片多版本选择与多电影逐片资料。保留断线播放修复，以及 0.12 系列的窗口拖动、加载速度、影视资料下载和字幕偏移。

## 安装

联网安装或升级：

```bash
curl -fsSL https://github.com/kaiwenyao/openfuse/releases/latest/download/install-openfuse-macos.sh | bash
```

离线安装，在仓库根目录运行：

```bash
cd delivery
shasum -a 256 -c OpenFuse-macos.zip.sha256
bash install-openfuse-macos.sh --app OpenFuse-macos.zip
```

完整说明见 [INSTALL.md](INSTALL.md)。

## 交付文件

| 路径 | 说明 |
| --- | --- |
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.12.2`，构建提交为 `2bb8e8c`。 |
| `OpenFuse-macos.zip.sha256` | `518a0d072ca09558d246a368b10e8808f6d7e2680b6a9487d429d4c93df0b2a7` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.12.2 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
