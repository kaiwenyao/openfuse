# OpenFuse 安装与续签（macOS / iPhone / iPad）

版本：0.7.0（仓库公开，安装/发布与 anypaste 对齐）
日期：2026-11-20

## 一、macOS：一条命令安装与升级

私有仓库，先用已登录的 `gh` 取安装脚本，再运行：

```bash
curl -fL --proto '=https' --proto-redir '=https' \
  -o install-openfuse-macos.sh \
  https://github.com/kaiwenyao/openfuse/releases/latest/download/install-openfuse-macos.sh \
  && bash install-openfuse-macos.sh

# 或从私有仓库取（需 gh 已登录）：
# gh release download v0.7.0 -R kaiwenyao/openfuse \
#   -p install-openfuse-macos.sh -O /tmp/install-openfuse-macos.sh
# bash /tmp/install-openfuse-macos.sh
```

我已在本机跑过这条命令（`--no-launch`），安装到 `/Applications/OpenFuse.app`：

```
Installed 0.7.0 at /Applications/OpenFuse.app
User data kept: 1 sources, 8 Keychain credential(s), playback history present.
```

离线安装（已有 ZIP）：

```bash
bash install-openfuse-macos.sh --app OpenFuse-macOS-0.2.0-af2f28d.zip
```

行为：

- 默认装到 `/Applications`；不可写时回落 `~/Applications`（`--prefix DIR` 可指定）。
- 下载后校验 `SHA-256`（`OpenFuse-macOS-0.2.0-af2f28d.zip.sha256`），再校验 bundle id 与签名。
- 先备份旧版再替换；替换或校验失败自动回滚；重复执行即升级。
- 默认 ad-hoc 签名；`--sign local` 创建/复用 10 年自签身份 `OpenFuse Local Signing`，升级不再因签名变化触发 Keychain 授权（首次会请求一次钥匙串/信任确认）。
- 不申请辅助功能、输入监控或屏幕录制权限；OpenFuse 不需要它们。
- 安装后打印来源数量、Keychain 凭据数量、观看记录是否存在，证明升级没有破坏数据。
- 与 anypaste 统一的默认签名策略：默认 `--sign local`（持久身份，升级复用），`--sign adhoc` 显式降级；运维参数：`--uninstall`（删 app 与签名身份，保留来源/Keychain/观看记录）、`--reset-identity`、`--sign local`（10 年自签身份，一次信任后升级复用）、`--prefix`、`--keep-backup`；并拒绝 root、检查 arm64/x86_64 与 macOS 14+。

实测升级（同一条命令重复执行）：

| 检查 | 结果 |
| --- | --- |
| 来源 | 升级前 1 个，升级后仍 1 个，可正常浏览 WebDAV 目录 |
| Keychain | 升级前 7 条，添加真实来源后 8 条，升级后仍 8 条；读取未弹窗 |
| 观看进度 | `继续观看` 卡升级后仍显示 S03E13 `02:09 / 23:57` |

产物：

| 文件 | 说明 |
| --- | --- |
| `build/OpenFuse-macos.zip` | 自包含 .app（含 50 个 dylib），资产名与 anypaste 一致 |
| `build/OpenFuse-macos.zip.sha256` | 与 zip 同目录；Release 说明里也记录完整值 |
| `build/install-openfuse-macos.sh` | 安装脚本 |
| GitHub Release | `v0.7.0`（公开仓库 `kaiwenyao/openfuse`；资产为 `OpenFuse-macos.zip`、`.sha256`、安装脚本） |
| 安装入口 | 与 anypaste 相同：`releases/latest/download/install-openfuse-macos.sh`，无需登录 |

## 二、iPhone / iPad：数据线安装与 7 天续签

前置（每台一次，需要你本人操作）：

1. 用 USB 数据线（非纯充电线）连接 Mac，iPhone 解锁后点「信任此电脑」并输入锁屏密码。
2. 设备：设置 → 隐私与安全性 → 开发者模式 → 打开 → 重启（无开关时先连 Mac 打开一次 Xcode）。
3. Xcode → Settings…（⌘,）→ Accounts → 左下「+」登录**免费 Apple 账户**（无需付费开发者会员），选中 Personal Team；Manage Certificates… → 「+」→ Apple Development（已有可跳过）。
4. 首次安装后：设置 → 通用 → VPN 与设备管理（部分系统叫「设备管理」）→ 点自己的 Apple ID → 信任。

安装或续签：在本仓库根目录用数据线连好并解锁 iPhone，运行同一条命令即可：

```bash
bash Scripts/install-openfuse-ios.sh
```

只插一台设备时自动选中；多台设备可加 `--device`：

