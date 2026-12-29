# OpenFuse macOS 交付验证

## 0.12.3 海报回退与简介展开

- 构建提交 `68ddf5b`，Apple Silicon，验证环境为 macOS 27.3.1。
- `swift test` 350 项，0 失败，2 项实网用例按设计跳过；`run-season-overviews` 通过。
- 在 **ZIP 解包后的发布包应用** 上运行 `Scripts/run-movie-detail.sh`（`OPENFUSE_MOVIE_DETAIL_APP` 指向解包应用、`OPENFUSE_SKIP_BUILD=1`）全绿：
  - 像素级断言：展开前海报色块边界框 `[496,144,915,773]`，展开完整简介后仍为 `[496,144,915,773]`（263,732 像素一致），海报与上方控件零位移。
  - Wikipedia 非自由海报路径（无 TMDB/OMDb key，fixture 模拟 MediaWiki 仅在 `pilicense=any` 时返回海报）：`matchState == "matched"`，`posterURL` 非空，海报图片写入 `ImageCache` 且截图实测渲染 259,829 个海报像素。
  - 同片双版本选择与实际起播 2160p、多电影目录等原有断言继续通过。
- **真实线上资料实测**：无 TMDB key 打开本地 WebDAV 的 `Suzume (2022)`，App 直连 zh.wikipedia 与 `upload.wikimedia.org` 返回官方海报 URL、`matchState == "matched"`，实窗截图确认官方海报正常显示。
- ZIP 完整性、SHA-256、`codesign --verify --deep --strict`、无 Homebrew 依赖、离线安装到临时目录（`--no-launch --sign adhoc`）均通过。
- 未验证：真实 OpenList 账号（海报与页面验证在本地 WebDAV 服务器上进行，公开海报链路使用真实线上 zh.wikipedia / Wikimedia）。
- SHA-256 为 `a69bdd72a8084457dd1f93bcbae0cb56031cb44ada75203a53ce4c551969cc75`。

## 0.12.2 电影信息页

- 构建提交 `2bb8e8c`，Apple Silicon，验证环境为 macOS 27.3.1。
- `swift test` 347 项，0 失败，2 项实网用例按设计跳过。
- 在 **ZIP 解包后的发布包应用** 上运行 `Scripts/run-movie-detail.sh`（`OPENFUSE_MOVIE_DETAIL_APP` 指向解包应用、`OPENFUSE_SKIP_BUILD=1`）：单影片详情（含 `Subs/` 子目录、长简介展开、片长/类型/上映日期/多源评分/导演与演员）、同片双版本归并、第 2 版本选择与真实起播 2160p 文件、多电影目录逐片资料页，全部 PASS；实窗截图已目视检查。
- `run-season-overviews`、`run-webdav-metadata`、`run-ux-polish` 均通过。字幕偏移与同文件夹选集段在超时前通过；不带模态 sheet 的 GoT / 进击的巨人 / 电影 / 无 key 目录资料回退断言通过。
- 既有 `run-three-features.sh` 在 `OPENFUSE_SHOW_METADATA_DETAIL=1` 打开 SwiftUI sheet 后未响应 `--quit-after 10` 退出（该 sheet 与退出代码本轮未改；运行 20 分钟后由外层超时终止）。
- ZIP 完整性、SHA-256、`codesign --verify --deep --strict`、无指向 `/opt/homebrew` 或 `/usr/local` 的动态库依赖、离线安装到临时目录（`--no-launch --sign adhoc`）均通过。
- 未验证：真实 OpenList 与真实 TMDB/OMDb 在线账户（本轮使用本地 WebDAV 与本地 TMDB/OMDb fixture）。
- SHA-256 为 `518a0d072ca09558d246a368b10e8808f6d7e2680b6a9487d429d4c93df0b2a7`。

## 0.12.1 断线处理

- 构建提交 `8498904`，Apple Silicon，验证环境为 macOS 27.3。
- `swift test` 344 项，0 失败，2 项实网用例按设计跳过。
- 发布包内的应用通过 `run-stream-drop`：断线后停在本集、不标已看、保留进度；重试从断点继续；服务器仍不可用时可再次重试；正常播完标为已看并播放下一集。`run-loading-speed`、`run-subtitle-offset`、`run-folder-blocking` 同时通过。
- ZIP 完整性、SHA-256、管道安装到临时目录、`codesign --verify --deep --strict` 通过，没有指向 Homebrew 的依赖。
- 未验证：Plex 与 SMB 断线。
- SHA-256 为 `2bb6700d2f07cbabec68fc6b2d496cd0f0c44bd1c1c8964f56bc1012f11d0cc2`。

## 0.12.0 播放操作、加载反馈与影视资料

- 构建提交 `148c355`，Apple Silicon，验证环境为 macOS 27.3。
- `swift test` 336 项，0 失败，2 项实网用例按设计跳过。
- 合并后的构建通过 `run-folder-blocking`（24 项）、`run-subtitle-offset`、`run-loading-speed`（限速 293 KB/s，显示 274–284 KB/s）、`run-webdav-browser`、`run-season-overviews`。
- 用真实鼠标拖动播放窗口：窗口位移与指针一致，视频继续播放；单击只唤出面板，右键暂停。
- 影视资料：本地夹具端到端通过——添加来源后中途退出，重启自动续传；关闭全部服务器后重启，简介与集名仍在；播放时不查询其他影片；101 部作品的来源中途停止后不再有请求，重启后继续；下载中移除来源后 3 秒内索引、资料和缓存清零。
- ZIP 完整性、SHA-256 通过；`cat install-openfuse-macos.sh | bash -s -- …` 管道安装到临时目录成功，截断的脚本不会执行任何步骤；`codesign --verify --deep --strict` 通过，没有指向 Homebrew 的依赖，最低 14.0、SDK 27.3；安装后的应用能播放本地样片并选中简体字幕。
- 未验证：macOS 14 / 15 / 26 实机；真实 Jellyfin / Plex / SMB 服务器与真实公开资料站；多显示器与窗口贴边；真实蓝光 PGS 字幕。
- SHA-256 为 `9eb9a3f8babcc880b26f68562a30c3a4a3d572d66f4963f147a6c5c686c006b9`。

