<div align="center">

<img src="Platforms/Mobile/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="OpenFuse" width="128">

# OpenFuse

**原生 macOS / iPhone / iPad 视频播放器，直接播放你的 WebDAV 网盘与 Jellyfin / Emby 媒体服务器。**

[![最新版本](https://img.shields.io/github/v/release/kaiwenyao/openfuse?label=%E6%9C%80%E6%96%B0%E7%89%88%E6%9C%AC&color=f97316)](https://github.com/kaiwenyao/openfuse/releases/latest)
[![平台](https://img.shields.io/badge/macOS%2014%2B%20%C2%B7%20iOS%2018%2B-111827?logo=apple&logoColor=white)](#系统要求)
[![芯片](https://img.shields.io/badge/Apple%20%E8%8A%AF%E7%89%87-arm64-111827)](#系统要求)
[![播放引擎](https://img.shields.io/badge/%E6%92%AD%E6%94%BE%E5%BC%95%E6%93%8E-libmpv-4b5563)](#致谢与许可)

[下载安装](#安装) · [iPhone / iPad 测试版](#iphone-install) · [功能](#功能) · [快捷键](#键盘快捷键) · [更新日志](CHANGELOG.md) · [从源码构建](#从源码构建)

</div>

---

OpenFuse 把分散在网盘、NAS 和媒体服务器里的电影与剧集，整理成一个可以直接打开就看的原生应用（Mac、iPhone 与 iPad）。它基于 libmpv 与 VideoToolbox 硬件解码，能直接播放 MKV、HEVC Main 10、HDR10 和 E-AC-3 5.1，并能正确渲染中日双语 ASS 字幕。添加来源后无需任何配置或 API key，即可看到海报、简介和集名，播放进度会自动保存。

<a id="iphone-install"></a>

## iPhone / iPad 测试版安装（数据线直装，无需 App Store）

> 不需要付费 Apple 开发者会员，用你自己的免费 Apple ID（Personal Team）签名即可安装到 iPhone / iPad。
> 免费签名有效期为 **7 天**，到期前用数据线连上 Mac 重新跑一遍安装命令即可续签，App 数据和钥匙串不会丢。

### 一次性准备（每台设备做一次）

1. **打开开发者模式**：iPhone「设置 → 隐私与安全性 → 开发者模式」打开并重启（若没有该开关，先用数据线连 Mac 打开一次 Xcode，再进设置查看）。
2. **数据线连接并信任**：用 USB **数据线**连接 Mac（不要用纯充电线），iPhone 保持解锁，弹出提示时点「信任此电脑」并输入锁屏密码。
3. **在 Xcode 登录免费 Apple ID 并生成证书**：Mac 上打开 Xcode → `Settings…`（`⌘,`）→ `Accounts` → 左下「+」→ 用 Apple Account（Apple ID）登录（免费账号即可，无需付费开发者会员）→ 选中该账号点 `Manage Certificates…` → 左下「+」→ 选 `Apple Development`（如果列表里已有 Apple Development 证书可跳过）。
4. **首次安装后在手机上信任证书**：第一次装好后打开 App 若提示不受信任，到 iPhone「设置 → 通用 → VPN 与设备管理」（部分系统叫「设备管理」）→ 点自己的 Apple ID → 点「信任」。

### 一条命令安装与续签

先用 Xcode 或 `git clone` 把本仓库拿到 Mac 上，在终端 **进入本仓库根目录**，连好并解锁 iPhone 后运行：

```bash
bash Scripts/install-openfuse-ios.sh
```

脚本会自动完成以下事情：

- **自动选设备**：只连着一台 iPhone / iPad 时直接选中；多台时会列出序号让你选（`--device` 可跳过交互）。
- **自动识别 Team ID**：优先读 `--team` 参数或环境变量 `OPENFUSE_DEVELOPMENT_TEAM`，否则自动从本机 `Apple Development` 证书主题里的 **OU** 字段读取团队 ID（证书括号里的编号不是 Team ID），再不行回退读取 Xcode Accounts 偏好设置里保存的团队。
- **XcodeGen + Release 自动签名构建**：调用 `Scripts/build-ios.sh` 生成工程并以 `Release` 配置、`DEVELOPMENT_TEAM` 自动签名构建。
- **USB 覆盖安装并启动**：通过 `xcrun devicectl` 安装到手机并尝试启动。只要 Bundle ID 和 Team ID 不变，覆盖安装会保留 App 数据与 Keychain 里的账号密码。
- **打印签名到期时间**：安装后解析描述文件 `embedded.mobileprovision` 的到期时间并给出下次续签命令。

免费 Apple ID（Personal Team）的签名描述文件只有 **7 天**有效期。到期前或到期打不开时，把手机插回 Mac、解锁后**重新运行同一条命令**就能续签：

```bash
bash Scripts/install-openfuse-ios.sh
```

常用参数（都在仓库根目录执行）：

| 用途 | 命令 |
| --- | --- |
| 查看当前识别到的 iPhone / iPad | `bash Scripts/install-openfuse-ios.sh --list` |
| 指定某台设备（名字片段或 UDID） | `bash Scripts/install-openfuse-ios.sh --device "设备名或UDID"` |
| 手动指定 Team ID | `bash Scripts/install-openfuse-ios.sh --team 3935D392G9`（示例 ID，请换成你自己的 10 位 Team ID） |
| 换用自己的 Bundle ID | `bash Scripts/install-openfuse-ios.sh --bundle-id com.openfuse.mobile.myteam` |

> **想保留数据请注意**：续签时保持同一个 Bundle ID 和 Team ID；自定义过 `--bundle-id` 的话，之后续签也要带上同一个 `--bundle-id`。脚本结尾打印的续签命令会自动带上你这次传入的 `--device`、`--team` 和自定义 `--bundle-id`。

### WebDAV / OpenList 地址与扫描建议

- **地址与密码输入**：服务器地址既支持 `https://…/dav`，也支持直接粘贴域名/路径（没写协议头时自动补 `https://`；`192.168.x.x` 这类局域网 IP 自动补 `http://`）。密码框右侧有眼睛图标可明文核对 `# & ! @` 等符号；用户名末尾被键盘多敲的空格会自动去掉。只要 Bundle ID 与 Team ID 不变，覆盖升级保留已保存的来源与 Keychain 密码。
- **OneDrive 等云挂载根目录别直接整库扫描**：OpenList 根目录如果挂着 OneDrive，云端单层目录 PROPFIND 可能要数秒（实测根目录某云盘单层约 5 秒，而本地挂载目录约 0.2 秒），点「扫描到媒体库」递归走一遍会非常慢甚至超时。**只浏览和播放**用「浏览目录 / 浏览文件」点进去直接看即可（Range 206 已验证正常）；**想聚合到媒体库**时，建议在添加表单的「子目录」里直接填具体影视目录（例如 `local/你的片库` 或某部剧的目录），或编辑 WebDAV 地址指向该层再扫描。
- **扫描进度与取消**：手动扫描会在来源页显示已读取项数和「取消」按钮，取消不会清空上次完整的媒体库索引。新增来源不会再触发后台整棵目录树的自动爬取（后台影视资料只补全已扫描条目，或在手动点「立即更新全部影视资料」时运行）。

### 排查与常见问题

排查时可以先跑这三条诊断命令，看设备、证书和 Team ID 是否被 Mac 识别：

```bash
xcrun devicectl list devices
bash Scripts/install-openfuse-ios.sh --list
security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
```

| 现象 / 报错 | 原因与解决办法 |
| --- | --- |
| 检测不到设备、`--list` 显示 0 台 | 确认用的是数据线而非纯充电线；解锁 iPhone 点「信任此电脑」并输入密码；换 USB 口或线重插。用 `xcrun devicectl list devices` 和 `bash Scripts/install-openfuse-ios.sh --list` 复查。 |
| Xcode license 未同意 / 首次启动未完成 | 打开一次 Xcode 按提示完成初始化，或终端执行 `sudo xcodebuild -license accept` 后再重跑脚本。 |
| 缺少 `xcodegen`（脚本提示 brew install xcodegen） | 先安装 [Homebrew](https://brew.sh)，再执行 `brew install xcodegen`；装好后重跑同一条安装命令。 |
| 拉取 MPVKit 失败 / SPM 下载超时或 GitHub 连接重置 | 首次构建会从 GitHub 下载 MPVKit，确认 Mac 能正常访问 GitHub（必要时切换网络或配置 git 代理），然后重跑；脚本使用独立缓存目录，中断后重跑会继续。 |
| `Your session has expired` / `Communication with Apple failed` / `No profiles for 'com.openfuse.mobile' were found` | 打开 Xcode → Settings → Accounts 重新登录 Apple ID 刷新会话；仍失败时先运行一次 `bash Scripts/install-openfuse-ios.sh --team 你的TeamID` 让 `-allowProvisioningUpdates` 自动重新生成描述文件，或加 `--bundle-id` 换一个新 ID。 |
| 找不到 Apple Development 签名身份 / 证书数量超限 | 去 Xcode → Settings → Accounts → 选中账号 → `Manage Certificates…` 点「+」添加 `Apple Development`；若证书列表太多报上限，选中没用的旧证书删除（免费账号最多同时持有 3 个开发证书）。可用 `security find-certificate -c "Apple Development" -p \| openssl x509 -noout -subject` 检查证书。 |
| 设备未开启开发者模式（Developer Mode） | iPhone「设置 → 隐私与安全性 → 开发者模式」打开并重启；没有该开关时先连 Mac 打开一次 Xcode。 |
| 安装时提示设备已锁定 / Mac 弹出配对确认框 | 保持 iPhone 解锁停留在主屏幕，在 iPhone 上点「信任」；Mac 上若弹出配对/访问请求，点「允许（Allow）」并输入 Mac 开机密码。 |
| 打开 App 提示「不受信任的开发者」，或脚本第 [3/3] 步提示「自动启动暂未放行」 | App 其实已经装好了，这是首次自签的正常现象：到 iPhone「设置 → 通用 → VPN 与设备管理」点你的 Apple ID → 「信任」，再回桌面点开 OpenFuse 即可，无需重装。 |
| 构建或安装时反复弹 Keychain / codesign 授权框 | 在钥匙串提示里点「始终允许」；若登录钥匙串已锁定，先解锁 login keychain（钥匙串访问 App 或输入 Mac 密码解锁）再重跑。 |
| Bundle ID 已被其他团队注册 | `com.openfuse.mobile` 被别人先占了时，换自己的 Bundle ID：`bash Scripts/install-openfuse-ios.sh --bundle-id com.openfuse.mobile.myteam`，之后续签也沿用同一个。 |
| 免费 Personal Team 提示 `maximum number of apps`（App ID 数量超限） | 免费 Apple ID 7 天内最多注册 10 个 App ID、同时最多 3 个有效应用；等旧 App 过期释放额度，或在 Xcode 里减少已装的其他自签 App 后重试。 |
| 7 天后描述文件过期 / 7 天后 App 打不开 | 免费签名有效期就是 7 天。插线解锁手机，重跑 `bash Scripts/install-openfuse-ios.sh`（或上次结尾打印的带 `--device` / `--team` 的续签命令）即可覆盖续签，数据保留。 |
| 连不上局域网服务器（如 `192.168.x.x`） | 在 iPhone「设置 → 隐私与安全性 → 本地网络」里允许 OpenFuse；确认地址端口正确，例如 `http://192.168.1.20:8096`，且手机与服务器在同一 Wi-Fi 下（安装包已开启 ATS 允许 HTTP 局域网访问）。 |
| HTTP / HTTPS 自签名证书报错 | 在可信的家庭局域网里直接用 `http://` 地址（App 已开启 `NSAllowsArbitraryLoads` 与本地网络权限）；公网或跨网访问请换用有效 HTTPS 证书，不要长期暴露裸 HTTP。 |

### iPhone 端截图（界面与 macOS 0.13.0 对齐；图中为演示片库）

|  |  |
| :---: | :---: |
| <img src="Docs/screenshots/ios/home.png" alt="OpenFuse iPhone 首页" width="250"><br>首页：继续观看与片架 | <img src="Docs/screenshots/ios/library.png" alt="OpenFuse iPhone 媒体库" width="250"><br>媒体库：筛选与海报网格 |
| <img src="Docs/screenshots/ios/detail.png" alt="OpenFuse iPhone 详情页" width="250"><br>详情页：简介与分集 | <img src="Docs/screenshots/ios/player.png" alt="OpenFuse iPhone 播放器" width="250"><br>播放器：字幕与控制面板 |

### 与 macOS 0.13.0 的功能对齐与差异

> 验证范围说明：iOS 27.3 iPhone 17 Pro 模拟器已完成全新首启、首页/媒体库/详情/播放器截图、Basic Auth WebDAV 目录浏览/外挂字幕/扫描入库，以及远程 MKV 经 libmpv 出字出画与面板自动隐藏测试；真机 Release 自动签名构建与 7 天描述文件生成也已通过。本文尚未在实体 iPhone 上实测插线安装，按上面一条命令连接你的 iPhone 即可执行。

**基本对齐的核心体验**：

- **播放能力（0.13.1 iOS 交互更新）**：内置 libmpv + VideoToolbox，WebDAV 与 Jellyfin 上的 MKV / HEVC Main 10 / E-AC-3 可原画直放（多声道下混立体声），MP4/MOV 与 HLS 走自绘 AVPlayer 面板；支持长按画面临时 2 倍速（松手恢复原倍速，MPV 与 AVPlayer 均支持）、外挂 ASS（libass 原生排版）、内嵌与外挂字幕一起切换、倍速、上一集/下一集/选集、字幕毫秒偏移与帧率校正、PiP 与 AirPlay（AVPlayer 路径）。
  - **横屏全屏与方向锁定兼容**：播放器顶栏新增「全屏」按钮（右上角双向箭头图标），通过独立的全屏播放器控制器声明横屏方向，**无需关闭系统竖屏方向锁**，点按钮即可进横屏、再点退出全屏；横竖屏切换与退出播放器不会把导航栈退回根目录。
  - **Infuse 式横屏面板**：横屏底栏压成单行紧凑工具条（播放/±10s/进度/字幕/音轨/倍速图标）；字幕、音轨、倍速在横屏下从**右侧窄悬浮卡**打开，左侧画面继续播放，每个选项（含「关闭字幕（无字幕）」）都有明确勾选并显示「当前选择」；面板静止约 4.5 秒自动隐藏。
  - **字幕与播放反馈（0.13.2 修正字幕位置）**：不改动任何字幕文件，对齐 Mac 的 `sub-ass=yes` / `sub-scale-with-window=yes` / `sub-auto=no`，并设 `sub-use-margins=no` 让 ASS 渲染在视频画面图层内而不是下方黑边里；`sub-pos=90` 经《三体》S01E01 真实外挂 `zh.ass` 真机校准，中英双语字幕落在画面约 78%–88% 的中下部（不挡人物、不贴底边，横屏也不压控制栏）；字体回退用随包 Noto Sans CJK SC 替代 iOS 缺失的微软雅黑/方正黑体_GBK，不强制字号；字幕位置固定不随面板显隐跳动。外挂字幕改为并发下载，点播放**立即弹出可取消的「正在准备播放…」遮罩**；详情页「播放 / 查看文件 / 多影片播放」按钮统一等高固定样式。
- **稳定性与加载反馈**：只有真正播完才自动连播；网络断流显示「连接中断」并可从断点重试，不会误标已看；libmpv 与 AVPlayer 均提供加载速度/已加载信息。
- **Jellyfin / Emby**：支持服务器直连浏览（媒体库 → 剧 → 季 → 集），默认原画直连（MKV 走 libmpv），也可切换 HLS 转码；观看进度回写服务器、跨设备续播，外挂字幕自动回退下载后渲染。
- **浏览、媒体库与资料**：首页继续观看与最近电影/剧集片架；媒体库搜索、类型/观看状态/画质筛选、排序、手动纠错、合并/拆分与防剧透；WebDAV 原始目录网格/列表与当前目录（含子目录）递归搜索、季/电影详情页与每集独立缩略图、多版本选择与手动重匹配；免 Key 公开资料源（TVmaze / Wikipedia / Bangumi 等）后台预取、多语言资料切换与作品/单集完整简介展开。

**iOS 版与 Mac 版的差异（如实说明）**：

- **签名需每 7 天续签**：免费 Personal Team 描述文件 7 天到期，需插线重跑安装命令；Mac 本地签名版本没有 7 天限制。
- **平台交互差异**：macOS 特有的窗口管理快捷键、多窗口/多显示器操作、指定多声道音频输出设备（`audio-output` 设备选择）等在 iPhone / iPad 上不适用；iOS 使用触控面板、全屏/横竖屏与系统音量路由。
- **来源范围一致**：SMB 直连与 Plex 仍在开发中，尚未在主界面提供添加入口，这一点 iPhone 与 Mac 主界面一致（可通过 WebDAV 挂载网盘/NAS 使用）。
- **触屏字幕呈现**：外挂 ASS 以内嵌/外挂轨道加载渲染，复杂定位/特效排版以移动端可读性为主，MKV 直放时的 ASS/SSA 由 libmpv 内置 libass 排版渲染；外挂文本字幕由 AVPlayer 播放器按同步时间显示。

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
| 安装指定版本 | `bash install-openfuse-macos.sh --release v0.12.3` |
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

**0.14.0**（2027-01-02）：WebDAV / OpenList 文件浏览在 macOS 与 iPhone / iPad 支持当前目录及子目录的关键词搜索；网络播放预缓存由约 20 秒提升为按设备内存自动选择 2–5 分钟，并提供 2 / 5 / 10 分钟手动档位。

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
