# OpenFuse UI/UX 审核与优化方案

> 审核标准：**Modern Web Guidance**（Web 平台语料）→ 映射到 SwiftUI / AppKit 语义。
> 审核日期：2026-12-08 · 范围：`Sources/OpenFuseApp/`（macOS 主线）· 6 个并行子代理 + 主代理复核

---

## Context

OpenFuse 是原生 SwiftUI 桌面视频播放器（macOS 14+，附 iOS / tvOS / visionOS 目录）。仓库内**没有任何 HTML/CSS/JS 资源**，因此本次把 Modern Web Guidance 当作**平台无关的可用性标准**，逐条映射到 SwiftUI 等价实现：

| Modern Web Guidance | SwiftUI / AppKit 等价物 |
| --- | --- |
| 对比度 4.5:1 / 3:1（`color`） | `Theme` 色板实算 + `Increase Contrast` |
| Target ≥24×24 CSS px（`accessibility` 2.5.8） | `.frame` / `.contentShape` / `.padding` |
| `:focus-visible` 焦点环 | `.focusable()` + `focusEffect` + 自绘 ring |
| 键盘可达 Tab/Enter/Space/Esc（2.1.1） | `.keyboardShortcut`、Full Keyboard Access |
| `aria-live` / 状态播报（4.1.3） | `NSAccessibility.post(.announcementRequested)` |
| `aria-describedby` 错误关联 | `.accessibilityHint` + `@FocusState` 定位 |
| role/value/adjustable（4.1.2） | `.accessibilityAdjustableAction` + `.accessibilityValue` |
| Skeleton / 预留空间（`skeleton`） | 等高占位、`.redacted` |
| LCP / INP / CLS（`performance`） | 首帧海报、主线程解码、图片落位抖动 |
| `prefers-reduced-motion`（`motion`） | `@Environment(\.accessibilityReduceMotion)` |
| `prefers-reduced-transparency` | `@Environment(\.accessibilityReduceTransparency)` |
| `forced-colors` / 高对比 | `NSWorkspace.accessibilityDisplayShouldIncreaseContrast` |
| Dark mode（`dark-mode`） | 明暗双色板 + `NSAppearance` |

**结论**：架构成熟（`Theme` 动态色板、`ImageLoader` 双层缓存 + 离线程降采样、播放器 chrome 保持策略、`SourceFormStep` 纯逻辑测试都做得比同类项目好），但**默认外观恰好是唯一不达对比度的那套色板**，且无障碍只覆盖了播放器的按钮标签这一层。问题集中在四个可度量的簇：**对比度、键盘/焦点、状态播报、图片工作无边界**。

---

## 审核方法

1. Modern Web Guidance 检索 8 类语料：`accessibility`、`color`、`dark-mode`、`forms`、`performance`、`motion`、`dialog`、`skeleton`、`natural-interactions`、`spatial-navigation`。
2. 6 个并行子代理分域审核（播放器 / 浏览 / 表单弹窗 / 无障碍键盘 / 主题对比度 / 性能加载），逐条给出 `file:line`。
3. 主代理复核：用 WCAG 2.x 亮度公式对 `Theme.swift` 的十六进制原值实算对比度；对 60+ 处代码路径逐行核对。
4. 所有结论均带 `file:line`，可复核。

---

## 结论速览 · Top 14

| # | 问题 | 严重度 | 影响 |
| --- | --- | --- | --- |
| 1 | **播放器左键点画面无反应** | P1 | 暂停后光标和控件都隐藏，画面成"死黑板" |
| 2 | **进度条无法键盘/VoiceOver 操作** | P1 | 主传输控件对辅助技术完全不可用 |
| 3 | **Space/方向键被全局 monitor 抢走** | P1 | 在 sheet 和焦点控件上误触播放/调音量，键盘陷阱 |
| 4 | **Esc 在窗口模式直接结束播放** | P1 | 一次误按丢失播放上下文 |
| 5 | **错误/警告文字对比度 2.20–3.55:1** | P1 | 默认明亮主题下，唯一说明"出错了"的文字最难看清 |
| 6 | **`secondary` 乘 alpha 后 3.06–3.92:1（两种主题都挂）** | P1 | 说明性文字全局偏灰过淡 |
| 7 | **缩略图渐变白字最差 2.00:1** | P1 | 浅色剧照上标题不可读 |
| 8 | **更新密码模式可提交空密码，覆盖 Keychain** | P1 | 静默销毁可用凭据 |
| 9 | **18 个图标按钮无标签**（含 3 个一模一样的"Trash"） | P1 | VoiceOver 只读符号名，无法区分对象 |
| 10 | **`NSAccessibility.post` 全库 0 处** | P1 | 错误、音量、缓冲、路由切换全部静默 |
| 11 | **图片下载/解码无取消、无并发上限** | P1 | 快滑 200 项 = 200 个下载 + 200 个并发解码，滚动卡顿 |
| 12 | **硬编码字号 0 处语义字体，最小 9.5pt** | P1 | 大字号/显示缩放完全失效 |
| 13 | **首页空态对已有媒体库的用户误判** | P1 | 有 500 部片没看过任何一部，却被要求「从这里开始」添加来源 |
| 14 | **媒体库搜索无结果时页面全空** | P1 | 标题仍显示「3 个作品」但零张卡，且无清除筛选入口 |

**无 P0 缺陷。** 下列 P1 应在下次发布前一并处理。

---

## 1. 播放器

### P1

**[P1] 左键点击画面无反应** — `PlayerView.swift:35-58` / `:181`
唯一的点击手势是**右键**播放/暂停监视器；`ZStack` 没有 `onTapGesture`。叠加「暂停后仍隐藏控件和光标」（`AppModel.swift:4665-4676`），暂停状态就是一块无响应的黑板。
修法：在 `MPVSurface` 层加 `.onTapGesture { player.togglePlayPause(); player.showControlsTemporarily() }`（chrome 在 ZStack 上层，按钮命中优先）。

**[P1] Space / ←→↑↓ 在 responder chain 之前被拦截** — `PlayerView.swift:210-247`
局部 monitor 只要 `event.window === NSApp.keyWindow` 且 first responder 不是 `NSTextView` 就吞掉 Space/方向键。sheet 会成为 key window，于是在 `PlaybackInfoSheet` / `SubtitleDelaySheet` 里按 Space 会切换播放而不是激活焦点按钮；聚焦的 `Slider` 也收不到方向键 —— 2.1.2 键盘陷阱。
修法：`NSApp.keyWindow?.attachedSheet != nil` 或 `NSApp.modalWindow != nil` 时直接返回 `event`；firstResponder 是 `NSControl` 时也返回；把 Space/箭头移进 `CommandMenu("播放")` 交给响应链。

**[P1] 进度条无 role / value / adjustable** — `PlayerScrubber.swift:15`、`:76-90`、`:136`
`GeometryReader` + `DragGesture` + `.help("拖动定位")`，仅此而已。WCAG 4.1.2（名称/角色/值，Level A）在**应用最核心的控件上不成立**：VoiceOver 拿不到 slider，无法定位。
修法：`.accessibilityElement()` + `.accessibilityLabel("播放进度")` + `.accessibilityValue(Timecode.short(current) + " / " + Timecode.short(duration))` + `.accessibilityAdjustableAction { ±10s，复用 onScrubEnded }`，并加 `.focusable()` 让 Tab 能到达。

**[P1] 传输控件零 hover / press 反馈** — `PlayerView.swift:684,695,707,717,727,755`
6 个按钮全是 `.buttonStyle(.plain)` 且无 `.onHover`。26pt 字形浮在半透明面板上，点击前无预示、点击后无确认，用户会怀疑没点上而重复点击。
修法：抽一个 `PlayerIconButtonStyle: ButtonStyle`，用 `configuration.isPressed` + 每按钮 `.onHover`，在同一胶囊里填 `white.opacity(pressed ? 0.22 : hovered ? 0.14 : 0)`。

**[P1] 键盘焦点从不绘制** — `PlayerView.swift:418-426`
`ChromeFocusMonitor` 只发布"有焦点"这个事实（用于保持面板），不渲染任何焦点环；手势控件（scrubber、面板拖拽条）永远无法持有焦点。
修法：`@FocusState private var focused: ControlID?`，命中时给悬停胶囊描 2pt `Theme.accent` 环（≥3:1 非文本对比）。