```bash
bash Scripts/install-openfuse-ios.sh --list
bash Scripts/install-openfuse-ios.sh --device "iPhone 的名字或UDID"
bash Scripts/install-openfuse-ios.sh --team 3935D392G9   # 示例 Team ID，换成你自己的 10 位 Team ID
bash Scripts/install-openfuse-ios.sh --bundle-id com.openfuse.mobile.myteam   # 自定义 Bundle ID，续签时保持一致
```

Team ID 自动识别优先级：`--team` 参数 > 环境变量 `OPENFUSE_DEVELOPMENT_TEAM` > 本机 `Apple Development` 证书主题的 **OU**（注意：证书 CN 括号里的 `V37H5H6Z76` 是证书编号，不是 Team ID）> Xcode 偏好设置 `IDEProvisioningTeamByIdentifier` 的第一个 `teamID`；校验为 10 位 `A-Z0-9` 后才继续。

脚本会：检查 Xcode / xcodegen / openssl / python3 / devicectl / 已连接设备（xctrace 找不到时回退 devicectl JSON 并排除模拟器与手表）→ 用 Bundle ID `com.openfuse.mobile` 和 Release 自动签名构建 → `devicectl` 覆盖安装并尝试启动 → 读取 `embedded.mobileprovision` 的到期日并打印剩余天数与**含 `--device`（以及你传过的 `--team` / 自定义 `--bundle-id`）的完整续签命令**。免费 Personal Team 的签名 **7 天**到期，到期前插线重复同一命令即可覆盖续签；Bundle ID 与 Team ID 不变时 App 数据与 Keychain 保留。

无设备时 `--list` 打印 USB 准备步骤并退出 0；正常安装模式无设备时打印指引并以退出码 3 结束，不会进入构建。

