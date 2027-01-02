import OpenFuseData
import SwiftUI

struct MobileAboutView: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @AppStorage("openfuse.appearance") private var appearance = "system"
    @AppStorage("openfuse.playbackEngine") private var playbackEngine = "auto"
    @AppStorage("openfuse.jellyfinMode") private var jellyfinMode = "direct"
    @AppStorage(PlaybackCachePreference.defaultsKey) private var playbackCache = PlaybackCachePreference.automatic.rawValue
    @AppStorage("openfuse.spoilerProtection") private var spoilerProtection = false
    @AppStorage(MetadataLanguage.settingsKey) private var metadataLanguage = MetadataLanguage.systemIdentifier
    @AppStorage("openfuse.metadataPrefetch") private var metadataPrefetch = true
    @AppStorage("openfuse.tmdbAPIKey") private var tmdbAPIKey = ""
    @AppStorage("openfuse.omdbAPIKey") private var omdbAPIKey = ""

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.13.0"
    }

    private var metadataLanguageStatus: String {
        if metadataLanguage == MetadataLanguage.systemIdentifier {
            return "跟随系统：\(MetadataLanguage.displayName(for: MetadataLanguage.current().identifier))"
        }
        return "当前：\(MetadataLanguage.displayName(for: metadataLanguage))"
    }

    var body: some View {
        Form {
            Section("外观") {
                Picker("主题", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("明亮").tag("light")
                    Text("深色").tag("dark")
                }
                .pickerStyle(.segmented)
                caption("播放器始终使用深色背景。")
            }

            Section("播放") {
                Picker("播放引擎", selection: $playbackEngine) {
                    Text("自动（MP4 用 AVPlayer，MKV/ASS 用 libmpv）").tag("auto")
                    Text("优先 libmpv（完整字幕样式）").tag("mpv")
                    Text("优先 AVPlayer").tag("avplayer")
                }
                Picker("Jellyfin 播放方式", selection: $jellyfinMode) {
                    Text("优先原画直连（MKV 走 libmpv）").tag("direct")
                    Text("优先服务器转码 HLS").tag("transcode")
                }
                Picker("网络预缓存", selection: $playbackCache) {
                    ForEach(PlaybackCachePreference.allCases) { choice in
                        Text(choice.label).tag(choice.rawValue)
                    }
                }
                caption("当前目标：\(PlaybackCacheConfiguration.durationText(PlaybackCacheConfiguration.current(isMobile: true).seconds))。自动按设备内存选择 2–5 分钟，并限制内存占用；对之后开始播放或切集生效。")
                Toggle("防剧透", isOn: $spoilerProtection)
                caption("隐藏未看影片的简介。")
            }

            Section("影视资料") {
                Picker("资料语言", selection: $metadataLanguage) {
                    Text("跟随系统").tag(MetadataLanguage.systemIdentifier)
                    ForEach(MetadataLanguage.selectableIdentifiers, id: \.self) { id in
                        Text(MetadataLanguage.displayName(for: id)).tag(id)
                    }
                }
                .onChange(of: metadataLanguage) { _, _ in
                    model.metadataLanguageDidChange()
                }
                caption(metadataLanguageStatus)

                Toggle("自动下载影视资料", isOn: $metadataPrefetch)
                    .onChange(of: metadataPrefetch) { _, isOn in
                        if isOn {
                            model.startMetadataPrefetchIfNeeded()
                        } else {
                            model.stopMetadataPrefetch()
                        }
                    }
                caption("后台从公开影视资料源（TVmaze / Wikipedia / Wikidata / Bangumi）获取简介、海报和每集标题，无需 API Key；只向公开网站发送片名和年份，不会发送服务器地址或文件路径，播放视频时会自动暂停。")

                Button("立即更新全部影视资料") {
                    model.startMetadataPrefetchIfNeeded(force: true)
                }
                if let status = model.metadataStatus {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(MobileTheme.secondary)
                    if let fraction = model.metadataFraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                    }
                    Button("停止", role: .cancel) {
                        model.stopMetadataPrefetch()
                    }
                }

                DisclosureGroup("可选 API Key（高级）") {
                    TextField("TMDB API Key", text: $tmdbAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("OMDb API Key", text: $omdbAPIKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    caption("留空即用免费公开资料。")
                }
            }

            Section("来源") {
                NavigationLink("管理媒体来源") {
                    MobileSourcesView()
                        .environmentObject(model)
                }
                LabeledContent("来源统计") {
                    Text("WebDAV \(model.webdavSources.count) · Jellyfin/Emby \(model.jellyfinSources.count)")
                        .foregroundStyle(MobileTheme.secondary)
                }
            }

            Section("关于") {
                LabeledContent("版本", value: appVersion)
                LabeledContent("播放引擎", value: "libmpv（MPVKit）+ AVPlayer")
                LabeledContent("支持格式", value: "MKV / MP4 / MOV / TS / WebM · HEVC Main 10 · ASS/SSA/SRT")
                Link("GitHub Releases", destination: URL(string: "https://github.com/kaiwenyao/openfuse/releases")!)
                Link("GitHub 项目主页", destination: URL(string: "https://github.com/kaiwenyao/openfuse")!)
                Link("第三方组件说明", destination: URL(string: "https://github.com/kaiwenyao/openfuse/blob/main/Docs/THIRD-PARTY.md")!)
                caption("凭据仅存 iOS 钥匙串，不上传服务器地址或观看记录（Jellyfin 进度按你的服务器回写）。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("设置")
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(MobileTheme.secondary)
    }
}
