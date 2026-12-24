<div align="center">

<img src="Platforms/Mobile/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="OpenFuse" width="128">

# OpenFuse

**原生 macOS 视频播放器，直接播放你的 WebDAV 网盘与 Jellyfin / Emby 媒体服务器。**

[![最新版本](https://img.shields.io/github/v/release/kaiwenyao/openfuse?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC&color=f97316)](https://github.com/kaiwenyao/openfuse/releases/latest)
[![平台](https://img.shields.io/badge/macOS-14%2B-111827?logo=apple&logoColor=white)](#系统要求)
[![芯片](https://img.shields.io/badge/Apple%20%E8%8A%AF%E7%89%87-arm64-111827)](#系统要求)
[![播放引擎](https://img.shields.io/badge/%E6%92%AD%E6%94%BE%E5%BC%95%E6%93%8E-libmpv-4b5563)](#致谢与许可)

[下载安装](#安装) · [功能](#功能) · [快捷键](#键盘快捷键) · [更新日志](CHANGELOG.md) · [从源码构建](#从源码构建)

</div>

---

OpenFuse 把分散在网盘、NAS 和媒体服务器里的电影与剧集，整理成一个可以直接打开就看的 Mac 应用。它基于 libmpv 与 VideoToolbox 硬件解码，能直接播放 MKV、HEVC Main 10、HDR10 和 E-AC-3 5.1，并能正确渲染中日双语 ASS 字幕。添加来源后无需任何配置或 API key，即可看到海报、简介和集名，播放进度会自动保存。

## 功能

### 播放

- **少有打不开的格式。** 基于 libmpv，并启用 VideoToolbox 硬件解码。MKV、MP4 等常见封装都能直接播放，包括 HEVC Main 10 片源。
- **HDR10。** 支持 EDR 的显示器上直接输出 HDR，其余显示器自动色调映射到 SDR。
- **多声道音频。** 支持 E-AC-3 5.1 等多声道音轨。可以在播放器里指定音频输出设备，也可以用 AirPlay 投放到其他设备。
- **悬浮控制面板。** 面板可拖动，打开时只闪现约 1 秒就隐藏；移动光标立即出现，静止约 1.5 秒后再次隐藏，光标移出画面则立即隐藏（光标随面板一起隐藏）；暂停时面板与光标保持显示，左键单击画面只唤出面板，按住画面拖动可以移动窗口。传输行是上一集、快退 10 秒、播放、快进 10 秒和下一集，`⇧←` / `⇧→` 在有相邻集时换集。可以调整倍速。悬停进度条可以预览缩略图（Jellyfin 优先使用服务器的 Trickplay 图集）。打开、跳转和缓冲网络视频时会显示实时速度和已加载大小。

### 字幕

- **ASS / SSA / SRT。** 内嵌与外挂字幕都支持。中日双语 ASS 的排版和特效能完整渲染，系统缺字体时自动回退。
- **自动找到外挂字幕。** 同名字幕和 `Subs/` 目录里的字幕会自动列出，并识别简体、繁体、日文等语言标签。
- **字幕时间偏移。** 可以按毫秒提前或延后字幕（快捷键 `Z` / `X`），偏移值按影片和字幕轨分别记住。外挂文本字幕还可以校正帧率差。

### 浏览与媒体库

- **按原始目录浏览。** WebDAV 来源保留网盘原有的文件夹层级，可在网格和列表之间切换，选择会记住。默认不列出字幕、图片等非媒体文件，可以打开「显示其他文件」。季目录有独立的详情页，每一集都有自己的缩略图。
- **Jellyfin / Emby 直连浏览。** 按电影库、剧、季、集浏览，直接使用服务器的标题、海报、集序和音字幕轨。
- **聚合媒体库。** 把多个来源的内容按电影、剧、季、集统一整理，同一部片的多个版本合并在一起。支持搜索，可按类型、观看状态和画质（4K / 1080p / 720p）筛选，也可以手动修正标题、年份、简介和海报，并可开启防剧透。

### 影视资料

- **无需配置。** 依次使用目录里的 NFO 与海报、TVmaze、Wikipedia / Wikidata 和 Bangumi 的公开资料，不需要申请任何 API key。Jellyfin / Emby 直接使用服务器提供的资料。
- **自动下载，离线可看。** 添加来源后在后台下载所有影视的简介、海报和每一集的名称与简介，保存在本机。播放时自动暂停，也可以在设置里关闭。
- **可选资料语言。** 支持跟随系统、简体中文、繁體中文、English、日本語、한국어、Français、Deutsch 和 Español，切换后已打开的页面会立即刷新。单集的标题和简介同样按所选语言补齐（维基百科分集列表、Bangumi），该语言没有时回退英文并在页面上注明。
- **完整简介。** 作品与单集的简介都可以展开阅读全文，不再截断。

### 续播

- **继续观看。** 首页列出最近在看的内容，从上次的位置接着播放，并恢复之前选择的音轨和字幕。
- **自动连播。** 一集播完后，自动播放同目录或同一季的下一集。
- **进度回写服务器。** Jellyfin / Emby 的观看进度会同步回服务器。

## 支持的来源

| 来源 | 浏览方式 | 说明 |
| --- | --- | --- |
| **WebDAV** | 按原始目录浏览 | OpenList / AList（可挂载百度网盘等云盘）、Nextcloud、群晖等 WebDAV 服务。走 Range 分段读取，可以直接拖动进度条 |
| **Jellyfin** | 服务器直连浏览 | 支持多用户切换；优先直接播放，必要时由服务器转码；观看进度回写服务器 |
| **Emby** | 服务器直连浏览 | 复用 Jellyfin 兼容接口，添加方式相同 |
| **本地文件** | 打开文件 / 扫描文件夹 | 支持 `⌘O` 打开单个文件，也可以把多个文件夹加入媒体库 |

Plex 与 SMB 的支持仍在开发中，暂未在界面中提供添加入口。

## 系统要求

- macOS 14 Sonoma 或更高版本
- Apple 芯片 Mac（arm64）
- 安装包自带 libmpv 和全部解码依赖，不需要预先安装 Homebrew 或 mpv

## 安装

复制这一行到「终端」并回车，即可下载并安装最新版本。重复运行同一条命令就是升级：

```bash
curl -fsSL https://github.com/kaiwenyao/openfuse/releases/latest/download/install-openfuse-macos.sh | bash
```

安装脚本会：

- 下载安装包，并在安装前核对 SHA-256 校验值；
- 安装到 `/Applications`，没有写入权限时改装到 `~/Applications`；
- 先备份旧版本，替换失败时自动回滚；
- 默认使用持久的本地签名身份（不需要 Apple Developer 账号），升级后不会反复弹出钥匙串授权。

需要参数时，接在 `bash -s --` 后面，例如 `… | bash -s -- --prefix ~/Applications`；也可以先下载脚本再运行。常用参数：

| 用途 | 命令 |
| --- | --- |
| 离线安装已下载的 ZIP | `bash install-openfuse-macos.sh --app OpenFuse-macos.zip` |
| 安装指定版本 | `bash install-openfuse-macos.sh --release v0.12.0` |
| 安装到其他目录 | `bash install-openfuse-macos.sh --prefix ~/Applications` |
| 卸载（保留来源和观看记录） | `bash install-openfuse-macos.sh --uninstall` |

也可以在 [Releases](https://github.com/kaiwenyao/openfuse/releases/latest) 页面手动下载 `OpenFuse-macos.zip`。完整说明见 [安装文档](Docs/INSTALL.md)。

## 快速上手

1. 打开 OpenFuse，点击侧边栏的 **添加来源**，选择 **WebDAV** 或 **Jellyfin / Emby**。
2. 填写服务器地址和账号。密码保存在 macOS 钥匙串，也可以选择只在本次会话中使用。
3. 在 **文件** 页按目录或服务器媒体库找到想看的片子，点击即可播放。
4. 下次打开时，在 **首页 › 继续观看** 里接着看。需要在多个来源中统一检索时，到 **媒体库** 页面扫描来源。

## 键盘快捷键

| 按键 | 操作 |
| --- | --- |
| `Space` 或在画面上点右键 | 播放 / 暂停 |
| `←` / `→` | 快退 / 快进 10 秒 |
| `⇧←` / `⇧→` | 上一集 / 下一集（没有相邻集时不动作） |
| `↑` / `↓` | 音量 +5 / −5 |
| `Z` / `X` | 字幕提前 / 延后 0.1 秒，加 `⇧` 为 1 秒 |
| 在画面上按住左键拖动 | 移动窗口（全屏时无效） |
| `F` 或 `⌃⌘F` | 进入 / 退出全屏 |
| `Esc` | 退出全屏；不在全屏时关闭播放器 |
| `⌘3` | 最大化窗口（不进入全屏） |
| `⌘0` / `⌘1` / `⌘2` / `⌘4` | 半屏 / 正常 / 双倍大小 / 适合屏幕 |
| `⌘-` / `⌘=` | 缩小 / 放大窗口 |
| `⌃⌘T` | 窗口总在最前 |
| `⇧⌘T` | 跳转到指定时间 |
| `⇧⌘B` | 返回来源 |
| `⌘O` | 打开本地文件 |
| `⌘,` | 打开设置 |

## 隐私与数据

- **凭据只存在本机。** 来源密码和令牌保存在 macOS 登录钥匙串，不会上传到任何地方。
- **不收集使用数据。** OpenFuse 只会连接你添加的来源，以及为了获取影视资料而访问的公开资料站（TVmaze、Wikipedia / Wikidata、Bangumi）。
- **不需要额外系统权限。** 不申请辅助功能、输入监控或屏幕录制权限。
- **本地数据位置。** 来源列表、观看记录和媒体库索引保存在 `~/Library/Application Support/OpenFuse`。升级和卸载都不会删除这些数据。

## 最新版本

**0.12.0**（2026-12-24）：按住左键拖动播放窗口，单击不再暂停；加载网络视频时显示实时速度；打开远程文件夹时不再误点；添加来源后自动下载并缓存全部影视资料；修复字幕延后后消失，新增 `Z` / `X` 快捷键；一行命令安装。详见 [0.12.0 记录](Docs/0.12.0-PLAYBACK-METADATA.md)。

**0.11.0**（2026-12-23）：macOS 界面重做，对标 Infuse，全部使用系统原生控件。macOS 26 及以上是 Liquid Glass 外观；侧栏直接列出所有来源；首页改为横向片架，详情页有大图背景；播放器悬浮面板、音量与缓冲提示、选集列表和各个表单统一成一套样式，面板按钮不再互相重叠。详见 [0.11.0 记录](Docs/0.11.0-NATIVE-UI.md)。

完整的版本记录见 [CHANGELOG.md](CHANGELOG.md)。

## 从源码构建

需要 Xcode 16 或更高版本（Swift 6 工具链），以及 Homebrew。

```bash
brew install mpv
```

```bash
Scripts/build-app.sh
```

```bash
open build/OpenFuse.app
```

- `swift test` 运行核心单元测试。
- `Scripts/install-libsmb2.sh` 是可选步骤，用于编译开发中的 SMB 支持。没有安装 libsmb2 时，构建会自动跳过 SMB。
- `Scripts/package-release.sh` 生成自包含的发布包（`build/OpenFuse-macos.zip`、校验文件和安装脚本），打包时会把 libmpv 及其依赖一并放进 `Contents/Frameworks`。
- `Scripts/run-*.sh` 是各项功能的端到端验收脚本，使用 `Scripts/make_fixtures.sh` 生成的本地测试片和协议夹具运行。

代码结构：

```
Sources/
  OpenFuseApp/     SwiftUI 应用：浏览、媒体库、播放器、设置
  OpenFuseCore/    libmpv 封装、渲染与播放策略
  OpenFuseData/    WebDAV / Jellyfin / Plex / SMB 客户端、SQLite 媒体库、影视资料
  openfuse-probe/  无窗口的播放探针，供验收脚本使用
Tests/             单元测试
Scripts/           构建、打包、安装与验收脚本
Docs/              设计决策、验收记录与开发历史
```

## 文档

| 文档 | 内容 |
| --- | --- |
| [安装说明](Docs/INSTALL.md) | 安装、升级、卸载和签名选项 |
| [更新日志](CHANGELOG.md) | 每个版本的变化 |
| [架构说明](Docs/ARCHITECTURE.md) | 模块划分、播放会话与启动顺序 |
| [引擎选型](Docs/ENGINE-DECISION.md) | 选用 libmpv 而非 AVPlayer 的依据 |
| [开发计划与历史](Docs/ROADMAP.md) | 里程碑、验收记录和技术设计 |
| [第三方组件](Docs/THIRD-PARTY.md) | 依赖清单与许可说明 |

## 致谢与许可

OpenFuse 基于以下开源项目构建：

- [mpv / libmpv](https://mpv.io)：解封装、解码、渲染与音频输出
- [FFmpeg](https://ffmpeg.org)：编解码后端
- [libass](https://github.com/libass/libass)：ASS / SSA 字幕渲染
- [IINA](https://iina.io)：macOS 播放与渲染管线参考了 IINA 的结构，相关文件头保留了来源说明
- [libsmb2](https://github.com/sahlberg/libsmb2)：SMB 协议支持

发布包中包含 GPL 许可的组件（libmpv、FFmpeg 的部分构建、移植自 IINA 的代码）。各组件的版本与许可详见 [THIRD-PARTY.md](Docs/THIRD-PARTY.md)。

OpenFuse 本身不提供、托管或分发任何影视内容，只播放你有权访问的媒体。
