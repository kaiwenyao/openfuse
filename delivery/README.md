# OpenFuse 0.9.10 · macOS 交付包

本版新增「设置 › 影视资料」资料语言（跟随系统 / 简体中文 / 繁體中文 / English / 日本語 / 한국어 / Français / Deutsch / Español）：简介、标题和集名的语种不再取决于 macOS 首选语言，切换后已打开的目录即时重新获取；简介语言与所选不一致时页面提示。[修复与验证记录](../Docs/0.9.10-METADATA-LANGUAGE.md)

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.9.10`，构建提交为 `2df3e17`。 |
| `OpenFuse-macos.zip.sha256` | `ccc1cf0e2637ca061099d62bf4da65fd505b2001760cfcb51e4db3cc9207fc22` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.9.10 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