**[P1] 命中区普遍低于 44×44，两处低于 24×24** — `PlayerVolume.swift:17`（静音 18×18）、`PlayerScrubber.swift:135`（22pt 条）、`:70`（11pt 滑块）、`PlayerView.swift:681/692/714/724`（26×26）、`:493/:524`（28×28）、`:662`（24×24）、`:1293`（26×26）
只有播放键（38/42）接近标准。scrubber 22pt 条 + `DragGesture(minimumDistance: 0)` 意味着**差一点就会跳变播放位置**。
修法：保留视觉尺寸、放大交互区 —— 静音键 `.frame(width: 44, height: 44)`；轨道 `.frame(height: 28).padding(.vertical, 6).contentShape(Rectangle())`；图标按钮 ≥32pt，触控目标 44pt。

**[P1] 播放器内完全不理会 Reduce Motion** — `PlayerView.swift:40`（0.22s 面板淡入淡出）、`:97`、`:64-72`（0.18/0.16s HUD）
全库唯一的 `accessibilityDisplayShouldReduceMotion` 在 `Theme.swift:102`，只服务卡片悬停。
修法：`@Environment(\.accessibilityReduceMotion)`，`.animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: player.showControls)`，HUD 三处同改。

**[P1] Esc 在窗口模式下直接结束播放** — `PlayerView.swift:251-261`
Esc 先关文件夹列表，再退全屏；但窗口模式下走到 `player.stopAndClose()`。同一个键在两种模式下语义相反，而 Esc 是"关掉我刚打开的东⻄"的条件反射键。
修法：改成阶梯 —— 关 popover → 关文件夹列表 → 隐藏控件 → 退全屏 → 空操作；关闭播放交给 ⌘W。

**[P1] 播放状态变更从不播报** — `PlayerView.swift:74-88`、`PlayerVolume.swift:58`、`PlayerCacheHUD.swift:12-24`
所有状态都是视觉 `Text`：音量百分比、倍速、字幕切换、"连接中断"、"缓冲中 40%" 全部静默；面板也没有 `isPaused` 值。
修法：`onChange` 时 `NSAccessibility.post(element:notification:.announcementRequested, userInfo: [.announcement: text, .priority: .medium])`；面板加 `.accessibilityValue(player.isPaused ? "已暂停" : "播放中")`。

**[P1] 字幕行把 hover 当无障碍值** — `PlayerView.swift:1213`
`.accessibilityValue(hovering ? "hovered" : "idle")` → VoiceOver 读"关闭字幕，hovered"，一个纯指针概念覆盖了有意义的取值，而选中态已由 `.isSelected`（`:1214`）承载。
修法：删掉 `:1213`，`OPENFUSE_HOVER_SUBTITLE_ROW` 钩子限 debug。

**[P1] 加载页取消无 Esc、xmark 无标签** — `PlayerLoadingView.swift:72`、`:12-20`、`:28-33`
文档注释承诺"cancel, retry, ⌘Tab"，实际取消按钮是 11.5pt 纯文字无快捷键，Esc 无反应，xmark 的 VoiceOver 名是 SF Symbol 原名，`loadingError` 不播报。
修法：两处取消都加 `.keyboardShortcut(.cancelAction)`；xmark 加 `.accessibilityLabel("取消加载")`；文字按钮 `.contentShape(Rectangle()).padding(8)`；错误走 announcement。

### P2

| 问题 | 位置 | 修法 |
| --- | --- | --- |
| 拖拽时预览冻结（预览只由 `onContinuousHover` 更新，按下后 AppKit 不再派发 mouseMoved） | `PlayerScrubber.swift:77-92` vs `:126-133` | `onChanged` 里调 `updateHover`；拖拽中用 `dragValue` 而非 `hover.time` |
| 缓冲段 vs 已播放段 ~2.6:1，剩余时间标签 ~3.9:1 | `PlayerScrubber.swift:61`、`:260` | 缓冲提到 `accent.opacity(0.6)` 或加 2pt 端点标记；标签 `white.opacity(0.78)` |
| 顶栏未处理 Reduce Transparency（面板处理了） | `PlayerView.swift:540` vs `:609-616` | `topBar` 读 `accessibilityReduceTransparency`，回落到 `PlayerPanelSurface` 同款不透明填充 |
| "连接中断，重试播放"是死胡同（HUD `allowsHitTesting(false)`） | `PlayerCacheHUD.swift:44` / `:34` | 停滞态开放命中并加"重试"按钮，或改成"按空格重试播放" |
| 暂停仍隐藏控件和光标 | `AppModel.swift:4665-4676` | `hideControlsIfIdle` 加 `!isPaused` 守卫 |
| 面板拖拽条是 10pt 隐形区域、无手型光标、无键盘路径 | `PlayerView.swift:589-602` | 加宽到 16pt，`.onHover` 设 `NSCursor.openHand`，加 `.accessibilityAction(named: "重置面板位置")` |
| 无倍速指示、无定位反馈 | `PlayerView.swift:800-820`、`AppModel.swift:4165-4173` | `abs(speed-1)>0.001` 时在时间旁显示 `2×` 胶囊；`seek()` 设 `isSeeking` 显示"正在定位…" |
| 全屏操作指向 `NSApp.keyWindow` 而非播放器窗口 | `PlayerView.swift:256`、`AppModel.swift:4697-4699` | 改用已有的 `AppModel.togglePlayerFullScreen()` |

---

## 2. 主题与对比度（全部实算）

### 2.1 通过的基线

`Theme.swift` 的 `NSColor(name:dynamicProvider:)` 单点换肤是对的（100+ 调用点无需改动）；AppKit 宿主视图确实被覆盖（`AppTheme.apply()` → `NSApp.appearance`，`PlayerChromeHost.swift:31-42` 为播放器强制 `.darkAqua` 并在卸载后还原）。

**深色色板全部达标**（最差 6.09:1）。**五个失败簇全部在明亮主题**，而明亮恰好是默认值。

### 2.2 P1 失败簇

**[P1] 明亮下 `accent` 作文字压在 tinted/elevated 上：3.82–4.28:1** — `Theme.swift:60`

| 站点 | 组合 | 比值 | 需要 |
| --- | --- | --- | --- |
| `HomeView.swift:1156` "添加来源" chip | accent on accent@14% | **3.82** | 4.5 |
| `MainShellView.swift:152` 选中的侧栏行 | accent on accent@15%+panel@60% | **3.93** | 4.5 |
| `MainShellView.swift:241,251` toast 图标 + "重试" | accent on elevated | **4.24** | 4.5 |
| `BrowserView.swift:916` 文件夹图标 | accent@0.78 on elevated | **3.03** | 4.5 / 3 |
| accent on backgroundAlt | — | **4.28** | 4.5 |

选中的侧栏行和 toast 的"重试"分别是**主导航**和**错误恢复**入口，3.9:1 让低视力用户丢失"我在哪"和"怎么恢复"。
修法：明亮 accent 改 `#0A5FB8`（tint 上 4.81、elevated 上 5.34、backgroundAlt 上 5.39、白底 6.28，并顺带把 `LibraryView.swift:335` 主按钮从 4.61 提到 5.81）；若要保品牌蓝，则新增 `accentText` 槽位只在这 5 处使用。

**[P1] 错误/警告文字是全应用最弱的文字：2.20–3.55:1（明亮）** — `BrowserView.swift:1194`、`:353`、`:1289`、`PlexBrowserView.swift:35,136,261`、`JellyfinView.swift:325`、`HomeView.swift:1403`

| 颜色 | 站点 | 明亮 | 深色 |
| --- | --- | --- | --- |
| `Color.orange.opacity(0.85)` on panel, 10pt | `BrowserView.swift:1193` | **2.22** | 5.39 |
| `.orange` on panel, 12pt | Plex 三处 / `:1289` | **2.20** | 8.65 |
| `.red` on panel, 11.5pt | `JellyfinView.swift:325` | **3.55** | 5.22 |

这些是**唯一提示"出错了"的字符串**，却在默认主题下最难读，而且完全绕过色板，未来的色板修复也管不到。
修法：新增 `Theme.danger` / `Theme.warning` 槽位（明亮 `#B3261E` → 6.04、`#8A5300` → 6.33），全部站点改走槽位。

**[P1] `secondary` 乘 alpha：3.06–4.17:1，两种主题都挂** — `BrowserView.swift:1195`、`MainShellView.swift:132`、`BrowserView.swift:745,1123`

