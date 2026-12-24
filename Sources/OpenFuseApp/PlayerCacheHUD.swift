import OpenFuseCore
import SwiftUI

/// Centered loading/buffering HUD, modelled on IINA's `BufferIndicatorView`:
/// a spinner, "Buffering… N%" while `paused-for-cache`, and a detail line with
/// the forward cache size and the download speed (`fw-bytes` /
/// `raw-input-rate`). While the file is still opening it shows "Opening…"
/// instead of a percentage.
///
/// The panel is delayed by 250 ms and kept up for at least 500 ms. A local seek
/// that buffers for 60 ms used to paint and tear down a large centred panel,
/// which read as a flicker; the same delay pattern is already used for
/// `RemoteImage`'s spinner.
struct PlayerCacheHUD: View {
    @ObservedObject var player: PlayerModel

    @State private var visible = false
    @State private var showTask: Task<Void, Never>?
    @State private var hideTask: Task<Void, Never>?

    private static let showDelay: UInt64 = 250_000_000
    private static let minimumVisible: UInt64 = 500_000_000

    private var wanted: Bool {
        player.isBuffering || player.isOpening || player.isNetworkStalled || player.isReconnecting
    }

    var body: some View {
        Group {
            if visible {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(.white)
                    Text(title)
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
                .accessibilityLabel(player.isNetworkStalled ? "\(title)。点按或按空格重试" : title)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: visible)
        .onAppear { refresh(wanted) }
        .onChange(of: wanted) { _, value in refresh(value) }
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
            showTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: Self.showDelay)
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

    private var title: String {
        if player.isReconnecting {
            return "正在重新连接…"
        }
        if player.isNetworkStalled {
            return "连接中断"
        }
        if player.isBuffering {
            let percent = min(max(player.bufferingPercent, 0), 100)
            return percent > 0 ? "缓冲中 \(percent)%" : "缓冲中…"
        }
        return "正在打开…"
    }

    private var detail: String? {
        // Local files never show a network speed measurement.
        guard player.isNetworkSource else { return nil }
        guard player.hasSpeedSample else { return "测速中…" }
        var pieces: [String] = []
        if player.cacheBytes > 0 {
            pieces.append(Self.byteCount(player.cacheBytes))
        }
        pieces.append(player.cacheSpeed >= 1 ? Self.speed(player.cacheSpeed) : "0 B/s")
        return pieces.joined(separator: " · ")
    }

    private static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }

    private static func speed(_ bytesPerSecond: Double) -> String {
        let value = ByteCountFormatter.string(fromByteCount: Int64(max(0, bytesPerSecond)), countStyle: .binary)
        return "\(value)/s"
    }
}