## 0.11.0 原生界面

- 构建提交 `921d81d`，Apple Silicon，验证环境为 macOS 27.3。
- `swift test` 262 项，0 失败，2 项实网用例按设计跳过。验收脚本的逐项结果（含失败项）见 [记录](../Docs/0.11.0-NATIVE-UI.md)。
- ZIP 完整性、SHA-256、安装脚本语法检查通过；可执行文件和 51 个内置动态库没有指向 Homebrew 的依赖；可执行文件标记为最低 14.0、SDK 27.3。
- 离线安装到临时目录（`--no-launch --sign adhoc`）成功，`codesign --verify --deep --strict` 通过。解包应用能打开首页，并播放本地 HEVC MKV 样片到 4.75 秒，字幕正常。
- 未验证：macOS 14 / 15 / 26 实机。内置动态库多数标记为最低 macOS 26 / 27（0.9.15 安装包相同）。
- SHA-256 为 `67c8228123ce282a3eddfe731c2b92a61070b55112514e99200887199d3c4976`。

## 0.9.15 单集简介

- 构建提交 `a0ee20b`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 256 项（原有 227 项，新增 `WikipediaEpisodeList` 13 项、`EpisodeMetadataMerge` 14 项、缓存版本 1 项），0 失败，2 项实网用例按设计跳过；发布前以 `OPENFUSE_LIVE_METADATA=1` 实际执行两项实网用例均通过（30 s）：zh-Hans《Person of Interest》S01 23 集、S02 22 集全部中文集名与简介，en / ko 为 TVmaze 英文，ja《Yosuga no Sora》为 Bangumi 日文。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过，`otool -L` 检查可执行文件和 51 个内置动态库，没有指向 Homebrew 的依赖。
- 新增 `Scripts/run-season-overviews.sh` 通过（35 项）：本地 WebDAV 两部剧三季 + `Tools/public_metadata_fixture.py` 冒充 TVmaze / zh.wikipedia / Bangumi，六次运行——zh-Hans S01：E01/E02 中文集名与简介（繁体「開端」转「开端」），E03「审判」中文集名、英文简介并记为 `en`，剧照未动；选中第一张卡后「当前选集」显示该集中文简介；291 字的总简介由 `OPENFUSE_EXPAND_OVERVIEW` 展开。S02 走同一路径两集均中文。无列表剧在 zh-Hans 下保持英文并记为 `en`，页面提示「暂无简体中文简介，显示 English 资料」。en 保持 TVmaze 英文并展开长简介。重进 S01：五个缓存文件均带 `resolverVersion: 2`，TVmaze 搜索次数 4 → 4，缓存条目仍含中文简介。zh-Hant 保持繁体「開端」。截图 `screenshots/26-season-overview-expanded.png`、`27-season-english-fallback.png`、`28-season-english.png`。
- 解包应用（`/tmp` 下离线安装的副本）连接同一夹具打开 S01：E01 中文、E03 英文回退，选中第三张卡显示其简介，总简介展开——与开发构建一致。
- 回归：`run-webdav-browser.sh`、`run-webdav-metadata.sh`、`run-grid-alignment.sh`、`run-episode-thumbs.sh`、`run-image-loading.sh`、`run-jellyfin-macos.sh` 通过。`run-library-acceptance.sh`（「jellyfin movie versions missing」）与 `run-plex-browser.sh`（「plex detail subtitle plex-stream:401:2」「plex external subtitle missing」）在未改动的基线 `e25324a` 上失败项相同，为既有问题（见 0.9.12 / 0.9.14）。
- 离线安装 `--app OpenFuse-macos.zip --prefix /tmp/openfuse-install-0915 --no-launch --sign adhoc`：成功，版本 `0.9.15`（`a0ee20b`），`codesign --verify --deep --strict` 通过，临时目录已删除。`releases/latest/download` 的三个文件与本地一致。
- 未验证：没有在真实 OpenList → 百度网盘目录上重新截图（资料部分由本地夹具提供，浏览与资料路径相同）；法语信息框布局只在合成样本上验证了带 Synopsis 子节的读取；「展开 / 收起」按钮本身的鼠标点击需手动看一眼（验收用 `OPENFUSE_EXPAND_OVERVIEW` 触发同一状态）。
- SHA-256 为 `d32470eccb0a387a7ad537645740134b329d78f2eb4c1289e1ef16b5e323662d`。

## 0.9.14 体验打磨

