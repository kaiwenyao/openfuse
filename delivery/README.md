# OpenFuse 0.9.9 · macOS 交付包

本版修复 WebDAV 季详情页海报和剧集图长期空白的问题：资料解析失败不再缓存 24 小时，季页面有失败提示与重试，目录海报、NFO 相对海报、集号依次回退；全 App 图片改用统一加载器（缓存、超时、重试、降采样、WebDAV 鉴权）。[PR #5](https://github.com/kaiwenyao/openfuse/pull/5)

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.9.9`，构建提交为 `3fa7720`。 |
| `OpenFuse-macos.zip.sha256` | `fb7e95d1255eaeb006a87ce40b03f9723c7cf9102fd07ece5ac01d095eda3505` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.9.9 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
