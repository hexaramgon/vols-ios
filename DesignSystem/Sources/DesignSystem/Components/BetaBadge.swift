//
//  BetaBadge.swift
//  DesignSystem
//
//  The "beta" tag beside the Home wordmark (web: components/beta-badge.tsx,
//  Android: BetaBadge.kt). In-app chrome only. No capsule: just the word,
//  lowercase and small, in the logo's blue so it reads as part of the mark.
//  A soft band of ink sweeps through it once when it first appears; it stays
//  still with Reduce Motion on.
//

import SwiftUI

public struct BetaBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        // Accent as text: the lighter orchid reads on the dark canvas, the
        // brand blue on paper (web `accent-text`).
        Text("beta")
            .font(.appCaption2Semibold)
            .foregroundStyle(colorScheme == .dark ? Color.vAccentLight : Color.vAccent)
            .inkSweep()
            .accessibilityLabel("Beta")
    }
}
