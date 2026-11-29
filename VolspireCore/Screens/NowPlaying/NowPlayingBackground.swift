//
//  NowPlayingBackground.swift
//  Volspire
//
//

import DesignSystem
import SharedUtilities
import SwiftUI

struct NowPlayingBackground: View {
    let colors: [Color]
    /// 16 cover colours (4×4, row-major) → a mesh gradient; otherwise the
    /// two-colour linear wash.
    var meshColors: [Color] = []
    let expanded: Bool
    let isFullExpanded: Bool
    var canBeExpanded: Bool = true
    /// The expanded card is the app's plain themed page (a workspace file's
    /// player) — no material, no album wash.
    var plain: Bool = false

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.miniPlayerHeight) var miniPlayerHeight
    /// The previous track's wash, held fully opaque UNDER the new one while
    /// it fades in. A plain crossfade left both half-transparent mid-way, so
    /// the lighter material behind bled through — a quick pale flash, most
    /// visible at the dark bottom of the mesh.
    @State private var under: Palette?

    private struct Palette: Hashable {
        let colors: [Color]
        let mesh: [Color]
    }

    var body: some View {
        ZStack {
            // Collapsed: the mini player is a Liquid Glass capsule floating
            // over the content, like the tab bar under it. Expanded: the
            // opaque thick material the full player has always used. Both stay
            // mounted and cross-fade (materials blink when they unmount).
            Color.clear
                .glassEffect(.regular, in: .rect(cornerRadius: playerCornerRadius))
                .opacity(expanded ? 0 : 1)
            // Under the (opaque) album wash: a plain dark floor. It was a
            // full-screen thick material — never visible under the wash, but
            // the render server still re-blurred the whole app behind it on
            // every frame the player animated (the full-screen toggle hitched).
            Color.black
                .opacity(expanded && !plain ? 1 : 0)
            // Solid from the first frame of the expand (a fade let the page
            // under the growing card show through — ghosting on a light
            // page); it only fades on the way back to the mini player.
            Color.vBase
                .opacity(expanded && plain ? 1 : 0)
                .animation(expanded ? nil : .easeOut(duration: 0.25), value: expanded)
        }
            // The album wash rides in an overlay at full-screen height, top-
            // aligned: overlays never size their host, so the card (whatever
            // its height) just clips it. Sized to the shrinking card instead,
            // the collapse squashed the darkened bottom half up over
            // everything — a dark overlay flashing in on dismiss.
            .overlay(alignment: .top) {
                if canBeExpanded {
                    // Cheap static SwiftUI gradient / mesh: drawn once per
                    // track, no animation. Cross-fades to the new track's
                    // colours on switch (id + opacity transition).
                    ZStack {
                        if let under {
                            // In and out instantly — it's the solid floor.
                            NowPlayingWash(colors: under.colors, meshColors: under.mesh)
                                .transition(.identity)
                        }
                        NowPlayingWash(colors: colors, meshColors: meshColors)
                            .id(Palette(colors: colors, mesh: meshColors))
                            .transition(.opacity)
                    }
                    .animation(.easeInOut(duration: 0.5), value: Palette(colors: colors, mesh: meshColors))
                    .onChange(of: Palette(colors: colors, mesh: meshColors)) { old, new in
                        // Nothing to cover from (first colours): just fade in.
                        guard !old.colors.isEmpty || !old.mesh.isEmpty else { return }
                        under = old
                        Task {
                            try? await Task.sleep(for: .milliseconds(600))
                            // Only if no newer switch has replaced it since.
                            if Palette(colors: colors, mesh: meshColors) == new { under = nil }
                        }
                    }
                    .frame(height: UIScreen.size.height)
                    .opacity(expanded && !plain ? 1 : 0)
                }
            }
        .clipShape(.rect(cornerRadius: playerCornerRadius))
        .frame(height: expanded ? nil : miniPlayerHeight)
    }
}

