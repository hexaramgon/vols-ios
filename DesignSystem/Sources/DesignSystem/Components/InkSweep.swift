//
//  InkSweep.swift
//  DesignSystem
//
//  The one-time sheen used on small brand marks (the Home header's icon, the
//  beta tag): a soft band of ink sweeps through the view's own shape once,
//  shortly after it first appears. Stays still with Reduce Motion on.
//

import SwiftUI

private struct InkSweep: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let delay: Double
    let color: Color
    /// 0 = band parked off the left edge, 1 = swept past the right edge.
    @State private var progress: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    let band = geo.size.width * 0.6
                    LinearGradient(
                        colors: [.clear, color, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: band)
                    .offset(x: -band + progress * (geo.size.width + band))
                }
                // Only where the view itself is drawn.
                .mask(content)
                .allowsHitTesting(false)
            }
            .onAppear {
                guard !reduceMotion, progress == 0 else { return }
                withAnimation(.easeInOut(duration: 1.4).delay(delay)) { progress = 1 }
            }
    }
}

public extension View {
    /// Sweeps a soft band of ink through this view's shape once, `delay`
    /// seconds after it first appears. `color`: the band's ink (the text
    /// colour by default; pass another when the view is already that colour).
    func inkSweep(delay: Double = 0.8, color: Color = .vText) -> some View {
        modifier(InkSweep(delay: delay, color: color))
    }
}