- 构建提交 `339512f`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 227 项（原有 213 项，新增 `PlayerKeyAction` 10 项、`BrowserEntryVisibility` 4 项），0 失败，1 项实网用例按设计跳过。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过，`otool -L` 检查可执行文件和 51 个内置动态库，没有指向 Homebrew 的依赖。
- 新增 `Scripts/run-ux-polish.sh` 通过：季目录第一集 `canPlayNextEpisode=true`、`canPlayPreviousEpisode=false`；`⇧→` 打开下一集；单文件 `⇧→` 后文件不变、进度停在约 3.7 秒；6 个目录条目默认可见 2 个，打开「显示其他文件」后可见 6 个，列表布局被记住；添加 WebDAV / Jellyfin 后路由为 `browser` / `jellyfinBrowser`；Esc 关闭添加来源表单。截图 `screenshots/19-transport.png`、`20-browser-hidden.png`、`21-list-hover.png`、`22-grid-hover.png`、`23-empty-home.png`、`24-empty-library.png`、`25-about.png`。
- 解包应用播放本地 HEVC MKV 样片：约 4 秒处报告位置 3.5 秒、`videoSync` 为 `audio`。
- 回归：`run-grid-alignment.sh`、`run-webdav-browser.sh` 通过。`run-chrome-auto-hide.sh`、`run-player-interactions.sh`、`run-episode-switch-pause.sh`、`run-jellyfin-macos.sh` 需要 System Events 投递按键或移动指针，当前环境不允许（osascript 1002），脚本在投递处退出。`run-library-acceptance.sh` 的版本数量断言在内容指纹去重之后已经对不上，Jellyfin 扫描也不再单独请求 PlaybackInfo，与这次界面改动无关。
- 离线安装 `--app OpenFuse-macos.zip --prefix /tmp/openfuse-install-0914 --no-launch --sign adhoc`：成功，版本 `0.9.14`（`339512f`），`codesign --verify --deep --strict` 通过，临时目录已删除。
- 未验证：卡片悬停的动画和「减少动态效果」需要手动看一眼；真实来源（OpenList / Jellyfin）没有重跑。
- SHA-256 为 `899d912f37e5d8b846c6dbb2f1f656dd3792accc4b607a76f8ed57ce43df827f`。

## 0.9.13 播放悬浮窗快速隐藏

- 构建提交 `809e72c`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 213 项，0 失败，1 项实网用例按设计跳过（本轮是播放器交互改动，`PlayerModel` 在 App target 里，未新增单测）。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过，`otool -L` 检查可执行文件和 51 个内置动态库，没有指向 Homebrew 的依赖。
- 新增 `Scripts/run-chrome-auto-hide.sh`：不带 `OPENFUSE_FORCE_CONTROLS`，用应用自己的时间线（`OPENFUSE_DEBUG_TIMELINE=1`）量间隔，用真实 CGEvent 移动鼠标并读回指针位置。交付构建上六段全部通过：打开后 1.00 秒隐藏；鼠标移入画面立即出现、静止 1.50 秒后隐藏；窗口内连续移动 6 次显示、途中不闪退；鼠标移出画面 0.15 秒内隐藏；右键暂停后 1.50 秒隐藏（报告 `paused=true`、`showControls=false`）；光标停在面板上 5 秒仍 `showControls=true`、`chromeHolds=["panel-hover"]`。开发构建上连续三次通过，数值相同（移出画面 0.08–0.09 秒）。截图 `screenshots/16-chrome-open-1s.png`、`17-chrome-hidden.png`、`18-chrome-pointer-back.png`。
- 解包应用播放本地 HEVC MKV 样片：4.75 秒处报告位置 4.750 秒、`videoSync` 为 `audio`；时间线为初始闪现 1.00 秒后隐藏，鼠标移入后出现、1.50 秒后再次隐藏。
- 回归：`run-player-interactions.sh`、`run-episode-switch-pause.sh` 通过。`run-player-ui.sh` 失败（菜单条 YAVG=16）与 `run-thumbnail-preview.sh` 的本地 / 全屏悬停三处失败，在 `main`（`e60128e`）上逐字相同：两个脚本仍按 0.9.2 之前的底栏位置取样，与本次改动无关。
- 离线安装 `--app OpenFuse-macos.zip --prefix /tmp/openfuse-install-0913 --no-launch --sign adhoc`：成功，版本 `0.9.13`，`codesign --verify --deep --strict` 通过，临时目录已删除。
- 未验证：光标隐藏的视觉效果和 VoiceOver 运行时的实际表现需要手动确认（验收环境没有屏幕录制权限，`screencapture` 取不到带光标的画面）；真实来源（OpenList / Jellyfin）没有重跑。
- SHA-256 为 `9f36df5abd907e2ffd4f29a2ac73130a1bc458bc3bc6dad0f4d01f052dc9347c`。

## 0.9.12 网格卡片对齐

- 构建提交 `0332bdb`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 213 项，0 失败，1 项实网用例按设计跳过（本轮为纯布局改动，未新增单测）。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过，`otool -L` 检查可执行文件和 51 个内置动态库，没有指向 Homebrew 的依赖。
- 解包应用播放本地 HEVC MKV 样片：3 秒处报告位置 3.042 秒、`videoSync` 为 `audio`，生成 2360 × 1520 截图。
- 新增 `Scripts/run-grid-alignment.sh`：夹具根目录混放三个短名与两个两行长名文件夹，打开根目录截图并逐行测量。修复前三张短名卡片的缩略图为 278–519 行、长名卡片为 293–534（相差 15 px），副标题 596 vs 611；修复后四张卡片的缩略图均为 278–519、标题首行 540、副标题 611。截图 `screenshots/14-grid-alignment-before.png`、`15-grid-alignment-after.png`。
- 解包应用连接同一夹具、打开同一根目录截图，测量结果与开发构建相同（278–519 / 540 / 611）。
- Jellyfin 直连浏览（`--jellyfin-browse`）、媒体库海报（`--home --sidebar library`）和 Plex 浏览（`run-plex-browser.sh` 的 `section.png`）网格截图无回归。
- 回归：`run-webdav-browser.sh` 通过。`run-plex-browser.sh` 四张截图齐全，但播放阶段的「外挂简体字幕」断言失败（`selectedSubtitle` 为 `plex-stream:401:2`）；用修复前的代码重跑结果相同，是既有问题，与本次改动无关。
- 离线安装 `--app OpenFuse-macos.zip --prefix /tmp/openfuse-install-0912 --no-launch --sign adhoc`：成功，版本 `0.9.12`，`codesign --verify --deep --strict` 通过。
- 未验证：真实来源（OpenList → 百度网盘）没有重新截图，开发构建读取 Keychain 会被授权对话框挡住；夹具使用了与问题截图相同的四个文件夹名。
- SHA-256 为 `c7ea6bf1a330023a5da0ce7aea4bedf8586a2403169dffcc38933b735011de19`。

