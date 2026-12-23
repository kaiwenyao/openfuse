import OpenFuseCore
import SwiftUI

/// Shown immediately after tapping Continue Watching. The home page is already
/// gone; resolution and player preparation happen behind this page, which stays
/// interactive (cancel, retry, ⌘Tab).
struct PlayerLoadingView: View {
    @EnvironmentObject private var model: AppModel

    /// This page only covers resolving the source: asking the server about the
    /// file. No video data is transferred yet, so there is no speed to show;
    /// the player's own HUD takes over with one as soon as the engine opens
    /// the stream.
    private var stageLabel: String {
        PlaybackSourceKind.isRemote(model.loadingSourceKind) ? "正在连接服务器，读取视频信息…" : "正在打开视频…"
    }

    var body: some View {
        ZStack {
            // The poster is usually still in `ImageLoader`'s memory cache —
            // the user just clicked that card — so this is close to free and
            // keeps the transition continuous instead of cutting to a spinner.
            AmbientBackdrop(url: model.loadingPosterURL)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.loadingError) { _, value in
            if let value {
                AccessibilityAnnouncer.announce(value, priority: .critical)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 14) {
                if let error = model.loadingError {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(Theme.secondary)
                    Text(error)
                        .font(.body)
                        .foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 12) {
                        // Retrying a record whose source is gone can only fail
                        // again, so that case offers the useful action instead.
                        if !model.loadingFailure.offersRemoveFromHistory {
                            Button("重试") { model.retryLoading() }
                                .primaryActionStyle()
                        }
                        if model.loadingFailure.offersRemoveFromHistory {
                            Button("从历史中移除") { model.removeFailedRecordFromHistory() }
                                .primaryActionStyle()
                        }
                        Button("返回首页") { model.cancelLoading() }
                            .secondaryActionStyle()
                    }
                    .controlSize(.large)
                } else {
                    if let poster = model.loadingPosterURL {
                        ArtworkBox(aspect: 2 / 3, cornerRadius: 14) {
                            RemoteImage(url: poster, maxPixelSize: 1024) { Theme.elevated }
                        }
                        .frame(width: 170)
                        .shadow(color: .black.opacity(0.28), radius: 22, y: 12)
                        .padding(.bottom, 10)
                        .accessibilityHidden(true)
                    }
                    ProgressView()
                        .controlSize(.large)
                    Text(model.loadingTitle)
                        .font(.title.weight(.bold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                    if !model.loadingSubtitle.isEmpty {
                        Text(model.loadingSubtitle)
                            .font(.callout)
                            .foregroundStyle(Theme.secondary)
                    }
                    Text(stageLabel)
                        .font(.callout)
                        .foregroundStyle(Theme.secondary)
                        .accessibilityLabel(stageLabel)
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            Spacer()

            Button("取消") { model.cancelLoading() }
                .secondaryActionStyle()
                .controlSize(.large)
                .padding(.bottom, 28)
                .accessibilityLabel("取消加载")
                .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
