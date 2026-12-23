# OpenFuse 0.11.0 · macOS 交付包

macOS 界面重做，对标 Infuse，全部使用系统原生控件：侧栏列出所有来源，首页改为横向片架，详情页有大图背景，播放器悬浮面板与各种提示、表单统一样式。[记录](../Docs/0.11.0-NATIVE-UI.md)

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.11.0`，构建提交为 `921d81d`。 |
| `OpenFuse-macos.zip.sha256` | `67c8228123ce282a3eddfe731c2b92a61070b55112514e99200887199d3c4976` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.11.0 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
