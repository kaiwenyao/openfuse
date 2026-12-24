import OpenFuseCore
import SwiftUI

/// Centered loading/buffering HUD, modelled on IINA's `BufferIndicatorView`:
/// a spinner, the stage (opening, seeking, "Buffering… N%", reconnecting) and a
/// detail line with the measured download speed. The speed comes from
/// `PlaybackTransferMonitor`, because mpv reports none before the file is open
/// and a stale one during a seek.
///
/// The panel is delayed by 250 ms (1 s for opening a local file) and kept up for at least 500 ms. A local seek
/// that buffers for 60 ms used to paint and tear down a large centred panel,
/// which read as a flicker; the same delay pattern is already used for
/// `RemoteImage`'s spinner.
struct PlayerCacheHUD: View {
    @ObservedObject var player: PlayerModel

    @State private var visible = false
    @State private var showTask: Task<Void, Never>?
    @State private var hideTask: Task<Void, Never>?
    /// Keeps the last text up during the minimum display time.
    @State private var lastStage = PlaybackLoadingStage.opening
    /// Slowly refreshed copy of the numbers for VoiceOver, which would
    /// otherwise read a new speed twice a second.
    @State private var spokenDetail = ""

    private static let showDelay: UInt64 = 250_000_000
    /// A local file normally opens well within this; no panel flashes by.
    private static let localOpenDelay: UInt64 = 1_000_000_000
    private static let minimumVisible: UInt64 = 500_000_000

    private static let spokenInterval: UInt64 = 10_000_000_000

    private var stage: PlaybackLoadingStage { player.loadingStage ?? lastStage }

    var body: some View {
        ZStack {
            // `onAppear` never fires for an empty view. Without this anchor the
            // HUD missed the state it was created in, so opening a slow file
            // showed a plain black window.
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
            if visible {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(.white)
                    Text(PlaybackLoadingText.title(stage, percent: player.bufferingPercent))
                        .font(.headline)
                        .foregroundStyle(.white)
                    if let detail {
                        Text(detail)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    if player.isNetworkStalled {
                        Text("点按或按空格重试")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 20)
                .floatingSurface(cornerRadius: 22, overVideo: true)
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                // The stalled panel used to say "重试播放" while being inert, so
                // the promised retry could only happen if the user guessed that
                // play/space retries. Only that state accepts clicks.
                .onTapGesture {
                    guard player.isNetworkStalled else { return }
                    player.play(userInitiated: true)
                }
                // Otherwise the picture underneath stays draggable.
                .allowsHitTesting(player.isNetworkStalled)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(player.isNetworkStalled ? "连接中断。点按或按空格重试" : PlaybackLoadingText.title(stage))
                .accessibilityValue(spokenDetail)
                .task(id: stage) {
                    while !Task.isCancelled {
                        spokenDetail = detail ?? ""
                        // The first text is usually "connecting"; follow up
                        // once a speed exists, then only now and then.
                        let interval = player.transferReading.bytesPerSecond == nil ? 2_000_000_000 : Self.spokenInterval
                        try? await Task.sleep(nanoseconds: interval)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: visible)
        .onAppear { refresh(player.loadingStage != nil) }
        .onChange(of: player.loadingStage) { _, value in
            if let value { lastStage = value }
        }
        // Separate from the stage: a change of stage must not restart the
        // 250 ms delay.
        .onChange(of: player.loadingStage != nil) { _, value in refresh(value) }
        .onDisappear {
            showTask?.cancel()
            hideTask?.cancel()
        }
    }

    private func refresh(_ wanted: Bool) {
        showTask?.cancel()
        hideTask?.cancel()
        if wanted {
            guard !visible else { return }
            let localOpen = !player.isNetworkSource && player.isOpening
            showTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: localOpen ? Self.localOpenDelay : Self.showDelay)
                guard !Task.isCancelled else { return }
                visible = true
            }
        } else {
            guard visible else { return }
            hideTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: Self.minimumVisible)
                guard !Task.isCancelled else { return }
                visible = false
            }
        }
    }

    private var detail: String? {
        // Local files never show a network speed measurement.
        player.isNetworkSource ? player.loadingDetail(stage) : nil
    }
}

extension PlayerModel {
    func loadingDetail(_ stage: PlaybackLoadingStage) -> String {
        guard isNetworkSource else { return "" }
        return PlaybackLoadingText.detail(
            stage,
            reading: transferReading,
            cachedBytes: cacheBytes,
            secondsLeft: bufferingSecondsLeft
        )
    }
}
