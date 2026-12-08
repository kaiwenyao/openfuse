import AppKit
import OpenFuseCore
import SwiftUI

/// Custom progress bar for the player.
///
/// Replaces `Slider` for three reasons:
/// 1. `Slider` draws its unfilled track with `labelColor`-derived colours, so on
///    the black player surface in the (default) light app theme the unplayed
///    part was invisible.
/// 2. `Slider` re-lays out an AppKit control on every playhead tick; the
///    scrubber now observes only `PlaybackClock`.
/// 3. It can show the demuxer cache (`buffered`) the same way IINA's slider
///    does, which makes stutter diagnosis visible.
struct PlayerScrubber: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let thumbnails: ThumbnailProvider
    @Binding var dragValue: Double?
    /// The floating panel starts near the top of the window, so the preview
    /// opens downward there; dragging the panel lower flips it back above.
    var previewBelow = false
    var onScrubBegan: () -> Void
    var onScrubEnded: (Double) -> Void

    private struct Hover: Equatable {
        let x: CGFloat
        let time: Double
        let bucket: Int
    }

    @State private var hover: Hover?
    @State private var previewImage: NSImage?
    @State private var previewLoading = false
    @State private var previewFailed = false
    @State private var previewTask: Task<Void, Never>?
    @State private var hoverBeganAt = CFAbsoluteTimeGetCurrent()
    @State private var autoHovered = false

    private let trackHeight: CGFloat = 4
    /// The track paints 4pt but accepts clicks over 28pt. With
    /// `DragGesture(minimumDistance: 0)` a 22pt band meant a near-miss jumped
    /// the playhead; 28pt matches the 2.5.8 floor with room for imprecision.
    private let trackHitHeight: CGFloat = 28
    private let knobSize: CGFloat = 11
    private let previewWidth: CGFloat = 168

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let played = fraction(dragValue ?? clock.position, width: width)
            let ranges = bufferedRanges

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.20))
                    .frame(height: trackHeight)
                // Cached spans reported by mpv's demuxer cache, highlighted under
                // the played portion (seekable ranges, so a remote file that was
                // seeked can show more than one span).
                //
                // A colour alone cannot separate this band from both neighbours:
                // the unplayed track is dark and the played accent is very light,
                // so no single grey is ≥3:1 against both. The band is therefore
                // made *taller* than the track as well, which is a non-colour cue.
                ForEach(Array(ranges.enumerated()), id: \.offset) { _, range in
                    let start = fraction(range.start, width: width)
                    let end = fraction(range.end, width: width)
                    Capsule(style: .continuous)
                        .fill(Theme.accent.opacity(0.42))
                        .frame(width: max(0, width * (end - start)), height: trackHeight + 3)
                        .offset(x: width * start)
                }
                Capsule(style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: width * played, height: trackHeight)
                // White reads 12:1 on the panel but only 1.91:1 on the played
                // accent; the dark ring separates it from the track while the
                // white fill keeps it visible over the panel.
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Theme.background, lineWidth: 1.5))
                    .frame(width: knobSize, height: knobSize)
                    .offset(x: offset(for: played, width: width))
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            }
            .frame(width: width, height: trackHitHeight, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard duration > 0 else { return }
                        if dragValue == nil {
                            onScrubBegan()
                        }
                        dragValue = seconds(at: value.location.x, width: width)
                    }
                    .onEnded { value in
                        guard duration > 0 else { return }
                        let target = seconds(at: value.location.x, width: width)
                        dragValue = nil
                        onScrubEnded(target)
                    }
            )
            .animation(nil, value: duration)
            .overlay(alignment: .topLeading) {
                if let hover, duration > 0 {
                    ThumbnailPreview(
                        image: previewImage,
                        time: hover.time,
                        loading: previewLoading,
                        failed: previewFailed
                    )
                    .frame(width: previewWidth)
                    .offset(
                        x: ThumbnailMath.previewOrigin(
                            hoverX: hover.x,
                            width: width,
                            previewWidth: previewWidth
                        ),
                        y: previewBelow ? 28 : -126
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .onChange(of: duration) { _, value in
                // Acceptance hook: duration arrives from mpv after the view is
                // first built, so wait for the first non-zero value instead of
                // capturing the initial 0 in onAppear.
                guard value > 0,
                      ProcessInfo.processInfo.environment["OPENFUSE_HOVER_SCRUBBER"] == "1",
                      !autoHovered else { return }
                autoHovered = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    updateHover(x: width * 0.62, width: width)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    updateHover(x: point.x, width: width)
                case .ended:
                    endHover()
                }
            }
        }
        .frame(height: trackHitHeight)
        .contentShape(Rectangle())
        .focusable()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Timecode.short(dragValue ?? clock.position)) / \(Timecode.short(duration))")
        .accessibilityHint("用左右方向键前后跳转 10 秒")
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            let base = dragValue ?? clock.position
            let target: Double
            switch direction {
            case .increment: target = min(duration, base + 10)
            case .decrement: target = max(0, base - 10)
            @unknown default: return
            }
            onScrubEnded(target)
        }
        .help("拖动定位")
        .onDisappear { endHover() }
    }

    private func updateHover(x: CGFloat, width: CGFloat) {
        if ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_THUMBS"] == "1" {
            print("[thumb] hover x=\(x) width=\(width) duration=\(duration)")
        }
        guard duration > 0 else { return }
        let time = ThumbnailMath.hoverTime(x: x, width: width, duration: duration)
        let bucket = ThumbnailMath.bucket(for: time)
        let clampedX = min(max(x, 0), width)
        let changedBucket = hover?.bucket != bucket
        hover = Hover(x: clampedX, time: time, bucket: bucket)
        guard changedBucket else { return }

        previewTask?.cancel()
        previewImage = nil
        previewLoading = true
        previewFailed = false
        hoverBeganAt = CFAbsoluteTimeGetCurrent()
        let debug = ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_THUMBS"] == "1"
        previewTask = Task { @MainActor in
            if let cached = thumbnails.cachedImage(for: time) {
                guard !Task.isCancelled, hover?.bucket == bucket else { return }
                previewImage = cached
                previewLoading = false
                if debug { print("[thumb] event=memory bucket=\(bucket) ms=\(Int((CFAbsoluteTimeGetCurrent() - hoverBeganAt) * 1000))") }
                return
            }
            if let disk = await thumbnails.cachedOrDiskImage(for: time) {
                guard !Task.isCancelled, hover?.bucket == bucket else { return }
                previewImage = disk
                previewLoading = false
                if debug { print("[thumb] event=disk bucket=\(bucket) ms=\(Int((CFAbsoluteTimeGetCurrent() - hoverBeganAt) * 1000))") }
                return
            }
            // Only uncached frames wait for the debounce; memory/disk hits show
            // immediately even during a fast sweep.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            if debug { print("[thumb] event=decode-start bucket=\(bucket)") }
            let image = await thumbnails.image(for: time)
            guard !Task.isCancelled, hover?.bucket == bucket else { return }
            previewImage = image
            previewLoading = false
            previewFailed = image == nil
            if debug { print("[thumb] event=shown bucket=\(bucket) source=\(thumbnails.lastSource) ms=\(Int((CFAbsoluteTimeGetCurrent() - hoverBeganAt) * 1000))") }
        }
    }

    private func endHover() {
        if ProcessInfo.processInfo.environment["OPENFUSE_DEBUG_THUMBS"] == "1" {
            print("[thumb] hover ended")
        }
        previewTask?.cancel()
        previewTask = nil
        hover = nil
        previewImage = nil
        previewLoading = false
        previewFailed = false
    }

    /// Cache spans clamped to the timeline. Falls back to the single cache end
    /// when mpv has not reported `seekable-ranges` yet.
    private var bufferedRanges: [BufferedRange] {
        if !clock.bufferedRanges.isEmpty {
            return clock.bufferedRanges
        }
        guard clock.buffered > 0, duration > 0 else { return [] }
        return [BufferedRange(start: 0, end: min(clock.buffered, duration))]
    }

    private func fraction(_ seconds: Double, width: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(seconds / duration, 0), 1))
    }

    private func offset(for played: CGFloat, width: CGFloat) -> CGFloat {
        min(max(width * played - knobSize / 2, 0), max(width - knobSize, 0))
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        guard duration > 0 else { return 0 }
        let ratio = min(max(x / width, 0), 1)
        return Double(ratio) * duration
    }
}