/// The expanded player's album-coloured background (mesh, or the linear wash
/// without mesh colours) — also what a full-screen swipe page shows, so the
/// page and the player's background are the same picture.
struct NowPlayingWash: View {
    let colors: [Color]
    let meshColors: [Color]

    var body: some View {
        Group {
            if meshColors.count == 16 {
                coverMesh
            } else {
                LinearGradient(
                    colors: backgroundGradientColors,
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .overlay(Color.black.opacity(0.2))
    }

    /// Album-tinted gradient stops fading into the app's dark base. Falls back to
    /// the brand wash (same feel as the Playlists / Workspace heroes) when no
    /// album colours are available — not a flat grey.
    var backgroundGradientColors: [Color] {
        let album = Array(colors.prefix(2))
        let base = Color(red: 1.0 / 255.0, green: 1.0 / 255.0, blue: 2.0 / 255.0)
        return album.isEmpty
            ? [Color.brand.opacity(0.42), Color.brand.opacity(0.12), base]
            : album + [base]
    }

    /// The cover's 4×4 colours on an even grid, smoothly blended. A soft
    /// scrim toward the bottom keeps the transport legible over bright covers
    /// (the linear wash gets that from fading into the dark base).
    var coverMesh: some View {
        // The mesh as a small pre-rendered picture, stretched (GPU scaling,
        // free). A live MeshGradient re-rasterized on a background thread the
        // first time each track's wash showed at a new size — a second of
        // ~70% CPU on the first full-screen toggles of every covered track
        // (video tracks, drawn on black, were smooth). Same smooth blend.
        Image(uiImage: MeshWashCache.image(for: meshColors))
            .resizable()
            .interpolation(.high)
            .overlay(
                LinearGradient(colors: [.clear, .black.opacity(0.55)],
                               startPoint: .center, endPoint: .bottom)
            )
    }
}

private extension NowPlayingBackground {
    var playerCornerRadius: CGFloat {
        expanded ? expandPlayerCornerRadius : collapsedPlayerCornerRadius
    }

    var expandPlayerCornerRadius: CGFloat {
        isFullExpanded ? 0 : UIScreen.deviceCornerRadius
    }

    /// Fully rounded — a capsule, matching the glass tab bar.
    var collapsedPlayerCornerRadius: CGFloat {
        miniPlayerHeight / 2
    }
}

#Preview {
    NowPlayingBackground(
        colors: [],
        expanded: false,
        isFullExpanded: false
    )
}

/// A 4×4 mesh wash rendered once per colour set to a small image (see
/// `NowPlayingWash.coverMesh`). Warmed when a track's colours are stored, so
/// drawing a wash never renders a mesh on the spot.
@MainActor enum MeshWashCache {
    private static var images: [String: UIImage] = [:]
    private static var order: [String] = []

    private static func key(_ colors: [Color]) -> String { colors.map { "\($0)" }.joined(separator: "|") }

    static func image(for colors: [Color]) -> UIImage {
        let k = key(colors)
        if let hit = images[k] { return hit }
        let image = render(colors)
        images[k] = image
        order.append(k)
        // A few dozen tracks' worth — each is a 48×48 picture.
        if order.count > 40 { images[order.removeFirst()] = nil }
        return image
    }

    /// Renders ahead of time (called when a palette lands).
    static func prepare(_ colors: [Color]) {
        guard colors.count == 16 else { return }
        _ = image(for: colors)
    }

    private static func render(_ colors: [Color]) -> UIImage {
        let span = PerfProbe.shared.begin("meshWash.render") // PERF-PROBE (temporary)
        defer { PerfProbe.shared.end(span) }
        let stops: [Float] = [0, 1.0 / 3, 2.0 / 3, 1]
        let points = stops.flatMap { y in stops.map { x in SIMD2<Float>(x, y) } }
        let mesh = MeshGradient(width: 4, height: 4, points: points, colors: colors,
                                smoothsColors: true, colorSpace: .perceptual)
            .frame(width: 48, height: 48)
        let renderer = ImageRenderer(content: mesh)
        renderer.scale = 1
        return renderer.uiImage ?? UIImage()
    }
}