## 0.9.11 每集缩略图与首页排版

- 构建提交 `2f54457`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 213 项（207 项原有 + 6 项新增），0 失败，1 项实网用例按设计跳过。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过，`otool -L` 检查可执行文件和 51 个内置动态库，没有指向 Homebrew 的依赖。
- 解包应用播放本地 HEVC MKV 样片：3 秒处报告位置 2.333 秒、`videoSync` 为 `audio`，生成 2360 × 1520 截图。
- 开发构建上的 `Scripts/run-episode-thumbs.sh` 全部通过：离线资料下 `示例剧.S01E01-thumb.jpg` 直接显示且不截图，S01E02 / S01E03 各截图一次（140 / 298 ms），4 KB 的假 `.mkv` 截图失败后回退作品海报，二次进入两张帧全部命中磁盘；首页一条 WebDAV 记录从磁盘命中同一帧，逐像素比较两张卡片顶边和底边相同。
- 真实 OpenList → 百度网盘来源《Yosuga no Sora》Season 01：可见 7 张卡片各不相同，均为各集 10% 处画面，截图耗时 4.6–22.8 秒（串行，网盘限速），之后读磁盘；首页用本机播放记录截图，4 张卡片同为 16:9、顶边对齐，Yosuga no Sora 卡片显示截取的剧集画面。
- 回归：`run-image-loading.sh` 通过；`run-thumbnail-preview.sh` 的 WebDAV 悬停、磁盘缓存与基准通过，本地 / 全屏两段合成悬停与 `main` 结果相同（均未触发）。
- 离线安装 `--app OpenFuse-macos.zip --prefix /tmp/openfuse-install-0911 --no-launch --sign adhoc`：成功，版本 `0.9.11`，`codesign --verify --deep --strict` 通过，临时目录已删除。
- 未验证：真实来源「第二次进入命中磁盘」的截图（开发构建读取 Keychain 被授权对话框挡住，该路径由验收脚本覆盖）；开发构建读不到 Jellyfin token，首页截图里 Jellyfin 记录没有服务器图片；不可 seek 的流改取第 10 秒的逻辑没有实测。
- SHA-256 为 `736a4d3d1c2a8db69521f2f3af8d506df66dd4d995947dcb7f0fbe7047568fd2`。

## 0.9.10 影视资料语言设置

- 构建提交 `2df3e17`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 207 项（194 项原有 + 13 项新增），0 失败，1 项实网用例按设计跳过；单独以 `OPENFUSE_LIVE_METADATA=1` 运行该用例通过。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过，`otool -L` 检查可执行文件和 51 个内置动态库，没有指向 Homebrew 的依赖。
- 解包应用播放本地 MP4 样片：3 秒处报告位置 2.458 秒、`videoSync` 为 `audio`，生成 2360 × 1520 截图。
- 解包应用连接本地 WebDAV 夹具（`Shows/Yosuga no Sora/Season 01` 下两个占位 mkv，无 NFO，资料全部来自真实 Wikipedia / Bangumi），语言值用参数域 `-openfuse.metadataLanguage` 注入：`zh-Hans` 下 `metadata.json` 为「缘之空」、`overviewLanguage: zh-Hans`、简介来自 Bangumi 中文摘要、集名「悠远的记忆」「瑛好难为情」，页面无提示行；`en` 下为 `Yosuga no Sora` / `en`；`ko` 下 `overviewLanguage: en`，英文简介下方显示「暂无한국어简介，显示 English 资料」。隔离目录的 `MetadataCache/` 同时存在 `-en-`、`-ko-`、`-zh-Hans-` 三个条目。
- 离线安装 `--app OpenFuse-macos.zip --prefix /tmp/openfuse-install-0910 --no-launch --sign adhoc`：成功，版本 `0.9.10`，`codesign --verify --deep --strict` 通过，临时目录已删除。
- 未验证：没有在真实 OpenList 上操作；设置里的 Picker 没有用鼠标点选（语言值与设置界面写入同一个 `UserDefaults` 键）。
- SHA-256 为 `ccc1cf0e2637ca061099d62bf4da65fd505b2001760cfcb51e4db3cc9207fc22`。

## 0.9.9 资料图片优化

- 构建提交 `3fa7720`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 194 项（182 项原有 + 12 项新增）。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过，`otool -L` 未发现指向 Homebrew 的依赖。
- 在解包后的发布应用上重跑 `Scripts/run-image-loading.sh` 的五轮：季详情页海报来自 NFO 相对路径 `poster.jpg`（WebDAV 鉴权下载，约 54 ms），两集剧集图来自 TMDB 夹具；二次进入三张图全部命中磁盘；离线时 `metadata.json` 为 `networkFailure` 且 `MetadataCache` 不落盘，页面显示失败提示与「重试」，NFO 海报仍在，剧集卡回退到作品海报；恢复在线后同一目录重新解析为 `matched`；`tvshow.nfo` 指向不存在的图片时 404 不重试，海报为纯色占位，剧集卡显示集号。
- 回归：`run-webdav-metadata.sh`、`run-close-return-route.sh` 通过。`run-plex-browser.sh` 在 `main` 与本版失败项相同（Plex 字幕选择），与本轮无关。
- 未验证：没有在真实 OpenList 上重跑截图里的目录；Jellyfin / Plex 真实服务器的图片只验证了代码路径。
- SHA-256 为 `fb7e95d1255eaeb006a87ce40b03f9723c7cf9102fd07ece5ac01d095eda3505`。