| 站点 | 字号 | 明亮 | 深色 |
| --- | --- | --- | --- |
| `secondary.opacity(0.7)` on panel | 10pt | **3.06** | **3.92** |
| `secondary.opacity(0.75)` on background | 9.5pt | **3.13** | 4.73 |
| `secondary.opacity(0.85)` on panel | 10.5pt | **4.17** | 5.21 |
| `secondary.opacity(0.6)` 分隔符 | 12pt | 2.54 | 3.24 |

`secondary` 本身只有 5.38/7.33，**没有余量给 alpha**。这是唯一跨两套主题都失败的簇。
修法：<14pt 的文字一律用完整 `Theme.secondary`；分隔符属装饰可保留；或新增调好的 `secondaryMuted` 槽位。

**[P1] 缩略图渐变蒙版白字：最差 2.00:1** — `HomeView.swift:1730-1751`
`LinearGradient([.clear, .black.opacity(0.65)], .center → .bottom)`，标题 `.white` 16pt、副标题 `.white.opacity(0.75)` 11.5pt，压在**任意用户缩略图**上：

| 缩略图 | 标题 | 副标题 |
| --- | --- | --- |
| 纯白帧 | **2.43** | **2.00** |
| 中灰 #C0C0C0 | 4.12 | 3.30 |

这直接违反项目自己的要求（`Docs/MACOS-UI-HANDOFF.md:21`「明亮或复杂剧照都应有可靠的文字对比度」）。Jellyfin hero 做对了（`JellyfinDetailPage.swift:128` 渐变到 0.82）。
修法：渐变加强到 `[.clear, .black.opacity(0.55), .black.opacity(0.88)]`（`.top → .bottom`），或像 `:1772` 的"继续"徽标那样给标题加 `.black.opacity(0.55)` 底板。

**[P1] 零 Increase Contrast 支持，且显式 appearance 名让 AppKit 失去高对比变体** — `Theme.swift:52-54`、`:58-82`
`grep accessibilityDisplay` 只有 1 处（Reduce Motion）。双重后果：
1. 色板是固定对，开了增强对比度也不改善，`stroke` 仍是 0.10/0.08 alpha（**1.25:1 / 1.24:1**）。
2. `AppTheme.apply()` 设 `NSApp.appearance = NSAppearance(named: .aqua)`（非 nil 的具名外观），具名外观**不携带系统高对比变体**，于是菜单、滑块、文本框、`NSOpenPanel` 全都丢掉 Increase Contrast 处理。

修法：`palette()`/`stroke` 读 `NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast`，为真时返回更强的前景/描边（≥0.28 alpha）；`.light/.dark` 分支在对比度开启时不要写死具名 appearance（或干脆默认 `.system`）。

### 2.3 P2

| 问题 | 位置 | 实测 |
| --- | --- | --- |
| 默认外观是 `light` 而非 `system`（且恰好是唯一不达标的色板） | `Theme.swift:39-43`、`HomeView.swift:9,197`、`SettingsView.swift:7` | 这是 0.4.0 的**有意决策**（`Docs/M7-THEME-AND-TRAKT-REMOVAL.md:16,29`），属产品取舍；建议改默认 `.system`，`.light/.dark` 保留为显式选择（缺省 key 已等于"从未选择"，无需迁移） |
| `stroke` 与表面分离几乎不可见 | `Theme.swift:68-72` | stroke vs panel **1.25/1.24**；panel vs background **1.08/1.09**；侧栏搜索框（`MainShellView.swift:114-127`）elevated on panel@60% **约 1.02–1.09 且无描边** → 输入框范围不可感知。3:1 的发丝线需要 `#949494`，不 macOS；务实做法是给**交互**边界单独 `Theme.controlBorder`（0.28/0.24） |
| scrubber 滑块 vs 已播放轨道 1.91:1 | `PlayerScrubber.swift:66-69` | 播放器强制 dark，accent=`#5CC7FA`，白滑块 **1.91**。滑块比轨道高所以大部分落在面板上，但左半边会"溶掉"。改 `knob.fill(Theme.background)`（10.19:1）或加 1pt 环 |
| 硬编码色绕过色板 | `MainShellView.swift:91`（紫渐变 `Color(red:0.45,0.42,0.95)`）、`Theme.swift:116`（卡片阴影黑 0.18 在深色下无效）、`JellyfinDetailPage.swift:215-216`（hero 内 `.white.opacity(0.92)` 胶囊） | 渐变在深色主题下从亮蓝到中紫，仅靠深色字形勉强可读；卡片悬停在深色下只剩缩放反馈 |
| 两处"深色"真相源，存在首帧闪烁 | `PlayerView.swift:94-96` + `PlayerChromeHost.swift:24-36` + `Theme.swift:78-82` | `Theme.*` 是 `NSColor`，跟随 **AppKit appearance** 而非 SwiftUI 环境；在 `viewDidMoveToWindow` 之前 `Theme.accent` 仍解析为明亮值 → chrome 有一帧 `#0B6FD1`。修法：单一 owner，删掉冗余的 `.preferredColorScheme(.dark)` |
| 无对比度回归测试 | `Tests/OpenFuseCoreTests/`（`grep -i Theme` 无匹配） | 暴露原始 hex 对，加一个 Core 测试断言 ~10 组必守组合 |

---

## 3. 无障碍与键盘

### 3.1 P1

**[P1] 两个 overlay 视觉上是模态，语义上不是** — `BrowserView.swift:87-105`、`PlayerView.swift:1276-1345`
都是 `.overlay` + 遮罩 + `.onTapGesture` 关闭，没有 `.accessibilityAddTraits(.isModal)`、没有焦点转移、没有焦点约束。VoiceOver 可以走进遮罩后的网格/播放器。
修法：加 `.isModal` trait 并在 appear 时移动 first responder；或直接改成 `.sheet`（`PlaybackInfoSheet` 已是正确范式）。

**[P1] `NSAccessibility.post` 全库 0 处** — `MainShellView.swift:66-79`、`:281-282`、`BrowserView.swift:1277-1281`、`PlayerVolume.swift:59-77`
`StatusToast`（承载凭据/Keychain/来源丢失等失败，6 秒自动消失）、表单内联错误、音量 HUD 全部只有 label 没有实时播报。VoiceOver 用户提交表单或丢来源时**完全静默**。
修法：消息变化时 post `.announcementRequested`；表单错误用 `.accessibilityHint` 关联到出错字段。

**[P1] 18 个无名称的图标按钮** — 完整清单见附录 A
最严重的是三个一模一样的 `Trash`（`HomeView.swift:1561,1608,1837`）和四个无标签的返回按钮（`BrowserView.swift:116`、`JellyfinView.swift:65`、`LibraryView.swift:254`、`PlayerView.swift:1291`）。
修法：`.accessibilityLabel("移除 \(source.name)")` / `"返回"` / `"关闭"`，并给同组装饰 `Image` 加 `.accessibilityHidden(true)` 防止泄漏进复合标签。

### 3.2 P2

| 问题 | 位置 | 修法 |
| --- | --- | --- |
| Reduce Motion 仅 1 处（全库唯一） | `Theme.swift:100-124`；缺失于 `MainShellView.swift:38-40,44,68,103`、`ExpandableOverview.swift:70`、`PlayerView.swift:38,47,98` | 滑入/缩放类过渡全部按环境变量置 nil，保留淡入 |
| 网格无方向键导航、无 focus engine | `.focusable`/`FocusState` 在播放器外 **0 处**；`HomeView.swift:1227,1433,1629`、`BrowserView.swift:274`、`JellyfinView.swift:154`、`PlexBrowserView.swift:40,138,267` | 每格一次 Tab，无空间移动（项目已记录为 0.9.14 遗留，`plans/ux-polish-0.9.14.md:64`）。从 `BrowserView` / `HomeView` 起加 roving `FocusState` + ←→↑↓ |
| 布局切换的分段控件无段名 | `BrowserView.swift:305-310` | 裸 `Image` tag + `.labelsHidden()`，读作 "Square Grid 2x2"/"List Bullet"。改用 `Label(...).labelStyle(.iconOnly)` 或给 tag 加 label |
| 音量 / 字幕偏移反馈纯视觉 | `PlayerVolume.swift:59-77`、`PlayerView.swift:56-70` | HUD `allowsHitTesting(false)` 且无播报；加 announcement 或给 HUD 实时 value |
| 侧栏先于内容，每页 7 次 Tab | `MainShellView.swift:32-42` | 可接受；若在意可加 `.accessibilitySortPriority` |

