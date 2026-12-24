import OpenFuseCore
import SwiftUI

/// Timing section of the subtitle popover. Buttons are grouped by what the
/// viewer notices ("字幕太晚" / "字幕太早"), so nobody has to work out a sign.
struct SubtitleTimingControls: View {
    @ObservedObject var player: PlayerModel
    let onEnterValue: () -> Void

    private var disabled: Bool { player.selectedSubtitleID == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("字幕偏移")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Text(player.subtitleDelaySummary)
                    .font(.callout.weight(.semibold).monospacedDigit())
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            stepRow("字幕太晚，提前", word: "提前", sign: -1)
            stepRow("字幕太早，延后", word: "延后", sign: 1)

            HStack {
                Button("输入秒数…", action: onEnterValue)
                Spacer()
                Button("重置为 0") { player.resetSubtitleDelay() }
                    .disabled(player.subtitleDelay == 0)
            }

            if player.canCorrectSubtitleDrift {
                Menu("越播越偏：\(player.subtitleDrift.shortTitle)") {
                    ForEach(SubtitleDriftCorrection.allCases, id: \.self) { option in
                        Toggle(option.title, isOn: Binding(
                            get: { player.subtitleDrift == option },
                            set: { _ in player.setSubtitleDrift(option) }
                        ))
                    }
                }
                .help("字幕和视频的帧率不同时，偏差会越来越大，固定偏移修不好")
            }

            Text("快捷键：Z 提前、X 延后 0.1 秒；加 ⇧ 为 1 秒")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
        }
        .controlSize(.small)
        .disabled(disabled)
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }

    private func stepRow(_ title: String, word: String, sign: Double) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer(minLength: 4)
            ForEach([0.1, 0.5, 1], id: \.self) { step in
                let label = "\(SubtitleOffsetText.valueText(step)) 秒"
                Button(label) { player.adjustSubtitleDelay(by: sign * step) }
                    .accessibilityLabel("\(word) \(label)")
            }
        }
    }
}