## 0.9.8 Jellyfin 添加入口

- 构建提交 `1934829`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 182 项。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过，`otool -L` 未发现指向 Homebrew 的依赖。
- 开发构建的独立副本（单独的 bundle id 和支持目录）从没有任何来源的状态打开「添加 Jellyfin」表单，登录本地 Jellyfin 夹具后写入 `jellyfin-sources.json`，文件页出现 Jellyfin 区块，区块里的「添加」仍能打开同一表单。
- 解包应用以 `--show-add-jellyfin` 启动后显示「添加 Jellyfin」表单；播放本地 HEVC Main 10 MKV，生成播放器截图，报告播放位置为 2.67 秒。
- 未验证：没有在测试中实际点开「添加来源」菜单。后台控制不能打开弹出菜单，全屏控制的授权请求没有得到回应。
- SHA-256 为 `053cca0aab291115bf1bd97b90edc434c7f88cb828a2f16149c98c7444f7e19f`。

## 0.9.7 应用图标

- 构建提交 `0a98d64`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 182 项。ZIP 完整性、SHA-256、解包应用签名及安装脚本语法检查均通过。
- 解包应用的 `Info.plist` 指向 `AppIcon.icns`。图标资源与源码一致，包含 16×16 到 1024×1024 像素的图像。
- 解包后播放本地 HEVC Main 10 MKV，生成播放器截图，报告播放位置为 3.79 秒。
- iOS 模拟器构建成功，确认应用包内包含 iPhone 和 iPad 的图标资源。
- SHA-256 为 `69a016f4fc7ea88890171e53d763a2eb7d53388cafe44d3129737cb055721920`。

## 0.9.6 功能问题修复

- 构建提交 `7d3ce6b`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 182 项。ZIP 完整性、SHA-256、解包应用完整签名和安装脚本 Bash 语法均通过检查；可执行文件和内置动态库没有 `/opt/homebrew` 依赖。
- 从 ZIP 解包启动并播放本地 MKV，报告位置 2.5 秒、`videoSync` 为 `audio`。
- 对发布构建运行 `Scripts/run-close-return-route.sh`：续播后关闭、本地文件关闭、加载中取消、失败后重试四种情况全部通过。
- iOS 两项只验证了构建，未在模拟器上运行。
- SHA-256 为 `bbd2bcf4bfdf25ce12b4e6bf6f2283c31966b5f0df4722b99d8837d0dee1c8f4`。

## 0.9.5 播放时切换应用

- 构建提交 `cc6e753`，Apple Silicon，验证环境为 macOS 27.2.1。ZIP 内置 libmpv 的目标系统版本为 macOS 27.2。
- `swift test` 通过 160 项。ZIP 完整性、SHA-256、解包应用完整签名和安装脚本 Bash 语法均通过检查。核对了应用版本、构建提交以及可执行文件和内置动态库的依赖路径。
- 从 ZIP 解包启动并播放本地 MKV，位置从 3.92 秒推进到 6.92 秒，生成 2360 × 1520 的播放器截图。运行日志确认加载内置 libmpv。两份播放报告的 `videoSync` 均为 `audio`，`videoTimingOffset` 均为 `0`。
- 切换应用的性能数据沿用 PR 的实测记录，本轮发布验收验证了打包后的播放。屏幕动画的长帧和显示耗时仍待直接量测。[修复与验证记录](../Docs/MACOS-CMD-TAB-FIX.md)
- SHA-256 为 `7a8bc13f0278e8b428e8d7f53c1e1c1424ec6974981ec59393ffccfed9933bf0`。

## 0.9.4 字幕偏移

- 构建提交 `cc5f929`，Apple Silicon，验证环境为 macOS 27.2.1。
- `swift test` 通过 145 项，0 失败。
- 安装包通过 ZIP 完整性、SHA-256、解压后的应用签名校验。安装脚本通过 Bash 语法检查。
- 解压的应用使用首条字幕始于 5.000 秒的样片实测。暂停于 5.02 秒时，零偏移显示字幕，设置 `0.04` 秒后字幕隐藏且摘要显示「延后 0.04 秒」。重开影片保留偏移。设置 `-0.1` 秒后，4.95 秒处的字幕可见。
- SHA-256 为 `6df75de9953503b1c78f0e6133130469f5a651c8eda4fec0d6649c28f7d2cb43`。

## 0.9.3 交付概况

基线：`0.9.2`（`d6268ee`）。本轮修复「换集后右键/空格无法暂停」，在同一台 Mac 上完成构建、真实输入交互与安装包验收。下方 `## 0.9.3` 是本轮证据；`## 1`–`## 7` 保留 0.9.2 界面改版的历史验收记录。

- 机器：MacBook（arm64），macOS 27.2.1（26B131），Xcode 27.2，屏幕 1512 × 982 pt
- 应用：`build/OpenFuse.app`，版本 `0.9.3`，`OpenFuseCommit=1bb47d0`
- 安装包：`delivery/OpenFuse-macos.zip`、`delivery/OpenFuse-macos.zip.sha256`、`delivery/install-openfuse-macos.sh`
- SHA-256：`4f901226225cd7b20a94869c1c4bad63f6d20721c1926f34e221d7ee67fcf1f0`