**键盘覆盖情况（摘要）**：窗口缩放/⌘O/⌘,/全屏/±10s/上一下一集/跳转时间/返回来源 都有快捷键 ✅；**静音、字幕轨、音轨、倍速、音频输出、字幕偏移、网格↔列表、显示其他文件、返回上级、侧栏收起、首页/媒体库/文件切换 全部只能鼠标** ❌。其中 ⌘1-⌘3 已被窗口缩放占用、⌘[ / ⌘R 空闲可用。

---

## 4. 表单与弹窗

### 4.1 P1

**[P1] 更新密码模式可提交空密码并覆盖 Keychain** — `BrowserView.swift:1314`
`isUpdate` 模式下 `url` 预填自 `existing.baseURL`（`:1239`），三个标识字段被禁用（`:1264-1270`），于是 `.disabled(isBusy || url.isEmpty)` 在 `SecureField` 为空时**仍然是启用状态**。`AppModel.addSource` 无空密码守卫（`AppModel.swift:738-756`），`CredentialStore.save` 照写不误（`Credentials.swift:83-103`）—— 若服务器对匿名 PROPFIND 应答，**可用的 Keychain 密码会被替换成 `""`**。
修法：`.disabled(isBusy || url.isEmpty || (isUpdate && password.isEmpty))`，字段加"必填"提示。

**[P1] 提交中取消，来源仍然被创建并跳转** — `BrowserView.swift:1259` / `JellyfinView.swift:302`
取消按钮在 `isBusy` 时仍启用；被遗弃的 `submit()` 继续跑到 `.close`，执行 `dismiss()` + `model.browse(source)`。用户在慢速 WebDAV/Jellyfin 登录中按 Esc，会被丢进一个他以为已取消的来源；`.showWarning` 分支还会写进已销毁的视图而静默丢失。
修法：`isBusy` 时禁用取消，或置 `cancelled` 标志并在每个 `await` 后 `guard !cancelled`。

**[P1] Jellyfin 切换用户失败即关闭 sheet，错误只剩 6 秒 toast** — `SettingsView.swift:139-150`
`_ = await model.switchJellyfinUser(...)` 丢弃返回值，`dismiss()` 无条件执行；失败信息进 `statusMessage` 并在 6 秒后消失（`MainShellView.swift:235,277`）。用户无法就地重输密码。
修法：照抄 `AddJellyfinSheet.submit()` —— 保留 `@State errorMessage`，仅在返回非 nil 时 `dismiss()`。

**[P1] 表单错误无关联、无播报、无焦点移动** — `BrowserView.swift:1277-1281`、`JellyfinView.swift:322-326`
错误只是 `Form` 下方一行 `Text`：焦点不动、出错字段无 `.accessibilityHint`、无 announcement。对应指南 `accessible-error-announcement`。
修法：`AccessibilityNotification.Announcement(message).post()`（macOS 14 可用，`Package.swift:46`）＋ `@FocusState` 移到出错字段 ＋ 字段 `.accessibilityValue("错误：…")`。

**[P1] Plex token 与 SMB 密码完全没有更新路径** — `HomeView.swift:1559-1565,1606-1611`
WebDAV 有"更新密码…"、Jellyfin 有"切换用户…"，但 Plex token / SMB 密码是写一次即固化。过期后唯一出路是"移除来源"，而那会连带删除该来源的媒体库索引（`AppModel.swift:1483` `removeSMBSource`），然后重新添加、重新扫描。
修法：加"更新凭据…" sheet，复用 `AddSourceSheet(existing:)` 的形状，并放进下面提到的 Settings「来源」区。

### 4.2 P2

| 问题 | 位置 | 修法 |
| --- | --- | --- |
| 重输字段后旧错误仍显示 | `BrowserView.swift:1342`、`JellyfinView.swift:364` | `errorMessage` 只在 submit 开始时清空；加 `.onChange(of: password)` 等清空 |
| Plex / SMB 的删除按钮无标签无 tooltip | `HomeView.swift:1559-1564,1606-1608` | 只有 Jellyfin 行有 `.help`（`:1510`） |
| "清除本地覆盖"无确认、无撤销，且无覆盖时也可点 | `LibraryView.swift:496-499` | `.disabled(... == nil)` + `confirmationDialog`（照抄来源移除的写法） |
| "切换并重新扫描"先删旧来源、索引和 token，再扫描 | `SettingsView.swift:139` → `AppModel.swift:1567-1583` | `removeJellyfinSource` 在 `scanJellyfinSource` 之前执行；扫描失败即无法回退。先确认，或保留旧来源直到新扫描返回非空 |
| 禁用态未说明原因；缺 scheme 的 URL 保证往返失败 | `BrowserView.swift:1314`、`JellyfinView.swift:338` | 字段未标必填；粘贴 `192.168.1.10:8096` 按钮仍可点，必然在 `AppModel.swift:739` 失败。提交时归一化（补 `https://`）或失焦内联校验 |
| Esc 静默丢弃已输入凭据 | 全库 `interactiveDismissDisabled` **0 处** | 加 `interactiveDismissDisabled(有任一输入)` 或关闭前确认 |
| 全局 toast 是唯一失败通道，6 秒即消失且不播报 | `MainShellView.swift:235,274-282` | `offersRetry` 时取消自动消失、悬停重置计时、变化时 announcement |
| Settings 没有"来源"区，来源管理藏在首页 | `SettingsView.swift:49-107` | 分区是 外观 / 影视资料 / 关于 / Jellyfin 用户（且仅当 `!jellyfinSources.isEmpty` 才渲染）。用户预期放凭据和连接的地方反而没有 WebDAV/SMB/Plex。加顶部"来源"区（浏览 / 移除… / 更新凭据…），并移到"关于"之上 |
| 四个近似的新增表单行为漂移 | `HomeView.swift:1904-1915`（Plex）、`:1950-1975`（SMB） | Plex/SMB 用按钮文案变化表示进行中，WebDAV/Jellyfin 用旁挂 spinner；`AddSMBSheet` 用 `Int(port) ?? 445` 静默吞掉非法端口。抽一个 `CredentialFormSheet` 外壳（标题/字段/busy/错误/提交）防止再次漂移 |

---

## 5. 性能与感知速度

先说做对的（不要动）：`ImageLoader.swift:250-264` 用 `CGImageSourceCreateThumbnailAtIndex` + `kCGImageSourceShouldCacheImmediately` 在 `Task.detached` 里降采样 —— 原始图从不全尺寸解码、从不在主线程；占位全部预留尺寸（`HomeView.swift:1700-1704`、`BrowserView.swift:922-926`、`:1088`、`LibraryView.swift:82,178`）；请求按图片身份合并、token 轮换不重取（`ImageLoadPolicy.swift:11-13,34-47`）；spinner 延迟 400ms（`RemoteImage.swift:64-68`）。

### P1

**[P1] 下载与解码从不取消，且无并发上限** — `ImageLoader.swift:166-171`
`Task { @MainActor … }` 是非结构化任务，不继承取消；`await task.value` 在被取消时也不会提前恢复。`LazyVGrid`（`BrowserView.swift:274`、`LibraryView`、`HomeView.swift:1227`）里每张滑出视野的卡片都会把下载 + 写盘 + prune 跑完，每次解码又是一个无界的 `Task.detached(priority: .userInitiated)`（`:251`）。快滑 200 项 = 200 个下载排在 4 socket 后面 + 200 个并发 ImageIO 解码 —— 这正是滚动卡顿的来源（INP/CWV 等价）。
修法：按 `inFlight` key 引用计数 waiter，计数归零即取消；`withTaskCancellationHandler` 包裹注册；解码走 actor 或 `OperationQueue(maxConcurrentOperationCount ≈ 3)`。

**[P1] 每次下载后全量重扫并 stat 整个磁盘缓存** — `ImageLoader.swift:197-200` → `:266-284`
每次下载完成都 `await Task.detached { write; prune(...) }.value`，而 `prune` 对缓存目录里**每个文件**做 `contentsOfDirectory` + `resourceValues`（上限 1500 文件，`:58`）。40 张海报 = ~60,000 次 `stat` + 40 次全目录扫描，而且 prune 是被 await 的，所有 waiter 都被它卡住。冷缓存下这是"这个文件夹为什么 4 秒才填满"的可观份额。
修法：摊销 —— 每 32 次写或每 60 秒定时 prune；先用缓存的 `count`/`bytes` 计数器判断再枚举。

**[P1] `maxPixelSize(pointSize:scale:)` 写好了、测过了、无人调用；所有站点写死 bucket** — `ImageLoadPolicy.swift:21` vs `BrowserView.swift:922`、`HomeView.swift:1724`、`LibraryView.swift:23`
生产代码调用点数：**0**（只有 `Tests/.../ImageLoadPolicyTests.swift:36-42` 用过）。后果是 Retina 下真实欠采样：网格卡最宽 230pt（`GridItem(.adaptive(minimum:170, maximum:230)`，`BrowserView.swift:274`）@2x 需 460px，却只给 `maxPixelSize: 256` → 约 1.8× 放大；`HomeView.swift:1724` 用 512px 填 340pt 卡；`LibraryView.swift:23` 用 512px 填 280pt 高海报（@2x 需 560px）。**海报发虚会被当成"服务器图片质量差"**。
修法：从实际布局几何调 `ImageLoadPolicy.maxPixelSize(pointSize:scale:displayScale)`；至少把 `:922` 提到 512、`:1724` 和 `LibraryView:23` 提到 1024。

**[P1] `file://` 路径绕过 in-flight 合并，同一文件被并发读取解码 N 次** — `ImageLoader.swift:153-157`
`url.isFileURL` 分支读 `Data(contentsOf:)` 后**在 `inFlight` 查询（`:162`）之前就 return** 了；内存缓存也救不了，因为 N 个调用者同时 miss。这正好打在最热的本地图路径上：`EpisodeThumbnailProvider` 给 `ImageLoader` 的集帧 `file://` URL（`EpisodeThumbnailProvider.swift:101-107`，出现在 `BrowserView.swift:1082` 的帧条和 `HomeView.swift:1724` 的续看卡）。同一帧同时出现在帧条和网格里 → `Data(contentsOf:)` + 完整 ImageIO 解码跑两遍。
修法：把 `inFlight` 查询/注册移到 `isFileURL` 分支**之上**。

**[P1] Jellyfin trickplay 图集每次 hover 都在主线程完整解码** — `ThumbnailProvider.swift:262-272`
`NSImage(data:)` + `tile.cgImage(forProposedRect:context:hints:)` 位于 `@MainActor` 方法内。典型 trickplay tile 是 10×10 的 320×180 网格（≈3200×1800 ≈ 23MB RGBA），而 `tile.cgImage(…)` 会**在裁剪前解码整张 JPEG** —— 就在用户拖进度条的时候，在主线程。这是本组里最明确的 INP/阻塞主线程问题。
修法：把 tile 字节交给已有的离线程路径（`ImageLoader.decode(data, maxPixelSize: info.width * info.tileWidth)` 或 `CGImageSourceCreateThumbnailAtIndex` in `Task.detached`），再裁 `CGImage`（很便宜，可留在离线程）。`ThumbnailProvider.swift:145`、`:228` 同病。

**[P1] `AppModel` 在首帧绘出前做完所有启动 I/O** — `HomeView.swift:9` → `AppModel.swift:320-357`
`@StateObject private var model = AppModel.shared` 在 `App` 构造期求值。`init` 里构造 7 个 JSON store（各做 `Data(contentsOf:)` + 全量 `JSONDecoder`，`PlaybackStore.swift:130-137`），跑 `CredentialStore.migrateLegacyStore()`（每个凭据一次同步 Keychain XPC 往返），`refreshRecent()`（对**全部**历史排序取 200，`:368-370`），再 `reloadLibrary()`。窗口要等这一切做完才出现。
修法：`snapshot` 懒加载（`init` 只存 `fileURL`）；凭据迁移挪到 `applicationDidFinishLaunching` 之后的 `Task.detached(priority: .utility)`；`recent` 异步填充，让首帧是"空但正确"的。

### P2

| 问题 | 位置 | 说明 |
| --- | --- | --- |
| 元数据头部在绘制后插入，把网格推下约 77pt | `BrowserView.swift:235-273` | 加载中是 `.padding(.vertical, 10)` 的小 spinner（`:245-256`），落地后换成 62×93 海报头（`:235-243`）。用户已开始滚动时会跳。按加载完成后的真实高度预留骨架 |
| 打开季目录先渲染通用网格再整页替换 | `BrowserView.swift:229-233`、`:815-826` | `isSeasonDetail` / `seasonPreview` 只在元数据返回后才为真。点击落在窗口期会打开错的东西，替换读起来像"刷新"而非"过渡"。用 `VideoNaming.seasonNumber(fromFolder:)` + `episodeEntries`（`:340-355` 已有）先决定页型 |
| 失败的图片粘住 5 分钟且视图无重试入口 | `RemoteImage.swift:78-84`、`ImageLoader.swift:48,147-151` | `negativeTTL = 5*60`，`.task(id:)` 只在视图重建时重跑 → 启动时网络抖动 = 永久空白卡片。加点击重试；transport 错误缩短 TTL，只对 404/401 保留 5 分钟 |
| `PlayerCacheHUD` 无延迟无最短显示时间，会闪 | `PlayerCacheHUD.swift:13` | 本地 seek 缓冲 60ms 也会画出一整块居中面板；`.transition(.opacity)`（`:35`）没有配套 `.animation`，是"啪"地出现。照 `RemoteImage.swift:64-68` 的做法：连续 250ms 才显示，显示后至少 500ms |
| `PlayerLoadingView` 是裸 spinner | `PlayerLoadingView.swift:50-66` | 远端源可能要几十秒，画面只有不定长 `ProgressView` + 标题 + 固定文案 "正在准备播放…"，无耗时、无阶段、无视觉连续性。此刻海报通常已在 `ImageLoader` 内存缓存里 —— 直接拿来做暗化背景，用 `PlaybackTrace.mark(…)` 已有的 marker 驱动 2–3 段文案 |
| 占位色用 `String.hashValue % 360`，每进程加盐 | `LibraryView.swift:65`、`HomeView.swift:1695` | 每次启动卡片兜底色都不同，缓存/未缓存两张卡还会打架。改用稳定哈希（仓库里已有 `EpisodeThumbPolicy` 的 FNV-1a 和 `ImageLoadPolicy.digest`） |
| `ImageLoader.removeAll()` / `clearDisk()` 是死代码 | `ImageLoader.swift:105-113` | 全库只有定义、无调用。删来源 / 轮换密码 / 覆盖海报后仍显示旧图。从 `removeSource` / `requestPasswordUpdate` 调用 `removeAll()`，并从 Settings 暴露 `clearDisk()` |

---

## 6. 浏览与首页

先说做对的：卡片标题 `.lineLimit(2, reservesSpace: true)`（`BrowserView.swift:520`、`JellyfinView.swift:216`、`LibraryView.swift:112`）+ `GridItem(alignment: .top)` 保证行高不抖；面包屑是可跳转的规范栈，根目录时返回箭头变成 ×（`BrowserView.swift:106-140`、`JellyfinView.swift:52-80`）；文件夹加载用 `loadToken` 防止迟到响应覆盖已离开的目录（`BrowserView.swift:735-745`）；`ExpandableOverview` 只在实测溢出时才长出展开按钮（`ExpandableOverview.swift:38-96`）；WebDAV 有「只剩字幕文件」这类专门文案（`BrowserEntryVisibility.swift:13-18`）。

### P1

**[P1] 首页空态对已有媒体库的用户误判** — `HomeView.swift:1075`（`model.recent.isEmpty` → `emptyState`），文案见 `:1277-1330`
有 500 部作品、4 个来源，但从未播放过任何一部的用户，会看到「从这里开始」+ 打开文件 / 添加 WebDAV / 添加 Jellyfin —— 等于要求他配置自己已经配置过的东西。
修法：拆判据 —— `model.libraryWorks.isEmpty && 所有来源为空` 才显示 `emptyState`；否则显示「还没有播放记录」+ 一个「浏览媒体库」按钮（`model.sidebarDestination = .library`）。

**[P1] 全部看完后首页只剩标题 + 空网格** — `HomeView.swift:1075` vs `:1208-1227`
空态判据用 `model.recent`，但网格渲染的是 `visibleRecent`，后者会过滤掉「已看完」与「零进度」（`ContinueWatching.swift:11-13`）。看完一部片，首页就变成「继续观看 · 0 个继续观看 · 查看全部」压在空白上。
修法：改用 `visibleRecent.isEmpty` 做判据，显示「暂无可续播」+ 历史入口。

**[P1] 媒体库筛选无结果时页面彻底空白，且计数不跟着筛** — `HomeView.swift:1407`（`if model.libraryWorks.isEmpty`）、计数 `:1344`、网格 `:1438`
`visibleLibraryGroups` 可以为空而 `libraryWorks` 不为空（`AppModel.swift:2287-2338`），于是查询/筛选零命中时工具栏下方**什么都不渲染**；同时标题仍显示未筛选的 `libraryWorkCount` / `libraryEpisodeCount`（`AppModel.swift:1826`），读起来是「3 个作品」配零张卡。
修法：加 `else if model.visibleLibraryGroups.isEmpty { noResults }`，显示查询词、当前筛选条件和一个「清除筛选」按钮；筛选态下标题改成 `N / 总数`。

**[P1] 选择态与当前集仅靠颜色传达** — `BrowserView.swift:1094`（`stroke(isSelected ? Theme.accent : .clear)`）、`JellyfinDetailPage.swift:337-345`
全库唯一的 `.accessibilityAddTraits(.isSelected)` 在 `PlayerView.swift:1214`。集数条用描边 + 标题着色表示「当前集」，对色觉障碍用户与 VoiceOver 都等于没有信号。
修法：加 `.accessibilityAddTraits(isSelected ? .isSelected : [])`，并在选中卡上加一个勾选角标。

### P2

| 问题 | 位置 | 说明 / 修法 |
| --- | --- | --- |
| 打开文件夹时整页被一个 spinner 替换（工具栏与元数据头一起消失） | `BrowserView.swift:188-191` | 每次进目录都丢掉 `layoutBar`（`:298`）与 `DirectoryMetadataHeader`（`:226-241`），导航闪一下、布局切换按钮跳位置。保留头部 + 工具栏，用 `.redacted(reason: .placeholder)` 等尺寸占位卡盖在旧 `entries` 上。`JellyfinDetailPage.swift:63-68` 同病 |
| 四个网格都没有键盘导航 | `BrowserView.swift:497`、`JellyfinView.swift:173`；`@FocusState`/`focusable`/`onMoveCommand` 在播放器外 **0 命中** | 卡片是普通 `Button`，方向键只能滚动。加 `@FocusState var focused: RemoteEntry.ID?` + `.onMoveCommand` 映射到网格索引 + `ScrollViewReader.scrollTo`（300 项目录尤其关键） |
| 任何网格都不恢复滚动位置 | `HomeView.swift:1433`、`BrowserView.swift:265-286`；`ScrollViewReader`/`scrollPosition` 只在 `JellyfinDetailPage`/`PlayerView` 出现 | 从媒体库深处打开作品再返回就回到顶部；上一级目录后从 0 重新列出。用 `@SceneStorage` 按「目的地 / 来源+路径」记住首个可见 id，appear 时 `scrollTo(anchor: .top)` |
| 媒体库海报高度固定 280pt，宽高比随窗口变化 | `LibraryView.swift:80-83`（`GridItem(.adaptive(minimum:160, maximum:200))`） | 列宽 160→200 配固定 280 高 = 0.57–0.71 的框，2:3 海报在每种窗口尺寸裁得都不一样，与 `JellyfinView.swift:207-209`、`BrowserView.swift:507` 的 `.aspectRatio` 做法不一致。改 `.aspectRatio(2/3, contentMode: .fit)` |
| 侧栏折叠状态按路由重置、不持久化，220pt 手写固定列 | `MainShellView.swift:29`（`@State private var collapsed`）、`:36` | `MainShellView` 在每个 `RootView` 分支里重建（`HomeView.swift:900-927`），折叠 → 进来源 → 返回就自动展开，重启也不保留（对比 `openfuse.browser.layout` 是 `@AppStorage`）。改 `@AppStorage`；更彻底是换成 `NavigationSplitView` + `.navigationSplitViewColumnWidth(min:ideal:max:)`，白拿原生折叠动画、分隔条拖动和 ⌘⌃S |
| 两个搜索框共享同一份状态，一个只在 Return 生效，都没有清除按钮和计数 | `MainShellView.swift:117-131`、`HomeView.swift:1392` | 侧栏搜索框每页都在但只回车才导航，在首页/文件页打字像没反应；媒体库搜索框固定 160pt、无清除、无「n / 总数」。合并成媒体库头部的一个可清除字段，旁边显示筛选计数 |
| 「继续观看」是 ≤4 项的自适应网格，副标题还泄漏内部上限 | `HomeView.swift:1215-1227`、`:1058`、文案 `:1172` | 1180pt 窗口里 4 张卡配 `GridItem(.adaptive(minimum:250, maximum:340))` 大半留白，读起来像网格坏了；标题还写着「最近观看 · 最多 4 项」并把同一事实重复成「N 个继续观看」。改成 `LazyHStack` 横向轨道（`JellyfinDetailPage.swift:313` 已有此模式），文案换成「上次看到这里」/ 真实计数 |
| 卡片只有 hover 没有 press 反馈 | `Theme.swift:105-125` | `CardHoverStyle` 有 hover 缩放，`PlainButtonStyle` 不提供按压态。在 `CardHoverStyle` 里加 `configuration.isPressed` 的透明度/缩放 |
| 来源浏览器内没有目录内筛选 | 全库 `.searchable` **0 命中** | 200 集的季目录只能滚。加本地 `TextField` 过滤 `visibleEntries`（按 `name` / `episodeTitle`） |
| 媒体库详情首帧闪「0 集 · 0 个来源」，且无版本的电影不给播放按钮也不解释 | `LibraryView.swift:349`、`:308-310` | `load()` 是 async 但无 await，第一帧就渲染零计数。计数改到 load 之后渲染；`movieControls` 补 `else` 分支「没有可用版本，请重新扫描 / 编辑匹配」 |
| Plex 下钻页面没有返回/面包屑，也没有空态和重试 | `PlexBrowserView.swift:52-58`、`:32-39`、`:65-88` | 全仓库 `.toolbar`/`.navigationTitle`/`NavigationSplitView` **0 命中**，`PlexSectionView`/`PlexMetadataView` 自绘头部里没有 chevron（关闭按钮只在根视图 `:27`）。另外 `load()` 的 `guard sections.isEmpty else { return }` + 单次 `.task`，加载失败后页面一直坏着。按 `JellyfinView.swift:52-80` 补头部 + 面包屑，按 `BrowserView.swift:198-219` 补错误块（图标 + 文案 + 重试）与「这个服务器没有媒体库」 |
| Plex / SMB 没有 UI 添加入口 | `HomeView.swift:1080-1083`、`:1527`、`:1581`、`MainShellView.swift:204-205` | **README 已声明**「Plex 与 SMB 的支持仍在开发中，暂未在界面中提供添加入口」，属已知限制。但有个副作用值得记：`showAddPlex`/`showAddSMB` 只被「已有来源」分区里的按钮置位，而 `AddSourceMenu` 只列 WebDAV 与 Jellyfin/Emby（`MainShellView.swift:190-197` 的注释正是在说 0.9.8 修过 Jellyfin 的同一个 bug）。一旦通过 CLI 加过一个 Plex 来源，就再也无法从 UI 加第二个。要么补齐入口，要么在分区里显式说明「暂不支持从界面添加」 |

---

## 7. 排版

**[P1] 全部字号硬编码，零语义字体** — `git grep -o "size: [0-9.]*" Sources/OpenFuseApp/*.swift`：`12`×45、`11`×38、`13`×34、`11.5`×34、`10.5`×30、`10`×16、`12.5`×10、`9.5`×4……而 `.font(.title/.body/.headline/...)` 出现 **0 次**。
后果：系统"更大文字"、显示缩放、动态字体全部不生效；10.5–11.5pt 已是 macOS 可读下限，再小没有兜底。
修法：建 `Theme.Font` 语义层（`title / sectionTitle / body / caption / mono`）映射到 `.system` + `@ScaledMetric`，优先替换 `10.5 / 10 / 9.5` 三档（约 50 处）。

**[P2] 正文最小 9.5pt** — `MainShellView.swift:132` 等处，低于 macOS HIG 的 11pt 正文基线。

---

## 8. 优化方案（分三批）

### 批次 A：正确性 + 可用性硬伤（建议下一版全做）

目标：**不改进架构，只修可度量的错误**。约 20 处单文件改动。

1. **播放器交互闭环**：左键播放/暂停 + 显示面板；`PlayerIconButtonStyle` 统一 hover/press；Esc 阶梯修正；暂停时保持控件与光标。
2. **键盘/VoiceOver 可达**：monitor 在 sheet / `NSControl` 时让行；scrubber 加 `.focusable()` + value + adjustable；焦点环。
3. **凭据安全**：更新密码不可提交空值；`isBusy` 时取消要么禁用要么 `guard !cancelled`；Jellyfin 切换失败保留 sheet。
4. **对比度四簇**：明亮 accent → `#0A5FB8`；新增 `Theme.danger` / `Theme.warning` 并替换全部 `.red` / `.orange`；停止对 `secondary` 乘 alpha；缩略图蒙版加强到 ≥0.75 黑。
5. **18 个图标按钮补名称**（附录 A），装饰 `Image` 加 `.accessibilityHidden(true)`。
6. **首页/媒体库状态判据**：空态拆成「没配置」与「没看过」；「继续观看」改用 `visibleRecent`；媒体库补无结果态与筛选计数。

### 批次 B：状态播报 + 系统偏好 + 加载体验

1. **统一播报层**：抽一个 `AccessibilityAnnouncer`（单例 + 去抖），接到 `statusMessage`、表单错误、音量/字幕偏移 HUD、缓冲态、路由切换，对应指南"集中一个 polite 区和一个 assertive 区"。
2. **系统偏好统一入口**：`Theme` 暴露 `reduceMotion` / `reduceTransparency` / `increaseContrast`，替换散落的 `NSWorkspace` 直接读取；补全 6 处动画、顶栏材质、`Theme.stroke`。
3. **默认外观改 `.system`**（或至少提供一个显眼的"跟随系统"引导）。
4. **加载体验**：元数据头预留高度、季目录先定页型、`PlayerCacheHUD` 延迟+最短显示、`PlayerLoadingView` 用缓存海报做背景。

### 批次 C：结构性改进

1. **排版语义层**（`Theme.Font` + `@ScaledMetric`），替换 ~50 处小字号。
2. **网格 roving focus**（`BrowserView` → `HomeView` → `JellyfinView`，←→↑↓ + Home/End）。
3. **图片工作边界**：waiter 计数取消、解码并发上限、prune 摊销、接上 `maxPixelSize(pointSize:scale:)`、`file://` 并入 single-flight、trickplay 离线程、`AppModel` 启动 I/O 异步化。
4. **表单统一外壳** `CredentialFormSheet`，消灭四个近似实现的漂移；加 `interactiveDismissDisabled`。
5. **设置页重排**：新增"来源"区（浏览 / 移除… / 更新凭据…），移到"关于"之上，补 Plex/SMB 凭据更新。
6. **对比度回归测试**：Core 测试断言 10 组必守组合。

---

## Files to modify

按改动量排序（全部位于 `Sources/OpenFuseApp/` 除非注明）：

| 文件 | 涉及 |
| --- | --- |
| `Theme.swift` | accent 值、`danger`/`warning`/`secondaryMuted`/`controlBorder` 槽位、`increaseContrast`、语义字体层、默认 `.system` |
| `PlayerView.swift` | 左键手势、monitor 让行、Esc 阶梯、焦点环、图标样式、播报、Reduce Motion/Transparency、倍速指示、面板拖拽条 |
| `PlayerScrubber.swift` | accessibility 元素/值/adjustable、`.focusable()`、命中区、拖拽预览、缓冲段对比度 |
| `PlayerVolume.swift` | 静音键 44pt、播报 |
| `PlayerLoadingView.swift` | 取消快捷键、xmark 标签、缓存海报背景、阶段文案 |
| `PlayerCacheHUD.swift` | 延迟显示、命中测试、重试按钮 |
| `ImageLoader.swift` | waiter 取消、解码并发上限、prune 摊销、`file://` 并入 single-flight、`removeAll` 接线 |
| `ImageLoadPolicy.swift`（Sources/OpenFuseCore） | `maxPixelSize(pointSize:scale:)` 接入调用点 |
| `ThumbnailProvider.swift` | trickplay 离线程解码（`:145` `:228` `:262`） |
| `BrowserView.swift` | 表单校验/错误播报/取消守卫、加载骨架（保留头部与工具栏）、季页判定、布局分段控件标签、overlay modal 语义、选中态非颜色标记、对比度 |
| `JellyfinView.swift` | 同表单组 + 返回按钮标签 + 错误色 |
| `SettingsView.swift` | 新增"来源"区、用户切换失败保留 sheet、`clearDisk` 入口 |
| `MainShellView.swift` | 侧栏按钮标签、渐变改色板、搜索框边界、toast 播报与重试保持、Reduce Motion、`AddSourceMenu` 补 Plex/SMB 或说明 |
| `HomeView.swift` | 空态判据拆分、缩略图蒙版、删除按钮标签、`@AppStorage` 默认值、启动路径、继续观看改轨道 |
| `LibraryView.swift` | 搜索无结果态与筛选计数、清除覆盖确认、播放/版本按钮标签、稳定哈希、`maxPixelSize`、海报 `.aspectRatio` |
| `PlexBrowserView.swift` | 警告色、返回/面包屑、错误块 + 重试、空媒体库态 |
| `JellyfinDetailPage.swift` | hero 硬编码白胶囊 |
| `PlayerChromeHost.swift` | 深色真相源收敛 |
| `AppModel.swift` | 暂停不隐藏、`seek` 状态、启动 I/O 异步、全屏目标窗口 |
| `Sources/OpenFuseData/Credentials.swift` | 空密码守卫 |

---

## Steps

- [x] A1 `Theme.swift`：明亮 accent → `#0A5FB8`；新增 `danger` `#B3261E` / `warning` `#8A5300`；替换全部 `.red`/`.orange` 文字站点
- [x] A2 停止对 `secondary` 乘 alpha（`BrowserView.swift:1195,745,1123`、`MainShellView.swift:132`）
- [x] A3 `HomeView.swift:1730-1751` 缩略图蒙版加强到 ≥0.75 黑
- [x] A4 `PlayerView.swift:35-58` 左键播放/暂停 + 显示面板
- [x] A5 `PlayerView.swift:210-247` monitor 在 sheet / `NSControl` 时让行
- [x] A6 `PlayerScrubber.swift` 加 `.focusable()` + label/value/adjustable
- [x] A7 `PlayerView.swift:251-261` Esc 阶梯修正
- [x] A8 `AppModel.swift:4665-4676` 暂停时保持控件与光标
- [x] A9 `PlayerIconButtonStyle` 统一 hover/press + 焦点环
- [x] A10 `BrowserView.swift:1314` 更新密码模式禁空提交；`isBusy` 取消守卫
- [x] A11 `SettingsView.swift:139-150` 切换用户失败保留 sheet
- [x] A12 附录 A 的 18 个按钮补 `.accessibilityLabel`
- [x] A13 首页空态拆成"没配置"/"没看过"，继续观看改用 `visibleRecent`
- [x] A14 媒体库补 `visibleLibraryGroups.isEmpty` 无结果态 + 筛选计数
- [x] A15 选中态与当前集补 `.isSelected` trait + 勾选角标
- [x] B1 `AccessibilityAnnouncer` 接入 5 条状态通道
- [ ] B2 `Theme` 统一 `reduceMotion`/`reduceTransparency`/`increaseContrast`，补全 6 处动画 + 顶栏 + `stroke`
- [x] B3 默认外观改 `.system`
- [x] B4 `BrowserView.swift:245` 元数据骨架等高；`:229` 季页先定页型
- [x] B5 `PlayerCacheHUD.swift` 250ms 延迟 + 500ms 最短显示
- [x] B6 `PlayerLoadingView.swift` 缓存海报背景 + 阶段文案 + Esc 取消
- [x] C1 `Theme.Font` 语义层 + `@ScaledMetric`，替换 10.5/10/9.5 三档
- [x] C2 网格 roving focus（Browser → Home → Jellyfin）
- [x] C3 `ImageLoader` waiter 取消 + 解码并发上限 + prune 摊销 + `file://` 并流
- [x] C4 接上 `ImageLoadPolicy.maxPixelSize(pointSize:scale:)`（`:922` `:1724` `LibraryView:23`）
- [x] C5 `ThumbnailProvider` trickplay 离线程
- [x] C6 `AppModel` 启动 I/O 异步化
- [x] C7 `CredentialFormSheet` 统一外壳 + `interactiveDismissDisabled`
- [x] C8 Settings "来源"区 + Plex/SMB 更新凭据
- [x] C9 对比度回归测试（10 组必守组合）

---

## Verification

### 自动化

```bash
# 逻辑回归（改动必须保持绿）
swift test
swift test --filter PlayerRoutePolicyTests   # SourceFormStep 契约，A10 需扩展用例
swift test --filter ImageLoadPolicyTests     # maxPixelSize 接入 C4
swift test --filter FloatingPanelTests       # 面板几何
swift test --filter VolumeMathTests PlayerKeyActionTests ThumbnailMathTests

# 对比度回归（C9 落地前，先手工跑）
python3 - <<'PY'
def lin(c):
    c/=255; return c/12.92 if c<=0.04045 else ((c+0.055)/1.055)**2.4
def L(h): r,g,b=(h>>16)&255,(h>>8)&255,h&255; return .2126*lin(r)+.7152*lin(g)+.0722*lin(b)
def cr(x,y):
    a,b=sorted((L(x),L(y))); return round((b+.05)/(a+.05),2)
P={'bg':(0xF5F6F8,0x0B0D11),'bgAlt':(0xE9EEF6,0x0E1219),'panel':(0xFFFFFF,0x15181E),
   'elev':(0xE8EDF3,0x1D2128),'accent':(0x0B6FD1,0x5CC7FA),'warm':(0xB26A00,0xFAB840),
   'text':(0x111820,0xEDF2FA),'sec':(0x5C6674,0x94A0B0)}
for i,m in enumerate(('light','dark')):
    print(m, 'accent/elev', cr(P['accent'][i],P['elev'][i]),
               'accent/bgAlt', cr(P['accent'][i],P['bgAlt'][i]),
               'warm/panel',   cr(P['warm'][i],P['panel'][i]),
               'white/accent', cr(0xFFFFFF,P['accent'][i]))
PY
```

### 手工（必须真机，子代理无法执行）

| 场景 | 步骤 | 期望 |
| --- | --- | --- |
| 键盘单独 | 关闭鼠标，用 Tab/←→↑↓/Space/Esc/Return 走完 首页 → 网格 → 详情 → 播放 → 字幕菜单 → 返回 | 全程可达，焦点环可见，Esc 不误杀播放 |
| VoiceOver | ⌘F5 开 VO，走同一条路径 | scrubber 可调、错误被播报、三个 Trash 读作"移除 X" |
| 减少动态效果 | 系统设置 → 辅助功能 → 显示 → 减弱动态效果 | 侧栏/面板/HUD 无位移，仅淡入 |
| 增强对比度 | 同上 → 提高对比度 | 卡片边界可见，错误文字加深 |
| 减弱透明度 | 同上 → 降低透明度 | 顶栏与面板均不透明 |
| 默认外观 | 删 UserDefaults `openfuse.appearance`，系统设深色后冷启动 | 首帧即深色，无浅色闪 |
| 大字号 | 系统设置 → 显示器 → 更大文字 | 文字随设置放大，不裁切 |
| 滚动卡顿 | 远端 WebDAV，200 项目录，快速上下滑 | 无长时间空白、无主线程卡顿；`OPENFUSE_DEBUG_IMAGES=1` 日志里 `ms` 正常 |
| Retina 清晰度 | 同一目录对比修复前后海报 | 网格海报不发虚 |
| 表单 | 添加来源：空密码进入更新模式；慢速登录中点取消；输入非法 URL | 按钮禁用且有说明；取消不创建来源；错误被播报且焦点跳到出错字段 |
| 首页空态 | 有来源有媒体库但无播放历史，启动 | 显示"还没有播放记录"+ 浏览媒体库，而不是让你重新添加来源 |
| 看完一部 | 把一部片看到结尾后回首页 | 不出现"继续观看 · 0"压空白 |
| 筛选无结果 | 媒体库搜一个不存在的词 | 出现无结果态 + 清除筛选，标题计数为 0 / 总数 |
| 导航连续性 | 深层文件夹 → 返回；滚到 200 项中部 → 打开 → 返回 | 不闪白页、滚动位置保持 |

### 已有验收脚本复用

`Scripts/run-ux-polish.sh`、`run-player-ui.sh`、`run-player-interactions.sh`、`run-player-responsiveness.sh`、`run-ipad-layout.sh`、`run-grid-alignment.sh`、`run-chrome-auto-hide.sh`、`run-image-loading.sh`、`run-editing-acceptance.sh` —— 批次 A/B 的改动应全部保持通过。

---

## 附录 A · 缺少可访问名称的交互控件（18 个）

| # | 控件 | 位置 | 当前 AX 名 | 建议 |
| --- | --- | --- | --- | --- |
| 1 | 侧栏展开 | `MainShellView.swift:44-53` | "Sidebar Left" | 展开侧边栏 |
| 2 | 侧栏收起 | `MainShellView.swift:103-109` | "Sidebar Left" | 收起侧边栏 |
| 3 | Toast 关闭 ✕ | `MainShellView.swift:254-263` | "Xmark" | 关闭提示 |
| 4 | 浏览器返回/关闭 | `BrowserView.swift:116` | "Xmark"/"Chevron Left" | 返回 + `.help` |
| 5 | 刷新目录 | `BrowserView.swift:167-180` | "Arrow Clockwise" | 刷新目录 |
| 6 | 布局分段（2 段） | `BrowserView.swift:305-310` | "Square Grid 2x2"/"List Bullet" | 网格 / 列表 |
| 7 | 播放错误关闭 ✕ | `BrowserView.swift:664-676` | "Xmark" | 关闭错误提示 |
| 8 | Jellyfin 返回/关闭 | `JellyfinView.swift:65` | "Xmark"/"Chevron Left" | 返回 + `.help` |
| 9 | Jellyfin 刷新 | `JellyfinView.swift:114-120` | "Arrow Clockwise" | 刷新 |
| 10 | Jellyfin 来源删除 | `HomeView.swift:1504-1510` | "Trash" | 移除 <name> |
| 11 | Plex 来源删除 | `HomeView.swift:1558-1564` | "Trash" | 移除 <name> |
| 12 | SMB 来源删除 | `HomeView.swift:1605-1610` | "Trash" | 移除 <name> |
| 13 | 历史行删除 | `HomeView.swift:1833-1840` | "Trash" | 从历史移除 <title> |
| 14 | 媒体库返回 | `LibraryView.swift:249-258` | "Chevron Left" | 返回 + `.help` |
| 15 | 单集播放 | `LibraryView.swift:400-409` | "Play Circle" | 播放第 N 集 |
| 16 | 多版本播放菜单 | `LibraryView.swift:411-425` | "Play Circle" | 选择版本播放 |
| 17 | 文件夹列表关闭 ✕ | `PlayerView.swift:1290-1297` | "Xmark" | 关闭列表 |
| 18 | 加载页取消 ✕ | `PlayerLoadingView.swift:10-21` | "Xmark" | 取消加载 |

---

## 附录 B · 键盘覆盖矩阵

| 区域 | 动作 | 快捷键 | 状态 |
| --- | --- | --- | --- |
| 应用 | 打开文件 / 设置 | ⌘O / ⌘, | ✅ |
| 窗口 | 正常/半屏/双倍/适合/缩小/放大/最大化 | ⌘1 ⌘0 ⌘2 ⌘4 ⌘- ⌘= ⌘3 | ✅ |
| 窗口 | 总在最前 | ⌃⌘T | ✅ |
| 播放 | 播放/暂停 | Space, ⇧⌘P | ✅ |
| 播放 | 快退/快进 10 秒 | ←/→, ⇧⌘[ / ⇧⌘] | ✅ |
| 播放 | 上一集/下一集 | ⇧← / ⇧→ | ✅ |
| 播放 | 音量 ±5% | ↑/↓ | ⚠️ 仅 monitor，无菜单项 |
| 播放 | **静音** | — | ❌ |
| 播放 | 全屏 | F, ⌃⌘F | ✅ |
| 播放 | 跳转到时间 | ⇧⌘T | ✅ |
| 播放 | 返回来源 | Esc, ⇧⌘B | ✅ |
| 播放 | **任意定位/拖拽** | — | ❌ 进度条不可聚焦 |
| 播放 | **字幕轨/音轨/倍速/音频输出/字幕偏移** | — | ❌ 仅菜单栏 |
| 播放 | **同文件夹选集/播放信息/面板位置** | — | ❌ |
| 浏览 | **网格↔列表** | — | ❌ |
| 浏览 | **显示其他文件** | — | ❌ |
| 浏览 | **返回上级** | — | ❌（⌘[ 空闲） |
| 浏览 | **刷新** | — | ❌（⌘R 空闲） |
| 首页 | **首页/媒体库/文件切换** | — | ❌（⌘1-⌘3 已被占用） |
| 首页 | **侧栏收起/展开** | — | ❌ |
| 弹窗 | 取消 / 确定 | Esc / Return（13 处） | ✅ |
