# OpenFuse 0.12.3 · macOS 交付包

修复展开简介时电影海报跟随下移，以及无 TMDB key 时《铃芽之旅》等电影海报被 Wikipedia 非自由版权过滤导致缺失的问题。保留 0.12.2 对齐的电视剧级电影详情页与同片多版本选择。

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
| `OpenFuse-macos.zip` | Apple Silicon 自包含应用。版本为 `0.12.3`，构建提交为 `68ddf5b`。 |
| `OpenFuse-macos.zip.sha256` | `a69bdd72a8084457dd1f93bcbae0cb56031cb44ada75203a53ce4c551969cc75` |
| `install-openfuse-macos.sh` | 安装和升级脚本 |
| `TEST-RESULTS.md` | 0.12.3 安装包验收及历史测试结果 |
| `screenshots/`、`recording/`、`evidence/` | 0.9.2 界面改版的历史截图、录屏与运行时报告 |