## 0.9.3 换集后暂停修复验收

### 缺陷复现（修复前）

| 场景 | `file` | `paused` | `userPaused` |
| --- | --- | --- | --- |
| 不换集 + 空格 | `openfuse-fixture.mkv` | `true` | `true` |
| 选集面板换到 `video.mkv` + 空格 | `video.mkv` | `false` | `false` |
| 选集面板换到 `video.mkv` + 右键 | `video.mkv` | `false` | `false` |

`OPENFUSE_DEBUG_HITS=1` 右键监视器打印 `captured=openfuse-fixture.mkv current=video.mkv`，`NSApp.keyWindow?.firstResponder` 为窗口本身（非 `NSTextView`），确认是闭包捕获旧 `PlayerModel` 而非焦点/窗口判断。SwiftUI `onChange` 的 action 闭包同样捕获旧视图值，重绑无效。

### 回归脚本

`Scripts/run-episode-switch-pause.sh`（`build/episode-switch-pause/*/report.json`）：

```text
ok   no-switch-space: space pauses after switch: True
ok   no-switch-right: right pauses after switch: True
ok   folder-switch-space: episode on screen: video.mkv
ok   folder-switch-space: space pauses after switch: True
ok   folder-switch-right: right pauses after switch: True
ok   direct-switch-space: space pauses after switch: True
ok   folder-switch-volume: ↓ reaches the new engine: 95
ok   folder-switch-volume: mpv volume of new engine follows: 95.000000
PASS: right-click / space / volume keys follow episode switches
```

- `swift test`：136 个测试，0 失败。
- `Scripts/run-player-interactions.sh`：PASS（音量键、视频/黑边/控制栏/全屏右键、两次右键恢复、缓冲中暂停）。

### 安装包

- `unzip -t` 无错误；`shasum -a 256 -c OpenFuse-macos.zip.sha256` → `OK`。
- `codesign --verify --deep --strict` 通过；`otool -L` 无 `/opt/homebrew` 依赖。
- 打包后自包含应用实机换集 + 空格：`paused=true`、`userPaused=true`、`mpv v0.42.0`。
- 离线安装 `--prefix /tmp/openfuse-install-093 --no-launch --sign adhoc`：成功，版本 `0.9.3 (1bb47d0)`。

## 1. 交付内容（0.9.2 历史）

### 截图（`delivery/screenshots/`）

| 文件 | 内容 |
| --- | --- |
| `00-before-player-0.9.1.png` | 改动前 0.9.1 播放器：980 pt 宽底栏、205 pt 固定容器、上下大面积黑渐变，标题显示完整文件名并遮挡字幕 |
| `01-player-normal.png` | 0.9.2 普通窗口：顶部居中 560 × 94 pt 悬浮面板，两行布局，字幕区不被遮挡 |
| `02-player-320.png` | 320 pt 小窗：面板收缩至 304 pt，保留播放、时间轴和字幕入口 |
| `03-player-fullscreen.png` | 原生全屏：面板仍在顶部中央（1512 pt 宽容器内原点 476, 64） |
| `04-player-hidden.png` | 播放中空闲自动淡出：面板和标题条均隐藏，画面与字幕完整 |
| `05-player-subtitle-menu.png` | 字幕弹层：整行选轨、当前轨勾选、悬停高亮、字幕偏移与输入入口 |
| `06-webdav-grid.png` | WebDAV 网格：`100% 测试`、`Attack on Titan (2013)`、`Death Note (2006)`、`Fargo (2014)`、`Show 100%25`、`中文 剧集 (2020)` |
| `07-webdav-list.png` | 同一目录的列表视图，文件夹标题规则与网格一致 |
| `08-webdav-fargo-season-card.png` | 点击 Fargo 后：面包屑增加 `Fargo (2014)`，卡片只显示 `Season 01` |
| `09-webdav-season-page.png` | 进入 `Season 01` 后的单季页，当前选集路径保留完整 `entry.path` |
| `10-player-drag-hover.png` | 面板拖到画面中部后悬停时间轴：缩略图向**上**展开 |
| `11-player-reduce-transparency.png` | 系统「减少透明度」开启时，面板切换为不透明深色表面 |
| `12-player-return-season.png` | 从播放器退出后回到原季 `Season 01`，`当前选集` 仍为 S01E01 |
| `13-playback-info.png` | 「播放信息」：完整文件名、来源、AirPlay、音轨、字幕、速度、时长、视频/音频编码、分辨率、缓存和会话日志 |

### 录屏（`delivery/recording/panel-interaction.mp4`）

8 fps，18.9 秒，H.264。连续展示：

1. 按住面板顶部空白拖动条，把面板从顶部拖到画面中部；
2. 鼠标移到时间轴上，缩略图预览随面板位置改为向上展开；
3. 打开字幕菜单（弹层在面板下方），字幕偏移从「同步（0 秒）」变为「延后 0.1 秒」，底部出现偏移提示；
4. 字幕弹层关闭后鼠标移开，面板在空闲后淡出，视频与双语 ASS 字幕继续正常显示。

### 测试证据（`delivery/evidence/`）

每个 `*report.json` 都是应用自己写出的运行报告，包含 `headingTitle`、`showControls`、`chromeHolds`、`panelOrigin`、`panelSize`、`panelContainer`、`subDelay`、`paused` 等字段。

