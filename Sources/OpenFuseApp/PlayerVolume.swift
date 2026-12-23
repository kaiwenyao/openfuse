import OpenFuseCore
import SwiftUI

/// Speaker button + 0–100 % system `Slider` in the floating panel. Both the
/// slider, the arrow keys and the HUD share `PlayerModel.volume`.
struct VolumeControl: View {
    @ObservedObject var player: PlayerModel
    var compact = false

    var body: some View {
        HStack(spacing: 2) {
            Button {
                player.toggleMute()
            } label: {
                Image(systemName: iconName)
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 22)
            }
            .buttonStyle(PlayerIconButtonStyle(minimumTarget: 32))
            .help(player.volume > 0 ? "静音" : "取消静音")
            .accessibilityLabel(player.volume > 0 ? "静音" : "取消静音")

            // A 320 pt window keeps the panel for play, timeline and subtitles;
            // the slider moves to the audio menu there.
            if !compact {
                Slider(
                    value: Binding(
                        get: { player.volume },
                        set: { player.setVolume($0) }
                    ),
                    in: 0...100
                )
                .controlSize(.mini)
                .tint(.white)
                .frame(width: 72)
                .help("音量 \(Int(player.volume.rounded()))%")
                .accessibilityLabel("音量")
            }
        }
    }

    private var iconName: String {
        switch player.volume {
        case 0: return "speaker.slash.fill"
        case ..<34: return "speaker.wave.1.fill"
        case ..<67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}

/// Small transient HUD shown after a volume change.
struct PlayerVolumeHUD: View {
    @ObservedObject var player: PlayerModel

    var body: some View {
        if player.showVolumeHUD {
            HStack(spacing: 12) {
                Image(systemName: iconName)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 24)
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white)
                        .frame(width: 130 * min(max(player.volume, 0), 100) / 100)
                }
                .frame(width: 130, height: 5)
                Text("\(Int(player.volume.rounded()))%")
                    .font(.body.weight(.semibold).monospacedDigit())
                    .frame(width: 44, alignment: .trailing)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .foregroundStyle(.white)
            .floatingCapsule(overVideo: true)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private var iconName: String {
        switch player.volume {
        case 0: return "speaker.slash.fill"
        case ..<34: return "speaker.wave.1.fill"
        case ..<67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}
