import AVKit
import OpenFuseData
import SwiftUI
import UIKit

/// Bare AVPlayerLayer host: AVPlayerLayer renders video without VideoPlayer's
/// native transport controls overlapping the custom chrome.
struct MobilePlayerLayerView: UIViewRepresentable {
    let player: AVPlayer?
    let onLayerReady: (AVPlayerLayer) -> Void

    final class LayerHostView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

        override init(frame: CGRect) {
            super.init(frame: frame)
            playerLayer.videoGravity = .resizeAspect
            backgroundColor = .black
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    }

    func makeUIView(context: Context) -> LayerHostView {
        let view = LayerHostView()
        view.playerLayer.player = player
        let layer = view.playerLayer
        DispatchQueue.main.async { onLayerReady(layer) }
        return view
    }

    func updateUIView(_ uiView: LayerHostView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

struct MobileAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = .white
        uiView.activeTintColor = .white
    }
}

enum MobilePlayerSupport {
    static func timecode(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs)
                         : String(format: "%02d:%02d", minutes, secs)
    }

    static func speedText(_ rate: Double) -> String {
        rate == 1 ? "1x" : "\(SubtitleOffsetText.valueText(rate))x"
    }

    static func byteRateText(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "下载速度 --" }
        if bytesPerSecond >= 1_048_576 {
            return String(format: "下载速度 %.1f MB/s", bytesPerSecond / 1_048_576)
        }
        return String(format: "下载速度 %.0f KB/s", bytesPerSecond / 1024)
    }

    static let playbackRates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    private static let offsetKeyPrefix = "openfuse.mobile.subtitleOffset."

    static func loadSubtitleOffset(resumeKey: String) -> Double {
        let key = offsetKeyPrefix + resumeKey
        guard UserDefaults.standard.object(forKey: key) != nil else { return 0 }
        return SubtitleOffsetText.normalized(UserDefaults.standard.double(forKey: key))
    }

    static func saveSubtitleOffset(_ value: Double, resumeKey: String) {
        let key = offsetKeyPrefix + resumeKey
        let normalized = SubtitleOffsetText.normalized(value)
        if normalized == 0 {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(normalized, forKey: key)
        }
    }
}

/// Shared episode picker for AVPlayer and MPV players. Every version button
/// passes the MergedLibraryVersion straight to model.playbackItem(for:).
struct MobileEpisodeListSheet: View {
    @EnvironmentObject private var model: MobileLibraryModel
    @Environment(\.dismiss) private var dismiss

    let currentItem: MobilePlaybackItem
    let onSelect: (MergedLibraryVersion) -> Void

    private var episodes: [MergedLibraryEpisode] {
        model.adjacentEpisodeItems(for: currentItem)
    }

    var body: some View {
        NavigationStack {
            Group {
                if episodes.isEmpty {
                    ContentUnavailableView("暂无剧集列表", systemImage: "list.bullet")
                } else {
                    List(episodes) { episode in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(episode.episodeLabel ?? "第 \(episode.episodeNumber) 集")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(episode.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                                Spacer()
                                if episode.seasonNumber == currentItem.seasonNumber,
                                   episode.episodeNumber == currentItem.episodeNumber {
                                    Image(systemName: "play.fill")
                                        .font(.caption)
                                        .foregroundStyle(.tint)
                                }
                            }
                            VStack(spacing: 4) {
                                ForEach(episode.versions) { version in
                                    Button {
                                        dismiss()
                                        onSelect(version)
                                    } label: {
                                        HStack {
                                            Text(version.label)
                                                .font(.footnote)
                                                .lineLimit(1)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.caption2)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("剧集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// Offset controls shared by AVPlayer sidecar subtitles and MPV sub-delay.
struct MobileSubtitleOffsetSection: View {
    @Binding var offset: Double
    let onChange: (Double) -> Void

    @State private var input = ""
    @State private var invalidInput = false

    private let steps: [Double] = [0.1, 0.5, 1]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("字幕偏移").font(.headline)
                Spacer()
                Text(SubtitleOffsetText.summary(offset))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ForEach([-1.0, 1.0], id: \.self) { sign in
                HStack(spacing: 10) {
                    Text(sign < 0 ? "提前" : "延后")
                        .frame(width: 40, alignment: .leading)
                    ForEach(steps, id: \.self) { step in
                        Button {
                            apply(offset + sign * step)
                        } label: {
                            Text("\(sign < 0 ? "−" : "+")\(SubtitleOffsetText.valueText(step))s")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            HStack(spacing: 10) {
                TextField("输入秒数，如 1.5 或 -0.5", text: $input)
                    .keyboardType(.numbersAndPunctuation)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(applyInput)
                Button("应用", action: applyInput)
                    .buttonStyle(.borderedProminent)
            }
            if invalidInput {
                Text("无法识别该数值，请输入如 1.5、-0.5 或“提前 0.5”")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("重置为 0") { apply(0) }
                    .disabled(offset == 0)
            }
        }
        .padding()
        .onAppear { input = SubtitleOffsetText.valueText(offset) }
    }

    private func applyInput() {
        guard let value = SubtitleOffsetText.parse(input) else {
            invalidInput = true
            return
        }
        apply(value)
    }

    private func apply(_ value: Double) {
        let normalized = SubtitleOffsetText.normalized(value)
        offset = normalized
        input = SubtitleOffsetText.valueText(normalized)
        invalidInput = false
        onChange(normalized)
    }
}
