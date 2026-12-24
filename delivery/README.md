# OpenFuse 0.12.0 · macOS 交付包

按住左键拖动播放窗口，加载时显示实时速度，打开远程文件夹不再误点，自动下载并缓存影视资料，修复字幕偏移，一行命令安装。[记录](../Docs/0.12.0-PLAYBACK-METADATA.md)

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.12.0`，构建提交为 `148c355`。 |
| `OpenFuse-macos.zip.sha256` | `9eb9a3f8babcc880b26f68562a30c3a4a3d572d66f4963f147a6c5c686c006b9` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.12.0 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
