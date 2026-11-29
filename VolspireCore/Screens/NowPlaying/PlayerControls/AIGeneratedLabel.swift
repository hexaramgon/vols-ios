//
//  AIGeneratedLabel.swift
//  Volspire
//
//  The full player's disclosure for tracks the uploader marked AI-generated
//  (`tracks.is_ai`): one muted line over the title — "ⓘ AI-generated" — in
//  the plain, informational style social platforms use for synthetic media.
//
//  It takes NO layout space: it's an overlay hung above the title, so the
//  title, scrubber and transport sit exactly where they do on any other
//  track. (As a row of the title stack it pushed the whole block down on
//  every skip between AI and non-AI tracks.)
//

import SwiftUI
import DesignSystem

struct AIGeneratedLabel: View {
    /// The tag's fixed height (the box).
    static let height: CGFloat = 18
    /// The room the label occupies above the title (the box + a 5pt gap):
    /// how far it's lifted off the title's top edge. The info strip's
    /// description lifts by this much on AI tracks so the two never
    /// overlap — inside the strip's fixed height, so nothing else moves.
    static let clearance: CGFloat = height + 5

    var body: some View {
        HStack(spacing: 3) {
            LucideIcon(.info, size: 10)
            Text("AI-generated")
        }
        .font(.appCaption2Medium) // 11pt
        .foregroundStyle(Color.vText2)
        .padding(.horizontal, 6)
        .frame(height: Self.height)
        // A quiet tag box — a disclosure, not a highlight.
        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("AI-generated. The creator labeled this track as made with AI.")
    }
}

#Preview {
    ZStack {
        Color.black.ignoresSafeArea()
        AIGeneratedLabel()
    }
}
