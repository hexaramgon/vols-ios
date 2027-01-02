//
//  GlassChrome.swift
//  Volspire
//
//  iOS 26 Liquid Glass pieces for the app's custom bars. The system nav bar
//  stays hidden (see CollapsingNavHeader), so these recreate its look:
//  - `ScrollEdgeBackdrop` — the soft scroll-edge blur that replaces the old
//    solid / frosted bar fill + hairline.
//  - `GlassCircleButtonLabel` — the 44pt glass circle a bar button sits in.
//  - `\.inGlassBar` — set by the bars on their button slots so
//    `HeaderIconButton` draws itself as a glass circle with a bar-sized glyph.
//

import DesignSystem
import SwiftUI

extension EnvironmentValues {
    /// True inside a nav bar's button slot: header buttons render as glass circles.
    @Entry var inGlassBar = false
}

enum GlassChrome {
    /// Bar-button circle diameter (the system's iOS 26 bar button size).
    static let buttonSize: CGFloat = 44
    /// Glyph size inside a glass bar button (the header glyphs run larger
    /// when bare; inside glass they read best around the SF 17pt weight).
    static let glyphSize: CGFloat = 23
    /// The plus fills less of its box than the other glyphs, so it's drawn
    /// larger to look their size.
    static let plusGlyphSize: CGFloat = 30
    /// How far the edge blur runs below the bar before it has faded out.
    static let edgeFade: CGFloat = 24
}

/// The soft scroll-edge effect behind a top bar: a blur + page tint that is
/// solid under the status bar and the controls, then fades out over
/// `GlassChrome.edgeFade` below them. Size it to the bar; it extends itself.
struct ScrollEdgeBackdrop: View {
    var body: some View {
        GeometryReader { geo in
            let total = geo.size.height + GlassChrome.edgeFade
            let solidUntil = max(0, (geo.size.height - 8) / total)
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color.vBase.opacity(0.55)
            }
            .frame(height: total)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: solidUntil),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .allowsHitTesting(false)
    }
}

/// A single glyph in a 44pt interactive glass circle.
struct GlassCircleButtonLabel<Glyph: View>: View {
    @ViewBuilder let glyph: Glyph

    var body: some View {
        glyph
            .frame(width: GlassChrome.buttonSize, height: GlassChrome.buttonSize)
            .contentShape(Circle())
            .glassEffect(.regular.interactive(), in: Circle())
    }
}

/// The bar's back chevron as a glass circle.
struct GlassBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            GlassCircleButtonLabel {
                LucideIcon(.chevronLeft, size: GlassChrome.glyphSize + 2)
                    .foregroundStyle(Color.vText)
            }
        }
        .buttonStyle(.plain)
    }
}