/// Timecode + scrubber row. Kept as its own view because it is the only part
/// of the chrome that observes the 10 Hz playhead: the labels must re-render
/// when `clock.position` changes, while the rest of the control bar must not.
struct PlayerTimeRow: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let thumbnails: ThumbnailProvider
    @Binding var dragValue: Double?
    var previewBelow = false
    var compact = false
    var onScrubBegan: () -> Void
    var onScrubEnded: (Double) -> Void

    private var current: Double { dragValue ?? clock.position }

    var body: some View {
        HStack(spacing: compact ? 7 : 10) {
            Text(Timecode.short(current))
                .font(.system(size: compact ? 10 : 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: compact ? 44 : 52, alignment: .trailing)
                .monospacedDigit()

            PlayerScrubber(
                clock: clock,
                duration: duration,
                thumbnails: thumbnails,
                dragValue: $dragValue,
                previewBelow: previewBelow,
                onScrubBegan: onScrubBegan,
                onScrubEnded: onScrubEnded
            )

            Text(remaining)
                .font(.system(size: compact ? 10 : 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: compact ? 50 : 58, alignment: .leading)
                .monospacedDigit()
        }
    }

    /// Shows the time left rather than the total duration, matching QuickTime.
    private var remaining: String {
        guard duration > 0 else { return "--:--" }
        return "-" + Timecode.short(max(0, duration - current))
    }
}


/// Floating hover preview: thumbnail (320×180 PNG scaled to 168×94.5) plus the
/// timecode under the cursor.
private struct ThumbnailPreview: View {
    let image: NSImage?
    let time: Double
    let loading: Bool
    let failed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Color.black.opacity(0.9)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else if loading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else if failed {
                    Text("无缩略图")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(width: 168, height: 94.5)
            .clipped()

            HStack(spacing: 6) {
                Text(Timecode.short(time))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.86))
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
    }
}