- `volume-drag-report.json`：拖动音量后 `volume=95`，`panelOrigin={310,64}`（面板没有被误拖）
- `timeline-drag-report.json`：拖动时间轴后 `position≈46.4`，`panelOrigin={310,64}`
- `panel-drag-report.json`：从顶部拖动条拖动后 `panelOrigin={510,336}`
- `panel-clamp-report.json`：向右下拖到边界，位置被钳制为 `{612,630}`
- `panel-resize-report.json`：窗口缩到 800 × 500 后，面板被钳制为 `{232,370}`
- `panel-maximize-report.json`：⌘3 最大化后容器 1454 × 920，面板原点 `{447,64}`
- `panel-fullscreen-report.json`：原生全屏容器 1512 × 949，面板原点 `{476,64}`
- `panel-hover-hold-report.json`：鼠标悬停面板时 `showControls=true`，`chromeHolds=["panel-hover"]`
- `keyboard-focus-hold-report.json`：Tab 将焦点移入面板控件后 `chromeHolds=["keyboard-focus"]`
- `panel-leave-hide-report.json`：鼠标离开后 `showControls=false`，`chromeHolds=[]`
- `subtitle-offset-report.json`：通过字幕弹层的「延后 0.1 秒」行修改后 `subDelay=0.1`
- `fullscreen-rightclick-report.json`：原生全屏画面右键后 `paused=true`、`userPaused=true`
- `panel-recording-report.json`：录屏结束时 `subDelay=0.1`、`showControls=false`、`chromeHolds=[]`、面板原点 `{370,337}`
- `webdav-navigation-server.log`：真实 WebDAV 请求日志，见下节

## 2. 文件夹显示名验收

夹具目录：

```text
openlist/
  local/kaiwenyao/baidu/电视剧/
    Attack on Titan (2013)/Season 01/...
    Death Note (2006)/Season 01/...
    Fargo (2014)/Season 01/...
    中文 剧集 (2020)/Season 01/...
    100% 测试/Season 01/...
    Show 100%25/Season 01/...
```

WebDAV 夹具以 `--displayname-mode path` 启动：每个 `<displayname>` 都故意返回整条根相对路径（如 `local/kaiwenyao/baidu/电视剧/Fargo (2014)`），即修复前会出现「整条路径当卡片标题」的服务器行为。

实际用鼠标点击 Fargo → Season 01 → 面包屑「电视剧」返回，服务端请求序列为：

```text
PROPFIND /dav/                                                                   207
PROPFIND /dav/local/kaiwenyao/baidu/%E7%94%B5%E8%A7%86%E5%89%A7/                 207
PROPFIND /dav/local/kaiwenyao/baidu/%E7%94%B5%E8%A7%86%E5%89%A7/Fargo%20(2014)/  207
PROPFIND /dav/local/kaiwenyao/baidu/%E7%94%B5%E8%A7%86%E5%89%A7/Fargo%20(2014)/Season%2001/ 207
PROPFIND /dav/local/kaiwenyao/baidu/%E7%94%B5%E8%A7%86%E5%89%A7/                 207
```

没有出现 `.../Fargo (2014)/Fargo (2014)/...` 或 `.../Season 01/Season 01/...` 这类重复拼接。NFO 探测路径也变成正确的 `.../Season 01/Fargo (2014) - S01E01 - Pilot.nfo`，不再把整条路径拼在目录后面。

同一轮还验证了：

- 网格、列表、单季卡副标题与 VoiceOver 共用同一规则。AX 探针返回 `AXButton | 文件夹，Fargo (2014)`、`AXButton | Season 01`，说明 VoiceOver 读到的是本名而不是整条路径。
- 中文、空格、括号、尾斜杠、字面百分号（`100%`、`Show 100%25`）以及不同父目录下同名 `Season 01` 都有单元测试覆盖。
- `entry.path` 与 `url` 没有被改写；导航、缓存和请求仍使用它们。

## 3. 播放器验收

### 面板尺寸与位置

- 普通 1180 × 760 窗口：面板宽 560、高 94，内容坐标原点 `{310,64}`；位于画面顶部中央，标题条在面板上方，字幕在底部安全区。
- 320 pt 小窗：面板宽 304、高 82；第一行只保留字幕入口、居中播放/快退/快进与「更多」，第二行时间轴完整。
- 原生全屏（1512 × 949）：面板原点 `{476,64}`。
- ⌘3 最大化（1454 × 920）：面板原点 `{447,64}`。
- 窗口缩到 800 × 500：面板从右下角被钳制回 `{232,370}`，始终完整留在窗口内。
- 面板拖到右下边界：原点被钳制为 `{612,630}`（1180 × 732 内容区、560 × 94 面板）。

### 误拖防护

面板拖动只绑定在面板顶部 10 pt 的空白拖动条（中间有 28 × 3 pt 提示条），不绑定整块背景：

- 音量滑块拖动后 `volume=95`，`panelOrigin={310,64}`；
- 时间轴拖动后 `position≈46.4`，`panelOrigin={310,64}`；
- 只有拖动顶部空白条时 `panelOrigin` 才变化（`{510,336}`）。

### 自动隐藏与保持可见

- 鼠标进入面板：`chromeHolds=["panel-hover"]`，等待超过 3.2 秒仍 `showControls=true`。
- 鼠标离开面板：`chromeHolds=[]`，`showControls=false`。
- 字幕弹层打开：`chromeHolds` 包含 `subtitle-popover`，弹层选择与偏移修改期间面板不消失。
- 键盘 ↑/↓、空格、Tab 等操作会刷新 `keyboard` 保持并重新计时；Tab 把焦点移入面板控件后，`ChromeFocusMonitor` 通过窗口 first responder 设置 `keyboard-focus` 保持；拖动时间轴期间 `isScrubbing` 阻止隐藏。
- 键盘焦点报告：按 Tab 三次后等待 4 秒，`showControls=true`、`chromeHolds=["keyboard-focus"]`（`evidence/keyboard-focus-hold-report.json`）。
- 隐藏后移动鼠标会重新显示面板。

