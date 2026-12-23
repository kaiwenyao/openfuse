import AppKit
import OpenFuseCore
import SwiftUI

// Shared macOS look: system glass, native controls and one set of card, rail
// and sheet layouts. Pages compose these instead of drawing their own chrome.

// MARK: - Surfaces

/// Floating surface: Liquid Glass on macOS 26+, a system material on 14/15 and
/// an opaque fill when Reduce Transparency is on.
struct FloatingSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    /// Player overlays sit on arbitrary video, so they carry an extra dark
    /// layer that keeps white labels readable on a white frame.
    var overVideo = false
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency

    private var opaque: Bool {
        systemReduceTransparency
            || ProcessInfo.processInfo.environment["OPENFUSE_REDUCE_TRANSPARENCY"] == "1"
    }

    func body(content: Content) -> some View {
        if opaque {
            content
                .background(overVideo ? Color(white: 0.09) : Theme.panel, in: shape)
                .overlay(shape.strokeBorder(border, lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 16, y: 6)
        } else if #available(macOS 26.0, *) {
            content
                .background(overVideo ? Color.black.opacity(0.42) : .clear, in: shape)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(overVideo ? Color.black.opacity(0.42) : .clear, in: shape)
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(border, lineWidth: 1))
                .shadow(color: .black.opacity(0.28), radius: 16, y: 6)
        }
    }

    private var border: Color { overVideo ? .white.opacity(0.14) : Theme.stroke }
}

extension View {
    func floatingSurface(cornerRadius: CGFloat, overVideo: Bool = false) -> some View {
        modifier(FloatingSurface(
            shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            overVideo: overVideo
        ))
    }

    func floatingCapsule(overVideo: Bool = false) -> some View {
        modifier(FloatingSurface(shape: Capsule(), overVideo: overVideo))
    }

    /// The one filled button of a page.
    @ViewBuilder
    func primaryActionStyle() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent).tint(Theme.accentFill)
        } else {
            buttonStyle(.borderedProminent).tint(Theme.accentFill)
        }
    }

    @ViewBuilder
    func secondaryActionStyle() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// Lets artwork run underneath the toolbar.
    func artworkUnderToolbar() -> some View {
        toolbarBackground(.hidden, for: .windowToolbar)
    }

    /// Full-window pages (player, loading): no title text, no toolbar surface.
    @ViewBuilder
    func bareTitleBar() -> some View {
        if #available(macOS 15.0, *) {
            toolbarBackground(.hidden, for: .windowToolbar).toolbar(removing: .title)
        } else {
            toolbarBackground(.hidden, for: .windowToolbar)
        }
    }

    /// Hairline that keeps artwork separate from a page of the same colour.
    func artworkEdge(cornerRadius: CGFloat) -> some View {
        overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Theme.stroke, lineWidth: 1)
        }
    }
}

// MARK: - Layout metrics

enum Metrics {
    static let pageInset: CGFloat = 28
    static let posterMinimum: CGFloat = 150
    static let posterMaximum: CGFloat = 200
    static let posterSpacing: CGFloat = 22
    static let cardRadius: CGFloat = 10
}

// MARK: - Artwork

/// A box of fixed proportions whose picture can never affect its size. Filling
/// images overflow their proposal, which used to push neighbouring posters into
/// one another.
struct ArtworkBox<Artwork: View>: View {
    var aspect: CGFloat
    var cornerRadius: CGFloat = Metrics.cardRadius
    @ViewBuilder var artwork: () -> Artwork

    var body: some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay { artwork() }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .artworkEdge(cornerRadius: cornerRadius)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct ArtworkPlaceholder: View {
    let systemImage: String

    var body: some View {
        ZStack {
            Theme.elevated
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.secondary)
        }
    }
}

/// The work's own poster, blurred until only its colours are left, behind the
/// whole page. The page colour stays on top at a fixed strength so text keeps
/// its contrast whatever the poster looks like.
struct AmbientBackdrop: View {
    let url: URL?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            Theme.background
            if let url, !reduceTransparency, !Theme.increaseContrast {
                Color.clear
                    .overlay {
                        RemoteImage(url: url, maxPixelSize: 256) { Color.clear }
                            .blur(radius: 70, opaque: true)
                            .saturation(1.7)
                    }
                    .clipped()
                    .overlay(Theme.background.opacity(colorScheme == .dark ? 0.82 : 0.84))
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct WatchProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.45))
                Capsule().fill(.white)
                    .frame(width: max(4, proxy.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// Play glyph that appears over artwork while the pointer is on the card.
struct HoverPlayBadge: View {
    var size: CGFloat = 46

    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .floatingCapsule(overVideo: true)
            .accessibilityHidden(true)
    }
}

// MARK: - Sections

struct SectionHeader<Trailing: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title2.weight(.bold))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 12)
            trailing()
        }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

/// Horizontal shelf that scrolls edge to edge while its first card stays
/// aligned with the page inset.
struct MediaRail<Content: View>: View {
    var spacing: CGFloat = 18
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: spacing) { content() }
                .padding(.horizontal, Metrics.pageInset)
                // Room for the hover lift and its shadow.
                .padding(.vertical, 10)
        }
        .padding(.vertical, -10)
    }
}

/// Year · genre · runtime line under a title.
struct MetaLine: View {
    let parts: [String]

    var body: some View {
        Text(parts.filter { !$0.isEmpty }.joined(separator: "  ·  "))
            .font(.callout.weight(.medium))
            .foregroundStyle(Theme.secondary)
    }
}

struct RatingChips: View {
    let ratings: [String]

    var body: some View {
        if !ratings.isEmpty {
            HStack(spacing: 6) {
                ForEach(ratings, id: \.self) { rating in
                    Label(rating, systemImage: "star.fill")
                        .labelStyle(RatingLabelStyle())
                }
            }
        }
    }

    private struct RatingLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 4) {
                configuration.icon.font(.system(size: 9)).foregroundStyle(Theme.warm)
                configuration.title.font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Theme.elevated, in: Capsule())
        }
    }
}

// MARK: - Sheets

/// Sheet layout shared by every form: icon and title on top, content in the
/// middle, actions along the bottom edge.
struct SheetScaffold<Content: View, Footer: View>: View {
    let title: String
    var subtitle: String?
    var systemImage: String?
    var width: CGFloat = 520
    @ViewBuilder var content: () -> Content
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 44, height: 44)
                        .background(
                            Theme.accent.opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 12)

            content()

            HStack(spacing: 10) { footer() }
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 20)
        }
        .frame(width: width)
    }
}
