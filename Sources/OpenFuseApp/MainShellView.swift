import SwiftUI

enum SidebarDestination: String, CaseIterable, Identifiable {
    case home
    case library
    case files

    var id: String { rawValue }
    var title: String {
        switch self {
        case .home: return "首页"
        case .library: return "媒体库"
        case .files: return "文件"
        }
    }
    var icon: String {
        switch self {
        case .home: return "house"
        case .library: return "rectangle.stack"
        case .files: return "folder"
        }
    }
}

/// One row of the sidebar: a page of the app or a connected source.
private enum SidebarItem: Hashable {
    case page(SidebarDestination)
    case webdav(String)
    case jellyfin(String)
    case plex(String)
}

/// Browsing shell: the system split view with a source-list sidebar and a
/// unified toolbar. The player deliberately bypasses this shell.
struct MainShellView<Content: View>: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var updater = UpdateChecker.shared
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
        } detail: {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) { toast }
        }
        .searchable(text: $model.librarySearch, placement: .sidebar, prompt: "搜索媒体库")
        .onSubmit(of: .search) { showSearchResults() }
        .onChange(of: model.librarySearch) { _, query in
            // Results appear while typing on the home page. Other pages keep
            // their place until Return, so a stray key cannot leave a folder.
            guard !query.isEmpty, model.route == .home, model.sidebarDestination == .home else { return }
            showSearchResults()
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.statusMessage)
        .sheet(isPresented: $model.showAddSource) {
            AddSourceSheet().environmentObject(model)
        }
        .sheet(isPresented: $model.showAddJellyfin) {
            AddJellyfinSheet().environmentObject(model)
        }
        .sheet(item: $model.passwordUpdateSource) { source in
            AddSourceSheet(existing: source).environmentObject(model)
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsView().environmentObject(model)
        }
    }

    private func showSearchResults() {
        model.sidebarDestination = .library
        model.route = .home
    }

    @ViewBuilder
    private var toast: some View {
        if let message = model.statusMessage, !message.isEmpty {
            StatusToast(
                message: message,
                offersRetry: model.statusOffersCredentialRetry,
                onRetry: { model.retryCredentialAccess() },
                onClose: { model.dismissStatus() }
            )
            .padding(.horizontal, 24)
            .padding(.bottom, 42)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Sidebar

    private var selection: Binding<SidebarItem?> {
        Binding(
            get: {
                switch model.route {
                case .browser(let source): return .webdav(source.id)
                case .jellyfinBrowser(let source): return .jellyfin(source.id)
                case .plexBrowser(let source): return .plex(source.id)
                default: return .page(model.sidebarDestination)
                }
            },
            set: { item in
                switch item {
                case .page(let destination):
                    model.sidebarDestination = destination
                    model.route = .home
                case .webdav(let id):
                    if let source = model.sources.first(where: { $0.id == id }) { model.browse(source) }
                case .jellyfin(let id):
                    if let source = model.jellyfinSources.first(where: { $0.id == id }) { model.browseJellyfin(source) }
                case .plex(let id):
                    if let source = model.plexSources.first(where: { $0.id == id }) { model.browsePlex(source) }
                case nil:
                    break
                }
            }
        )
    }

    private var sidebar: some View {
        List(selection: selection) {
            Section {
                ForEach(SidebarDestination.allCases) { destination in
                    Label(destination.title, systemImage: destination.icon)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        // Clicking the row that is already selected does not
                        // write the selection; from a work page it has to
                        // return to the list.
                        .simultaneousGesture(TapGesture().onEnded {
                            guard case .library = model.route else { return }
                            selection.wrappedValue = .page(destination)
                        })
                        .tag(SidebarItem.page(destination))
                }
            }
            if !model.sources.isEmpty || !model.jellyfinSources.isEmpty || !model.plexSources.isEmpty {
                Section("来源") {
                    ForEach(model.sources) { source in
                        Label(source.name, systemImage: "externaldrive.connected.to.line.below")
                            .help(source.baseURL.absoluteString)
                            .tag(SidebarItem.webdav(source.id))
                    }
                    ForEach(model.jellyfinSources) { source in
                        Label(source.name, systemImage: "play.tv")
                            .help(source.baseURL.absoluteString)
                            .tag(SidebarItem.jellyfin(source.id))
                    }
                    ForEach(model.plexSources) { source in
                        Label(source.name, systemImage: "play.rectangle.on.rectangle")
                            .help(source.baseURL.absoluteString)
                            .tag(SidebarItem.plex(source.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let update = updater.availableUpdate {
                    Button { model.showSettings = true } label: {
                        Label("新版本 v\(update.latest)", systemImage: "arrow.down.circle.fill")
                            .font(.callout.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .help("发现新版本，点击查看升级方式")
                }
                MetadataPrefetchStatusView(controller: model.metadataPrefetch)
                HStack {
                    AddSourceMenu {
                        Label("添加来源", systemImage: "plus")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(Theme.secondary)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .fixedSize()
                    Spacer()
                    Button { model.showSettings = true } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("设置（⌘,）")
                    .accessibilityLabel("设置")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }
}

/// 「添加来源」 for the sidebar and the Files page: lets the user pick the
/// source type first, then opens that type's form.
///
/// Until 0.9.8 both buttons opened the WebDAV form directly. The Jellyfin form
/// was only reachable from the 「添加」 button of the Jellyfin section, which is
/// drawn only once a Jellyfin source exists, so a first Jellyfin or Emby server
/// could not be added from the UI at all.
struct AddSourceMenu<MenuLabel: View>: View {
    @EnvironmentObject private var model: AppModel
    @ViewBuilder var label: () -> MenuLabel

    var body: some View {
        Menu {
            Button("WebDAV（OpenList、Nextcloud、群晖等）") { model.showAddSource = true }
            Button("Jellyfin / Emby") { model.showAddJellyfin = true }
        } label: {
            label()
        }
        // `.button` + `.plain` draws the label exactly as given (capsule,
        // accent colour); `.borderlessButton` would drop its background.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("添加 WebDAV 或 Jellyfin / Emby 来源")
    }
}

/// The shell-wide notice for `AppModel.statusMessage`.
///
/// Every failure that has no form of its own lands here: reopening a video whose
/// source is gone, a Jellyfin play request that the server refused, a missing
/// WebDAV password, a Keychain prompt that was denied. The Keychain case carries
/// a 重试 button because the system dialog only appears while the app asks again.
///
struct StatusToast: View {
    let message: String
    var offersRetry = false
    var onRetry: () -> Void = {}
    var onClose: () -> Void = {}

    /// Long enough to read a Chinese sentence twice without sitting on top of the
    /// content for long.
    private static let lifetime: Duration = .seconds(6)

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text(message)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if offersRetry {
                Button("重试") { onRetry() }
                    .buttonStyle(.plain)
                    .fontWeight(.semibold)
                    .foregroundStyle(Theme.accent)
                    .help("重新请求 Keychain 授权并再次打开")
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
            .accessibilityLabel("关闭提示")
        }
        .font(.callout)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .floatingSurface(cornerRadius: 20)
        .frame(maxWidth: 620)
        .task(id: message) {
            // A new message restarts the timer. Dismissal goes through the model
            // so every entry point (auto, manual, retry) stays in sync.
            //
            // A message that carries a 重试 action must not vanish on its own:
            // the affordance exists precisely because the user has to answer a
            // Keychain prompt, which takes longer than six seconds.
            guard !offersRetry else { return }
            try? await Task.sleep(for: Self.lifetime)
            guard !Task.isCancelled else { return }
            onClose()
        }
        // The toast is the only channel for errors that have no form of their
        // own, so it has to be announced, not just drawn.
        .onAppear { AccessibilityAnnouncer.announce(message, priority: .critical) }
        .onChange(of: message) { _, value in
            AccessibilityAnnouncer.announce(value, priority: .critical)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("提示：\(message)")
    }
}