### 缩略图预览

- 面板在顶部默认位置时，预览向**下**展开（`previewBelow=true`）。
- 面板拖到画面中部后，预览向**上**展开；`10-player-drag-hover.png` 与录屏均可见。
- 预览仍使用原有 `ThumbnailProvider`、缓存区间和 `PlayerScrubber` 拖动逻辑。

### 字幕、标题与播放信息

- 顶部标题：作品名 + 季集号，例如 `Fargo (2014)` / `S01E01 · The Crocodile's Dilemma`。
- 完整文件名、来源、视频/音频编码、分辨率、音轨、字幕、速度、时长、缓存和会话日志在「播放信息」弹出层。
- 字幕按钮直接打开弹层；整行选轨、当前轨勾选、整行 hover 高亮、提前/延后 0.1 秒、输入秒数和重置均保留。
- 字幕偏移通过真实 AX 行点击从 0 改为 0.1 秒，报告 `subDelay=0.1`、`subDelaySummary="延后 0.1 秒"`。

### 材质与可读性

- macOS 26+：面板使用系统 `glassEffect(.regular, in:)`，再加一层 18% 黑色 tint 保证文字对比度。
- macOS 14/15：同一位置使用 `NSVisualEffectView(material: .hudWindow, blendingMode: .withinWindow)`。
- 系统「减少透明度」真实开启（`defaults write com.apple.universalaccess reduceTransparency -bool true`，验收后恢复）时，面板切换为不透明深色表面；`11-player-reduce-transparency.png` 为实际运行截图。
- 顶部标题条使用 `ultraThinMaterial` + 52% 黑色，视频高亮文字不会透过标题影响可读性。

### 播放行为回归

- ↑/↓ 音量、右键暂停（视频、黑边、控制栏、原生全屏）通过；全屏右键报告 `paused=true`。
- 320 pt 小窗、⌘3 最大化、原生全屏切换后都能找到面板。
- 从 WebDAV 单季页播放 S01E01，按 Esc 退出后回到 `Season 01` 页面，面包屑和「当前选集」保持；`12-player-return-season.png`。
- 顶栏返回按钮点击后回到首页并保留继续观看记录。

## 4. 安装包验证

```text
bash install-openfuse-macos.sh --app OpenFuse-macos.zip \
  --prefix /tmp/openfuse-install-test --no-launch --sign adhoc --lang zh-CN
  [2/5] 正在校验 SHA-256 与应用包…
  [3/5] 正在本地签名…
  [4/5] 正在安装到 /tmp/openfuse-install-test…
  [5/5] OpenFuse 安装完成。
  已安装 0.9.2(03f15fd):/tmp/openfuse-install-test/OpenFuse.app
```

临时安装目录已删除。安装包内含 libmpv/FFmpeg 全部依赖，`codesign --verify --deep --strict` 通过，打包后的应用实际启动并播放夹具成功。

## 5. 自动化测试

```text
swift test
  Executed 136 tests, with 0 failures

Scripts/run-webdav-browser.sh
  PASS: WebDAV deep path browsed with a single canonical listing request

Scripts/run-player-interactions.sh
  ok arrow keys change in-app volume: 95
  ok mpv volume follows: 95.000000
  ok right click toggles in video / letterbox / controlbar / fullscreen
  ok two right clicks resume
  ok pause during buffering is kept after recovery
  PASS: volume keys, right-click regions/fullscreen, buffered pause
```

新增/更新的测试文件：

- `Tests/OpenFuseCoreTests/RemotePathTests.swift`：文件夹名回退、中文/空格/括号/尾斜杠/字面百分号、同名文件夹、路径身份不变、文件 basename 回退。
- `Tests/OpenFuseCoreTests/WebDAVTests.swift`：路径型 displayname 的列表与字幕匹配、百分比解码边界。
- `Tests/OpenFuseCoreTests/FloatingPanelTests.swift`：面板宽高、顶部居中、拖动钳制、窗口缩放、预览方向、标题格式化。

## 6. 与 QuickTime 的对照

在同一台 Mac 用 QuickTime Player 打开同一素材的 H.264 转码短片（原始 HEVC 夹具 QuickTime 不支持）：

- QuickTime floating controls 实测约 452 × 60 pt，时间轴约 324 pt，显示已播/总时长；控件固定在画面底部，窗口内不随拖动移动。
- OpenFuse 按本轮需求改为顶部居中、可拖动、两行：第一行运输控制 + 音量/选集/字幕，第二行独占时间轴并显示已播时间与**剩余时间**。宽度 480–560 pt，整体只占 560 × 94 pt，比 0.9.1 的 980 × 205 pt 明显收敛。
- QuickTime 的 AX 控件在暂停/播放后仍保留在辅助功能树中，未观察到可量化的自动隐藏时刻；OpenFuse 的自动隐藏由本轮运行报告和录屏直接验证。

## 7. 待验证

- macOS 14/15 的 `NSVisualEffectView` 分支已编译但本轮机器为 macOS 27，未在 14/15 实机截图。
- AirPlay 接收器、真实 5.1 功放、真实 OpenList 账号不在本轮环境内。
- 录屏由应用自身抓取窗口区域（`--record-screen`），未使用系统 Screen Recording 权限，因此不包含鼠标指针；面板移动、弹层、偏移变化和淡出均由画面内容体现。