更详细的图文步骤、截图与常见问题对照表见 [README：iPhone / iPad 测试版安装](../README.md#iphone-install)。

构建与验证状态：`xcodebuild -destination generic/platform=iOS` 已用 MPVKit 编译通过；一键安装脚本已在本机验证「无设备检测与退出码」路径（`--list` 退出 0、无设备安装退出 3 且不触发构建），真机 Release 自动签名构建已通过（Apple Development + iOS Team Provisioning Profile），**尚未连接实体 iPhone 做插线安装与播放验收**。真机安装只需上面这一条 USB 命令。

**本轮（0.13.0）模拟器实测（不代表真机）**：下载安装 iOS 27.3 模拟器运行时，在 iPhone 17 Pro 模拟器上安装并启动 `com.openfuse.mobile`：

- 全新首次启动进入原生四 Tab 首页空态（不再默认塞入示例片库），主题跟随系统，蓝色强调色与 macOS 0.13 色板一致；四个 README 截图（首页 / 媒体库 / 详情 / 播放器）均由该模拟器实机截图生成（演示片库数据）。
- 本地 HTTP Basic Auth WebDAV 夹具端到端跑通：错误地址拒绝且不保存；401 错误密码拒绝且 `savedAfterAuthFailure=no`；正确账号添加成功；进入中文深目录 `电视剧/星尘回响 (2025)/Season 01` 只读取该层且无路径重复拼接；探测 3 个远程 MP4 均带 Basic 头、识别到 1 条外挂简体字幕、恢复位置 40 s；触发扫描后入库 2 个作品（`browse-scan.json: ok=true`）。
- 远程 `.mkv` 经 Basic Auth 由 libmpv（MoltenVK/Metal）直放出画，E-AC-3 音轨与中文字幕正常渲染，3 秒内画面时间码推进至 9.79 s，触控面板静止约 3 秒后自动隐藏。
- 另验证 `OpenFuseTV`、`OpenFuseVision` generic 模拟器目标仍构建通过（两目标共用 `MobileLibraryModel.swift`）。

**真机签名产物已验证**：`Scripts/build-ios.sh --device --team 3935D392G9 --configuration Release` 构建成功，签名身份 `Apple Development`、TeamIdentifier `3935D392G9`，自动生成并嵌入 `iOS Team Provisioning Profile: com.openfuse.mobile`（有效期 7 天）。连接实体 iPhone 后执行一条安装命令即可。

## 三、移动端播放与浏览能力现状（0.13.0）

| 能力 | 状态 |
| --- | --- |
| MP4 / MOV 播放（本地 / WebDAV / Jellyfin 直放） | 自绘 `AVPlayerLayer` 控制面板（不与系统控件重叠），支持画中画、AirPlay、倍速、选集与进度保存 |
| MKV / WebM 等封装直放（WebDAV 与 Jellyfin 直连） | 内置 libmpv（MPVKit + MoltenVK/Metal），支持 HEVC Main 10、E-AC-3 多声道下混、内嵌与外挂 ASS 原生 libass 排版、外挂字幕轨切换 |
| Jellyfin / Emby 直连浏览与直放 / HLS | 支持服务器直连浏览（媒体库 → 剧 → 季 → 集）与媒体库聚合；默认原画直连（MKV 走 libmpv），设置中或播放面板可切服务器转码 HLS（AVPlayer）；进度回写服务器与跨设备续播 |
| 字幕偏移与帧率校正 | 播放器「字幕偏移」面板支持 ±0.1 / 0.5 / 1 秒和自定义数值（毫秒精度），按影片保存；libmpv 改 `sub-delay` 后精确 seek 重读内嵌字幕，外挂文本可校正帧率差（`sub-speed`）；AVPlayer 侧按同步时间应用外挂字幕偏移 |
| 倍速、选集、上一集 / 下一集与断流保护 | 两条播放路径都有上一集/快退 10s/播放/快进 10s/下一集与剧集列表面板。只有真正播完才自动下一集并标记已看：AVPlayer 只在 `AVPlayerItemDidPlayToEndTime` 连播，`AVPlayerItemFailedToPlayToEndTime` 显示「连接中断」并可从当前位置重试；libmpv 通过共享 `PlaybackEndPolicy` 与 `MPV_END_FILE_REASON_ERROR` 区分断流和 EOF |
| 加载速度与网络状态 | libmpv 显示 `cache-speed` 实时下载速度与缓存状态；AVPlayer 在缓冲/播放信息中显示 accessLog 实测码率与已加载时间范围 |
| 首页 / 媒体库 / 文件 | 首页继续观看横向片架 + 最近电影/剧集；媒体库支持搜索、类型/观看状态/画质筛选、排序、网格/列表、手动纠错、合并/拆分、防剧透；文件页可直达 WebDAV 原始目录与 Jellyfin / Emby 直连浏览 |
| WebDAV 影视详情页 | 网格/列表记忆、默认隐藏非媒体文件、目录读取阻塞可取消、路径面包屑；电影大图详情（固定海报不位移、演职员、评分、多版本卡）、多电影逐片资料、季详情与每集独立缩略图、手动重新匹配 |
| 影视资料预取与资料语言 | 复用 `SourceIndexer` + `MetadataPrefetchPass`（TVmaze / Wikipedia / Wikidata / Bangumi 免 Key），播放时自动暂停，可停止/手动重跑；支持 `MetadataLanguage` 9 种语言设置，下载的简介/集名/海报地址入库（海报图片按需加载并缓存） |
| 本机文件 | Files 选择导入、iOS「文件」App / Mac Finder 文件共享拷入后扫描（`UIFileSharingEnabled`），本机 MKV 也可直接走 libmpv 播放 |

## 四、验收表（Mac / iPhone / iPad × WebDAV / Jellyfin）

| | WebDAV | Jellyfin |
| --- | --- | --- |
| **Mac** | ✅ 已实测：S03E13 HEVC Main 10、内外挂 ASS、简繁切换、前中后拖动、退出回原季、续播；S01E01 E-AC-3 5.1 下混立体声 | ✅ 已实测：剧→季→集、直放、字幕切换、进度回写并恢复、退出回季、续播、自动下一集 |
| **iPhone** | 🟡 历史版本模拟器通过（libmpv 直放 MKV、ASS 简繁切换、E-AC-3 5.1 下混）；0.13.0 移动端本轮完成模拟器构建与页面截图冒烟，真机待插线验收 | 🟡 历史版本模拟器通过（HLS + 外挂 ASS + 服务器进度回写与续播）；0.13.0 新增默认原画直连（libmpv 播 MKV）与可选 HLS 转码，真机待插线验收 |
| **iPad** | 🟡 历史版本模拟器通过（libmpv MKV、宽屏铺满）；本轮新增宽屏 `NavigationSplitView`（侧栏含来源），真机旋转/分屏待验 | 🟡 历史版本模拟器通过（HLS 全屏居中）；新增直连与直连浏览页，真机待验 |

## 五、还差什么

1. **真机安装与播放验收**：当前 Mac 没有连接实体 iPhone（`devicectl list devices` 只有模拟器和手表），因此已验证 **真机 Release 自动签名构建 + 描述文件生成成功**，但未把真机运行结果写成已通过。iPhone 插线、解锁并信任 Mac 后，在仓库根目录运行 `bash Scripts/install-openfuse-ios.sh` 即可安装。
2. **iOS 平台机制差异**：影视资料后台预取在 App 启动与手动触发时运行，未做 macOS 的小时级常驻定时器，且 iOS 切后台会暂停网络任务；跨设备本地进度同步（`OPENFUSE_SYNC_URL` 那套旧设置）未在新版移动端设置页露出，目前跨设备续播以 Jellyfin / Emby 服务器回写为准。
3. **来源范围**：SMB 直连与 Plex 仍在开发中，移动端与 Mac 主界面一致，暂未提供添加入口（可通过 WebDAV 挂载 NAS / 网盘使用）。
